// bridge/src/git-fetch.ts
// One network fetch, supervised by progress rather than a fixed deadline.
//
// A healthy `git fetch --progress` emits output continuously (gaps measured
// under ~1.2 s), so silence is the signal for a wedged transport and total
// runtime is not: a big stale branch legitimately takes minutes.
//
// The kill itself is the other half. The pack is written by fetch's
// `index-pack` child into a plain `objects/pack/tmp_pack_*` that no git
// cleanup handler knows about, so a killed fetch leaves up to several hundred
// MB behind on every platform — and so does a fetch that dies on its own,
// mid-transfer. On Windows `proc.kill()` also spares git's
// transport children (ssh, git-remote-https), so the tree is killed with
// taskkill. Elsewhere SIGTERM to `git fetch` is enough: index-pack dies on the
// EOF that follows. Whatever tmp pack a failed run orphaned is removed
// afterwards.

import { readdirSync, statSync, unlinkSync } from "node:fs";
import { join, resolve } from "node:path";
import { classifySyncFailure, type GitSyncFailureKind } from "./git-sync";
import { spawnGit } from "./git-spawn";
import { logger } from "./logger";

const log = logger.child({ component: "git-fetch" });

const DEFAULT_STALL_MS = 60_000;
const DEFAULT_CAP_MS = 600_000;
const DEFAULT_SETTLE_MS = 2_000;
/** POSIX lets one process unlink a file another still writes, so there the
 *  settle check is all that tells our dead pack from a concurrent fetch's live
 *  one, and it has to outlast any pause a healthy transfer takes. */
const POSIX_SETTLE_MS = 60_000;
const STDERR_KEEP_BYTES = 8 * 1024;
const KILL_GRACE_MS = 2_000;
const STALE_TMP_PACK_MS = 24 * 60 * 60 * 1000;

export type FetchSpawn = (
  /** Arguments after `git` (the fetch verb onward). */
  args: string[],
  cwd: string,
) => {
  stdout: ReadableStream<Uint8Array>;
  stderr: ReadableStream<Uint8Array>;
  exited: Promise<number>;
  pid: number;
  kill(): void;
};

export interface FetchRunOptions {
  cwd: string;
  commonDir: string;
  remote: string;
  branches: string[];
  stallMs?: number;
  capMs?: number;
  /** How long a stray tmp pack must sit unchanged before it counts as
   *  orphaned. On POSIX the cleanup then runs detached, so a long settle does
   *  not hold the repository's fetch slot. */
  settleMs?: number;
  spawn?: FetchSpawn;
}

export interface FetchRunResult {
  ok: boolean;
  /** 124 when this module killed the process. */
  exitCode: number;
  killed: "stall" | "cap" | null;
  stderr: string;
  failureKind: GitSyncFailureKind | null;
}

const defaultSpawn: FetchSpawn = (args, cwd) =>
  spawnGit(cwd, args, { englishProse: true }) as ReturnType<FetchSpawn>;

function packDir(commonDir: string): string {
  return join(commonDir, "objects", "pack");
}

function isTmpPackName(name: string): boolean {
  return name.startsWith("tmp_pack_") || name.startsWith("tmp_idx_");
}

function listTmpPacks(commonDir: string): string[] {
  try {
    return readdirSync(packDir(commonDir)).filter(isTmpPackName);
  } catch {
    return [];
  }
}

async function killTree(proc: { pid: number; kill(): void }): Promise<void> {
  if (process.platform === "win32") {
    try {
      const tk = Bun.spawn(["taskkill", "/T", "/F", "/PID", String(proc.pid)], {
        stdout: "ignore",
        stderr: "ignore",
      });
      await tk.exited;
    } catch {
      // Fall through to the plain kill.
    }
  }
  try {
    proc.kill();
  } catch {
    // Already gone.
  }
}

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

/**
 * Removes tmp packs this run created and nothing else. A file that is still
 * changing belongs to a concurrent fetch by the user, so it is left alone.
 */
async function removeOrphanedTmpPacks(
  commonDir: string,
  before: Set<string>,
  settleMs: number,
): Promise<void> {
  const dir = packDir(commonDir);
  const fresh = listTmpPacks(commonDir).filter((n) => !before.has(n));
  if (fresh.length === 0) return;
  const first = new Map<string, { size: number; mtimeMs: number }>();
  for (const name of fresh) {
    try {
      const s = statSync(join(dir, name));
      first.set(name, { size: s.size, mtimeMs: s.mtimeMs });
    } catch {
      // Vanished on its own.
    }
  }
  await sleep(settleMs);
  for (const [name, a] of first) {
    try {
      const s = statSync(join(dir, name));
      if (s.size !== a.size || s.mtimeMs !== a.mtimeMs) continue;
      unlinkSync(join(dir, name));
    } catch {
      // EBUSY/EPERM: another process holds it; the age sweep gets it later.
    }
  }
}

/** Auto gc and maintenance off: after the transfer git would run them in the
 *  foreground on Windows, where they cannot daemonize, and a repack prints
 *  nothing to a pipe for minutes — the stall supervisor would kill it every
 *  time. Housekeeping is the user's own git's business, not a background
 *  refresh's. */
