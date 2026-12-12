import { homedir } from "node:os";
import { join } from "node:path";
import { runGitRemote, resolvePushTarget } from "./git-branches";
import { resolveGitDirs, signature, type GitDirs } from "./git-dir-watcher";

/**
 * Why a push or pull did not happen, in a vocabulary the app switches on for
 * copy. Deliberately a closed set: the app must never re-parse git's prose,
 * which is localized and reworded between versions — it forwards `stderr`
 * verbatim to the agent and branches its own UI on this.
 *
 * `unknown` is the honest answer for anything unrecognized, INCLUDING a
 * timeout. An app that meets a kind added by a newer bridge must read it as
 * `unknown` rather than failing (see `GitSyncFailureKind.fromWire` in the Dart
 * mirror), which is what lets this list grow without an app release.
 */
export type GitSyncFailureKind =
  | "no-remote"
  | "no-upstream"
  | "ambiguous-remote"
  | "not-fast-forward"
  | "rejected"
  | "diverged"
  | "auth"
  | "conflict"
  | "dirty-tree"
  | "detached"
  | "unknown";

export interface GitSyncResult {
  success: boolean;
  op: "push" | "pull";
  /** Current branch, or null on a detached HEAD. */
  branch: string | null;
  remote?: string;
  remoteBranch?: string;
  /** One line for a toast on success ("Pushed 3 commits to origin/main"). */
  summary?: string;
  error?: string;
  failureKind?: GitSyncFailureKind;
  /** The git invocation as run, for the agent handoff. Never a shell string —
   *  argv joined for reading, since nothing re-executes it. */
  command?: string;
  /** Git's own stderr, untouched. This is the half the agent actually needs. */
  stderr?: string;
}

/** Local-only view of how this branch stands against its upstream REF. Cheap
 *  enough to recompute on every git-status refresh precisely because it asks
 *  no remote — see [readSyncState]. */
export interface GitSyncState {
  branch: string | null;
  remote: string | null;
  remoteBranch: string | null;
  ahead: number;
  behind: number;
  hasUpstream: boolean;
  hasRemote: boolean;
  /** Full sha of HEAD; null when unborn. Present when detached too. */
  head: string | null;
  /** Whether this branch's `remote`/`remoteBranch` came from real tracking
   *  config rather than the same-name-on-origin fallback. Bridge-internal: a
   *  background fetch is requested only for a tracked branch, and
   *  `sendGitSyncState` enumerates the wire fields explicitly so it never
   *  reaches the app. */
  tracked: boolean;
  /** `git config user.name` / `user.email` for this checkout; absent when
   *  unset. Lets the app tell "my commit" from someone else's. */
  userName?: string;
  userEmail?: string;
  /** Shas reachable from HEAD that no remote-tracking ref has, newest first,
   *  capped. Empty when none are computed (level with upstream, no remote, or unborn). */
  unpushed?: string[];
}

const UNPUSHED_CAP = 200;

export const EMPTY_SYNC_STATE: GitSyncState = {
  branch: null,
  remote: null,
  remoteBranch: null,
  ahead: 0,
  behind: 0,
  hasUpstream: false,
  hasRemote: false,
  head: null,
  tracked: false,
};

// A transfer has no UI deadline the way `ls-remote` does — the user has pressed
// a button and expects to wait — so this is a wedge guard, not a responsiveness
// one: a hung transport must not hold the checkout runtime forever. Generous
// enough that a genuinely large first push over a slow link still completes.
const TRANSFER_TIMEOUT_MS = 120_000;

/**
 * Classify a failed push/pull from git's own output.
 *
 * Pure, and separately exported, because every one of these strings is a real
 * one observed from a real git — a table test over them is the only way this
 * stays correct across git versions, and it cannot be written against a
 * function that also spawns processes.
 *
 * Order matters: a non-fast-forward rejection also contains the word
 * "rejected", and an auth failure over https also mentions the remote.
 */
