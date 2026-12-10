// bridge/src/git-dir-watcher.ts
// Notices git state changes (commit, stage, checkout, fetch, rebase) from the
// git directory itself, so the status refresh can be event-driven instead of
// polled. Deliberately shallow: `index`, `HEAD`, `ORIG_HEAD` and `FETCH_HEAD`
// live directly in the git dir, and reflog appends land in `logs/`.

import { watch, existsSync, type FSWatcher } from "node:fs";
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

// Lock files come and go around every write and the write itself is reported
// separately; `objects` churns on every fetch and gc without changing what a
// status shows; `tmp*` and gc's own bookkeeping are scratch. A subdirectory's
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

export class GitDirWatcher {
  private watchers: FSWatcher[] = [];
  private started = false;

  constructor(
    private readonly dirs: GitDirs,
    private readonly onChange: () => void,
  ) {}

  start(): void {
    if (this.started) return;
    this.started = true;
    this.watchOne(this.dirs.gitDir, relevant);
    const logs = join(this.dirs.gitDir, "logs");
    if (existsSync(logs)) this.watchOne(logs, relevant);
    if (this.dirs.commonDir !== this.dirs.gitDir) this.watchOne(this.dirs.commonDir, relevantShared);
    // A push run in a terminal moves only `refs/remotes/<remote>/<branch>`,
    // nested where no shallow watch reaches; its reflog is the one place that
    // reliably changes, loose or packed. Absent until the first remote-tracking
    // update, and then the poll covers the gap.
    const remoteLogs = join(this.dirs.commonDir, "logs", "refs", "remotes");
    if (existsSync(remoteLogs)) this.watchOne(remoteLogs, relevantRemoteLog, true);
  }

  private watchOne(dir: string, accept: (filename: string | null) => boolean, recursive = false): void {
    try {
      const w = watch(dir, { persistent: false, recursive }, (_event, filename) => {
        if (accept(filename === null ? null : String(filename))) this.onChange();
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

  stop(): void {
    this.started = false;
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
