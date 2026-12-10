// bridge/src/git-dir-watcher.ts
// Notices git state changes (commit, stage, checkout, fetch, rebase) from the
// git directory itself, so the status refresh can be event-driven instead of
// polled. Deliberately shallow: `index`, `HEAD`, `ORIG_HEAD` and `FETCH_HEAD`
// live directly in the git dir, and reflog appends land in `logs/`.

import { watch, existsSync, readdirSync, statSync, type FSWatcher } from "node:fs";
import { join, resolve } from "node:path";
import { runGit } from "./git-spawn";
import { logger } from "./logger";

const log = logger.child({ component: "git-dir-watcher" });

export interface GitDirs {
  gitDir: string;
  commonDir: string;
}

export async function resolveGitDirs(cwd: string): Promise<GitDirs | null> {
  try {
    const r = await runGit(cwd, ["rev-parse", "--git-dir", "--git-common-dir"]);
    if (r.exitCode !== 0) return null;
    const lines = r.stdout.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
    if (lines.length < 2) return null;
    return { gitDir: resolve(cwd, lines[0]), commonDir: resolve(cwd, lines[1]) };
  } catch {
    return null;
  }
}

// A lock file is never itself the change (see `awaitLockRelease`); `objects`
// churns on every fetch and gc without changing what a status shows; `tmp*` and gc's own bookkeeping are scratch. A subdirectory's
// own name is reported when Windows stamps its last-access time — opening a
// watch on `logs/`, a status reading `info/exclude` — which is no change at
// all; what changes inside `logs/` is watched where it happens.
const SUBDIRS = new Set(["objects", "logs", "info", "refs", "hooks"]);

/** Under `logs/refs/remotes` every name is `<remote>/<branch>`, which may
 *  well be `tmp-wip` or a remote called `objects`; only git's lock files are
 *  noise there. */
function relevantRemoteLog(filename: string | null): boolean {
  return filename === null || !filename.endsWith(".lock");
}

function relevant(filename: string | null): boolean {
  if (filename === null) return true;
  const name = filename.replace(/\\/g, "/");
  const base = name.slice(name.lastIndexOf("/") + 1);
  if (name.endsWith(".lock")) return false;
  if (SUBDIRS.has(name) || name.startsWith("objects/")) return false;
  if (base.startsWith("tmp")) return false;
  if (base === "gc.pid" || base === "gc.log") return false;
  return true;
}

// A linked worktree shares the common dir with main and every other worktree,
// whose own `index`, `HEAD` and `logs/` writes land there too and say nothing
// about this checkout. What does: a fetch, a ref repack, an upstream change.
const SHARED_COMMON_NAMES = new Set(["FETCH_HEAD", "packed-refs", "config"]);

function relevantShared(filename: string | null): boolean {
  return filename === null || SHARED_COMMON_NAMES.has(filename);
}

type Accept = (filename: string | null) => boolean;

// Git writes `index`, `HEAD`, `packed-refs` and `config` by renaming
// `<name>.lock` over them. Bun 1.3 on Linux reports a rename by its source name
// only, and folds a quick create-then-rename into that one event, so the event
// cannot tell a committed write from an abandoned lock; the target itself can.
const LOCK_POLL_MS = 100;
const LOCK_WAIT_MS = 5_000;

export function signature(path: string): string {
  try {
    const s = statSync(path, { bigint: true, throwIfNoEntry: false });
    return s ? `${s.ino}:${s.size}:${s.mtimeNs}` : "";
  } catch {
    return "";
  }
}

export class GitDirWatcher {
  private watchers: FSWatcher[] = [];
  private started = false;
  private readonly signatures = new Map<string, string>();
  private readonly lockWaits = new Map<string, ReturnType<typeof setTimeout>>();

  constructor(
    private readonly dirs: GitDirs,
    private readonly onChange: () => void,
  ) {}

  start(): void {
    if (this.started) return;
    this.started = true;
    this.watchTop(this.dirs.gitDir, relevant);
    const logs = join(this.dirs.gitDir, "logs");
    if (existsSync(logs)) this.watchOne(logs, relevant);
    if (this.dirs.commonDir !== this.dirs.gitDir) this.watchTop(this.dirs.commonDir, relevantShared);
    // A push run in a terminal moves only `refs/remotes/<remote>/<branch>`,
    // nested where no shallow watch reaches; its reflog is the one place that
    // reliably changes, loose or packed. Absent until the first remote-tracking
    // update, and then the poll covers the gap.
    const remoteLogs = join(this.dirs.commonDir, "logs", "refs", "remotes");
    if (existsSync(remoteLogs)) this.watchOne(remoteLogs, relevantRemoteLog, { recursive: true });
  }

  /** A git dir's top level, where the lock-renamed files live. */
  private watchTop(dir: string, accept: Accept): void {
    try {
      for (const entry of readdirSync(dir, { withFileTypes: true })) {
        if (entry.isFile() && accept(entry.name)) {
          const path = join(dir, entry.name);
          this.signatures.set(path, signature(path));
        }
      }
    } catch {
      // Unreadable now means unwatchable too; watchOne logs that.
    }
    this.watchOne(dir, accept, { lockTargets: true });
  }

  private watchOne(
    dir: string,
    accept: Accept,
    { recursive = false, lockTargets = false }: { recursive?: boolean; lockTargets?: boolean } = {},
  ): void {
    try {
      const w = watch(dir, { persistent: false, recursive }, (_event, filename) => {
        const name = filename === null ? null : String(filename);
        if (lockTargets && name?.endsWith(".lock")) {
          const target = name.slice(0, -".lock".length);
          const path = join(dir, target);
          if (accept(target) && !this.lockWaits.has(path)) this.awaitLockRelease(path);
          return;
        }
        if (accept(name)) this.onChange();
      });
      // Without this a dead watch would leave the consumer silently stale;
      // one synthetic change makes it refresh at least once.
      w.on("error", (err) => {
        log.debug({ dir, err: String(err) }, "git dir watch error");
        this.onChange();
      });
      this.watchers.push(w);
    } catch (err) {
      log.warn({ dir, err: String(err) }, "git dir watch failed");
    }
  }

  /** Fires once the target differs from when last seen. A held lock is
   *  re-checked until released; one never committed leaves the target as it
   *  was, and stays silent. */
  private awaitLockRelease(target: string, deadline = Date.now() + LOCK_WAIT_MS): void {
    this.lockWaits.delete(target);
    if (!this.started) return;
    const now = signature(target);
    if (now !== (this.signatures.get(target) ?? "")) {
      this.signatures.set(target, now);
      this.onChange();
      return;
    }
    if (Date.now() < deadline && existsSync(`${target}.lock`)) {
      this.lockWaits.set(target, setTimeout(() => this.awaitLockRelease(target, deadline), LOCK_POLL_MS));
    }
  }

  stop(): void {
    this.started = false;
    for (const t of this.lockWaits.values()) clearTimeout(t);
    this.lockWaits.clear();
    this.signatures.clear();
    for (const w of this.watchers) {
      try {
        w.close();
      } catch {
        // Already closed.
      }
    }
    this.watchers = [];
  }
}