export function classifySyncFailure(
  stderr: string,
  exitCode: number,
): GitSyncFailureKind {
  const s = stderr.toLowerCase();

  if (
    s.includes("could not read username")
    || s.includes("could not read password")
    || s.includes("authentication failed")
    || s.includes("permission denied (publickey")
    || s.includes("terminal prompts disabled")
    || s.includes("invalid username or token")
  ) {
    return "auth";
  }
  // `pull --ff-only` on a branch that has its own commits. Git's wording has
  // changed across versions ("Not possible to fast-forward" then
  // "Need to specify how to reconcile divergent branches"), hence both.
  if (
    s.includes("not possible to fast-forward")
    || s.includes("divergent branches")
    || s.includes("diverging branches")
  ) {
    return "diverged";
  }
  if (s.includes("non-fast-forward") || s.includes("fetch first")) {
    return "not-fast-forward";
  }
  if (s.includes("would be overwritten by merge") || s.includes("local changes")) {
    return "dirty-tree";
  }
  if (s.includes("conflict")) return "conflict";
  // The third wording is `pull`'s, and it is the only one that path can
  // produce: `gitPush` passes `-u` explicitly, so the first two are push's
  // alone and this arm was unreachable from a pull on an untracked branch —
  // which is exactly the branch the app's Publish affordance exists for.
  if (
    s.includes("has no upstream branch")
    || s.includes("no upstream configured")
    || s.includes("no tracking information for the current branch")
  ) {
    return "no-upstream";
  }
  // The URL sits between the two words ("repository 'https://…' not found"),
  // so this cannot be a substring test.
  if (s.includes("does not appear to be a git repository") || /repository .*not found/.test(s)) {
    return "no-remote";
  }
  if (s.includes("[rejected]") || s.includes("failed to push")) return "rejected";
  // 124 is the timeout sentinel [runGitRemote] returns; it is genuinely
  // unclassifiable — a hung auth prompt and a black-holed host look identical.
  if (exitCode === 124) return "unknown";
  return "unknown";
}

async function currentBranch(cwd: string): Promise<string | null> {
  const r = await runGitRemote(cwd, ["rev-parse", "--abbrev-ref", "HEAD"]);
  const name = r.stdout.trim();
  // `rev-parse --abbrev-ref` answers the literal "HEAD" when detached, which is
  // not a branch name and must not be handed to `push`/`pull` as one.
  if (r.exitCode !== 0 || !name || name === "HEAD") return null;
  return name;
}

/**
 * Ahead/behind against the upstream REF (`refs/remotes/...`), not against the
 * remote itself — deliberately the opposite trade-off from
 * [checkBranchAgainstRemote], and for a different job.
 *
 * This one rides every `git status` refresh, so it must cost nothing and reach
 * nothing: an `ls-remote` here would become one network round trip per checkout
 * every 10 seconds on the backstop poll alone. The counts it reports are
 * therefore as fresh as the last fetch — which is exactly the contract VS
 * Code's own ↑↓ indicator has, and pulling is what refreshes it. When the app
 * needs the truth it asks for a probe (`git:sync-status` with `probeRemote`),
 * and that path uses [checkBranchAgainstRemote].
 */
export async function readSyncState(cwd: string): Promise<GitSyncState> {
  const base = await readSyncCounts(cwd);
  const [{ name, email }, unpushed] = await Promise.all([
    // An unborn HEAD has no history rows to tag with an identity.
    base.head ? readIdentity(cwd) : Promise.resolve({ name: null, email: null }),
    // Nothing is unpushed on a branch level with its upstream, an unborn HEAD
    // has no commits to list, and with no remote at all every commit would
    // count as unpushed, which is noise rather than a push to make; skipping
    // the spawn keeps the common poll tick to the spawns it already made. Both
    // this and the identity are cached (see [readUnpushed], [readIdentity]).
    base.head && (base.ahead > 0 || (!base.hasUpstream && base.hasRemote))
      ? readUnpushed(cwd, base.head, base.remote, base.remoteBranch)
      : Promise.resolve([] as string[]),
  ]);
  return {
    ...base,
    ...(name ? { userName: name } : {}),
    ...(email ? { userEmail: email } : {}),
    unpushed,
  };
}

// A checkout's git dirs never move, so the one spawn that finds them is paid
// once. A failure is not cached: a checkout that is not a repo yet may be
// `git init`ed later.
const gitDirsCache = new Map<string, GitDirs>();