const FETCH_CONFIG = ["-c", "gc.auto=0", "-c", "maintenance.auto=false"];

export async function runFetch(opts: FetchRunOptions): Promise<FetchRunResult> {
  const stallMs = opts.stallMs ?? DEFAULT_STALL_MS;
  const capMs = opts.capMs ?? DEFAULT_CAP_MS;
  const spawn = opts.spawn ?? defaultSpawn;
  const before = new Set(listTmpPacks(opts.commonDir));

  const proc = spawn([...FETCH_CONFIG, "fetch", "--progress", opts.remote, ...opts.branches], opts.cwd);

  let stderrTail = "";
  let killed: "stall" | "cap" | null = null;
  let stallTimer: ReturnType<typeof setTimeout> | undefined;
  let capTimer: ReturnType<typeof setTimeout> | undefined;
  let finished = false;
  let onKill: () => void = () => undefined;
  const killRequested = new Promise<void>((r) => { onKill = r; });

  const requestKill = (why: "stall" | "cap") => {
    if (killed) return;
    killed = why;
    onKill();
  };
  const armStall = () => {
    // Pipes drain after the exit, and a chunk read then must not arm a timer
    // nothing will clear.
    if (finished) return;
    clearTimeout(stallTimer);
    stallTimer = setTimeout(() => requestKill("stall"), stallMs);
  };
  armStall();
  capTimer = setTimeout(() => requestKill("cap"), capMs);

  const decoder = new TextDecoder();
  const pump = async (stream: ReadableStream<Uint8Array>, keep: boolean) => {
    const reader = stream.getReader();
    try {
      for (;;) {
        const { value, done } = await reader.read();
        if (done) return;
        armStall();
        if (keep && value) {
          stderrTail += decoder.decode(value, { stream: true });
          if (stderrTail.length > STDERR_KEEP_BYTES) {
            stderrTail = stderrTail.slice(-STDERR_KEEP_BYTES);
          }
        }
      }
    } catch {
      // A killed process can error its pipes; the exit code is the verdict.
    }
  };
  const pipes = Promise.all([pump(proc.stdout, false), pump(proc.stderr, true)]);

  const exited = proc.exited.catch(() => 1);
  let exitCode = await Promise.race([
    exited,
    killRequested.then(() => null),
  ]);

  if (exitCode === null) {
    log.warn({ cwd: opts.cwd, remote: opts.remote, killed }, "fetch killed");
    await killTree(proc);
    await Promise.race([exited, sleep(KILL_GRACE_MS)]);
    exitCode = 124;
  }
  finished = true;
  clearTimeout(stallTimer);
  clearTimeout(capTimer);

  // Pipes can outlive git when a transport child inherited them.
  await Promise.race([pipes, sleep(KILL_GRACE_MS)]);

  const ok = exitCode === 0 && killed === null;
  if (!ok) {
    if (process.platform === "win32") {
      // An unlink fails on a file someone holds open, so a short settle is
      // safe here.
      await removeOrphanedTmpPacks(opts.commonDir, before, opts.settleMs ?? DEFAULT_SETTLE_MS);
    } else {
      void removeOrphanedTmpPacks(opts.commonDir, before, opts.settleMs ?? POSIX_SETTLE_MS)
        .catch(() => undefined);
    }
  }
  return {
    ok,
    exitCode,
    killed,
    stderr: stderrTail,
    failureKind: ok ? null : classifySyncFailure(stderrTail, exitCode),
  };
}

export async function sweepStaleTmpPacks(
  commonDir: string,
  maxAgeMs: number = STALE_TMP_PACK_MS,
): Promise<number> {
  const dir = packDir(commonDir);
  let removed = 0;
  for (const name of listTmpPacks(commonDir)) {
    try {
      const s = statSync(join(dir, name));
      if (Date.now() - s.mtimeMs <= maxAgeMs) continue;
      unlinkSync(join(dir, name));
      removed++;
    } catch {
      // Held open or already gone.
    }
  }
  return removed;
}

const sweptAt = new Map<string, number>();

/** One spelling per repository: case-folded on Windows, where two spellings of
 *  one path name the same directory. */
export function normalizeRepoPath(p: string): string {
  const r = resolve(p);
  return process.platform === "win32" ? r.toLowerCase() : r;
}

/** The age sweep at most once per repo per [STALE_TMP_PACK_MS]; other calls
 *  cost nothing. Repeated rather than once per process: a host runs for weeks,
 *  and a pack a kill orphaned that could not be unlinked then (a scanner
 *  holding it) is only ever collected here. */
export async function sweepStaleTmpPacksOnce(commonDir: string): Promise<number> {
  const key = normalizeRepoPath(commonDir);
  const last = sweptAt.get(key);
  if (last !== undefined && Date.now() - last < STALE_TMP_PACK_MS) return 0;
  sweptAt.set(key, Date.now());
  return sweepStaleTmpPacks(commonDir);
}