async function gitDirsFor(cwd: string): Promise<GitDirs | null> {
  const hit = gitDirsCache.get(cwd);
  if (hit) return hit;
  const dirs = await resolveGitDirs(cwd);
  if (dirs) gitDirsCache.set(cwd, dirs);
  return dirs;
}

interface IdentityEntry {
  files: string[];
  stamp: string;
  name: string | null;
  email: string | null;
}

// Keyed by checkout path. Bounded by the checkouts a host ever shows, each entry
// a few strings, so it is not evicted.
const identityCache = new Map<string, IdentityEntry>();

function configStamp(files: string[]): string {
  return files.map(signature).join("|");
}

async function readUserConfig(
  cwd: string,
): Promise<{ name: string | null; email: string | null }> {
  const [name, email] = await Promise.all([
    readConfig(cwd, "user.name"),
    readConfig(cwd, "user.email"),
  ]);
  return { name, email };
}

/**
 * `user.name`/`user.email`, re-read from git only when a config file that can
 * supply them changed. This rides every sync-state tick, and two `git config`
 * spawns per checkout per tick is a cost the background poll must not pay.
 *
 * A stat of the repo config, `config.worktree`, and the global files is a
 * syscall rather than a process and is what invalidates: git rewrites a config
 * file via lock-and-rename, so `git config` edits move the stamp. A linked
 * worktree's shared `config` lives in the common dir, not under the checkout,
 * hence [gitDirsFor]. Deliberately not tracked: system config and
 * `include`/`includeIf` targets; an identity changed only there is picked up
 * when the host restarts. A TTL was rejected because it would show a stale
 * identity for its whole length after the user edits config.
 */
async function readIdentity(
  cwd: string,
): Promise<{ name: string | null; email: string | null }> {
  let entry = identityCache.get(cwd);
  if (!entry) {
    const dirs = await gitDirsFor(cwd);
    if (!dirs) return readUserConfig(cwd);
    const home = homedir();
    const xdg = process.env.XDG_CONFIG_HOME || join(home, ".config");
    const files = [
      join(dirs.commonDir, "config"),
      join(dirs.gitDir, "config.worktree"),
      join(home, ".gitconfig"),
      join(xdg, "git", "config"),
    ];
    // A stamp no real one can equal, so the first read always fills the entry.
    entry = { files, stamp: "\0", name: null, email: null };
  }
  const stamp = configStamp(entry.files);
  if (stamp !== entry.stamp) {
    entry = { ...entry, stamp, ...(await readUserConfig(cwd)) };
    identityCache.set(cwd, entry);
  }
  return { name: entry.name, email: entry.email };
}

async function readConfig(cwd: string, key: string): Promise<string | null> {
  const r = await runGitRemote(cwd, ["config", "--get", key]);
  const v = r.exitCode === 0 ? r.stdout.trim() : "";
  return v || null;
}

interface UnpushedEntry {
  key: string;
  shas: string[];
}

const unpushedCache = new Map<string, UnpushedEntry>();

/**
 * Shas on HEAD that no remote-tracking ref has. The answer moves only with
 * HEAD or a remote ref, so it is keyed on the head sha plus stats of the files
 * a fetch or push rewrites: `packed-refs`, `FETCH_HEAD` and the loose ref of
 * the push target. Without the cache every poll tick of every unpublished
 * (`antgrid/*`) branch would spawn a `rev-list`.
 */
async function readUnpushed(
  cwd: string,
  head: string,
  remote: string | null,
  remoteBranch: string | null,
): Promise<string[]> {
  const dirs = await gitDirsFor(cwd);
  const key = dirs
    ? [
        head,
        signature(join(dirs.commonDir, "packed-refs")),
        signature(join(dirs.commonDir, "FETCH_HEAD")),
        remote && remoteBranch
          ? signature(join(dirs.commonDir, "refs", "remotes", remote, remoteBranch))
          : "",
      ].join("|")
    : null;
  const hit = unpushedCache.get(cwd);
  if (key && hit?.key === key) return hit.shas;

  const r = await runGitRemote(cwd, [
    "rev-list", `--max-count=${UNPUSHED_CAP}`, "HEAD", "--not", "--remotes",
  ]);
  if (r.exitCode !== 0) return [];
  const shas = r.stdout.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
  if (key) unpushedCache.set(cwd, { key, shas });
  return shas;
}

async function readSyncCounts(cwd: string): Promise<GitSyncState> {
  // One spawn for both: options apply only to the arguments after them, so this
  // prints the sha, then the abbreviated name. An unborn HEAD fails the whole
  // command and leaves both null — the same answer `currentBranch` gives.
  const r = await runGitRemote(cwd, ["rev-parse", "HEAD", "--abbrev-ref", "HEAD"]);
  const [shaLine, nameLine] = r.exitCode === 0 ? r.stdout.trim().split(/\r?\n/) : [];
  const head = shaLine?.trim() || null;
  const name = nameLine?.trim();
  // The literal "HEAD" is what a detached HEAD abbreviates to — see [currentBranch].
  const branch = name && name !== "HEAD" ? name : null;
  if (!branch) {
    // A detached HEAD still has remotes; reporting `hasRemote` lets the app say
    // "detached" rather than "no remote", which is a different fix.
    const remotes = await runGitRemote(cwd, ["remote"]);
    return {
      ...EMPTY_SYNC_STATE,
      head,
      hasRemote: remotes.exitCode === 0 && remotes.stdout.trim().length > 0,
    };
  }

  const target = await resolvePushTarget(cwd, branch);
  if (!target) return { ...EMPTY_SYNC_STATE, branch, head };

  const base = {
    branch,
    head,
    remote: target.remote,
    remoteBranch: target.remoteBranch,
    hasRemote: true,
    tracked: target.tracked,
  };

  // `@{upstream}` resolves only for a branch with tracking config AND a present
  // remote ref, which is precisely the condition for counts to mean anything.
  // Without the config half it CANNOT resolve, so the rev-list below would
  // spawn a git only to exit 128 — which is every `antgrid/*` isolated branch,
  // on every poll tick, forever. The value returned here is the one that arm
  // produced. Keyed on the config, never on `target.tracked`: see
  // [resolvePushTarget].
  if (!target.hasTrackingConfig) {
    return { ...base, ahead: 0, behind: 0, hasUpstream: false };
  }

  // Its failure is the `hasUpstream: false` signal — never an error.
  const counts = await runGitRemote(cwd, [
    "rev-list", "--left-right", "--count", `${branch}@{upstream}...${branch}`,
  ]);
  if (counts.exitCode !== 0) {
    return { ...base, ahead: 0, behind: 0, hasUpstream: false };
  }

  const [behindRaw, aheadRaw] = counts.stdout.trim().split(/\s+/);
  const behind = Number(behindRaw);
  const ahead = Number(aheadRaw);
  if (!Number.isFinite(behind) || !Number.isFinite(ahead)) {
    return { ...base, ahead: 0, behind: 0, hasUpstream: false };
  }
  return { ...base, ahead, behind, hasUpstream: true };
}

function fail(
  op: "push" | "pull",
  branch: string | null,
  kind: GitSyncFailureKind,
  error: string,
  extra: Partial<GitSyncResult> = {},
): GitSyncResult {
  return { success: false, op, branch, failureKind: kind, error, ...extra };
}

/**
 * Push the current branch, setting an upstream on a branch that has none.
 *
 * NEVER `--force` or `--force-with-lease`, under any failure. A force push is
 * an unrecoverable action the Handler takes a snapshot before allowing
 * (`force_push` in `HandlerSnapshotWire`); it has no business behind a one-tap
 * control that a phone can reach. A rejected push returns the rejection intact
 * so the app can hand it to the agent, which reconciles it deliberately.
 */
export async function gitPush(cwd: string): Promise<GitSyncResult> {
  const branch = await currentBranch(cwd);
  if (!branch) {
    return fail("push", null, "detached", "HEAD is detached — check out a branch first");
  }

  const target = await resolvePushTarget(cwd, branch);
  if (!target) return fail("push", branch, "no-remote", "This repository has no remote");

  // `resolvePushTarget` falls back to same-name-on-origin for an untracked
  // branch, which is only a safe guess when there is one obvious remote. With
  // several and no `origin`, picking the first would publish the branch to
  // whichever remote sorted first — a wrong destination the user cannot undo.
  if (!target.tracked) {
    const remotes = await runGitRemote(cwd, ["remote"]);
    const names = remotes.stdout.split(/\r?\n/).map((n) => n.trim()).filter(Boolean);
    if (names.length > 1 && !names.includes("origin")) {
      return fail(
        "push",
        branch,
        "ambiguous-remote",
        `'${branch}' has no upstream and this repository has ${names.length} remotes`,
        { remote: target.remote, remoteBranch: target.remoteBranch },
      );
    }
  }

  const args = target.tracked
    ? ["push"]
    : ["push", "-u", target.remote, `${branch}:${target.remoteBranch}`];
  const res = await runGitRemote(cwd, args, TRANSFER_TIMEOUT_MS);
  const base = { op: "push" as const, branch, remote: target.remote, remoteBranch: target.remoteBranch };
  const command = `git ${args.join(" ")}`;

  if (res.exitCode !== 0) {
    const stderr = res.stderr.trim();
    return {
      ...base,
      success: false,
      failureKind: classifySyncFailure(stderr, res.exitCode),
      error: stderr || `git push exited ${res.exitCode}`,
      command,
      stderr,
    };
  }

  // "Everything up-to-date" is git's own wording and arrives on STDERR, which
  // is why success is decided by the exit code alone and this only picks copy.
  const upToDate = res.stderr.includes("Everything up-to-date");
  return {
    ...base,
    success: true,
    summary: upToDate
      ? "Already up to date"
      : `Pushed ${branch} to ${target.remote}/${target.remoteBranch}`,
    command,
  };
}

/**
 * Fetch, then fast-forward only.
 *
 * `--ff-only` is the whole safety property: a diverged branch leaves HEAD, the
 * index and the worktree byte-identical and reports `diverged`, instead of
 * merging (a merge commit nobody asked for) or rebasing (a repo left mid-rebase
 * with no UI able to finish it). Reconciling a diverged branch is exactly the
 * judgement call the agent handoff exists for.
 */
export async function gitPull(cwd: string): Promise<GitSyncResult> {
  const branch = await currentBranch(cwd);
  if (!branch) {
    return fail("pull", null, "detached", "HEAD is detached — check out a branch first");
  }

  const target = await resolvePushTarget(cwd, branch);
  if (!target) return fail("pull", branch, "no-remote", "This repository has no remote");

  const base = { op: "pull" as const, branch, remote: target.remote, remoteBranch: target.remoteBranch };

  // Checked BEFORE the fetch, not left to `pull` to refuse: git's own refusal
  // names the files it would clobber only sometimes, and this is the one
  // failure the user can act on without the agent (commit, or stash).
  const unmerged = await runGitRemote(cwd, ["ls-files", "--unmerged"]);
  if (unmerged.exitCode === 0 && unmerged.stdout.trim().length > 0) {
    return fail("pull", branch, "conflict", "Resolve the merge conflicts in this checkout first", base);
  }

  const fetchArgs = ["fetch", target.remote, target.remoteBranch];
  const fetched = await runGitRemote(cwd, fetchArgs, TRANSFER_TIMEOUT_MS);
  if (fetched.exitCode !== 0) {
    const stderr = fetched.stderr.trim();
    return {
      ...base,
      success: false,
      failureKind: classifySyncFailure(stderr, fetched.exitCode),
      error: stderr || `git fetch exited ${fetched.exitCode}`,
      command: `git ${fetchArgs.join(" ")}`,
      stderr,
    };
  }

  const before = await runGitRemote(cwd, ["rev-parse", "HEAD"]);
  const pullArgs = ["pull", "--ff-only"];
  const res = await runGitRemote(cwd, pullArgs, TRANSFER_TIMEOUT_MS);
  const command = `git ${pullArgs.join(" ")}`;

  if (res.exitCode !== 0) {
    const stderr = res.stderr.trim();
    return {
      ...base,
      success: false,
      failureKind: classifySyncFailure(stderr, res.exitCode),
      error: stderr || `git pull exited ${res.exitCode}`,
      command,
      stderr,
    };
  }

  const after = await runGitRemote(cwd, ["rev-parse", "HEAD"]);
  const moved = before.stdout.trim() !== after.stdout.trim();
  return {
    ...base,
    success: true,
    summary: moved
      ? `Updated ${branch} from ${target.remote}/${target.remoteBranch}`
      : "Already up to date",
    command,
  };
}
