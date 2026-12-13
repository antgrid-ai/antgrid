import { existsSync, realpathSync } from "node:fs";
import { resolve } from "node:path";
import { parseWorktreeList } from "../worktrees/git-worktree-list";
import { INDEX_LOCK_RETRY_MS, type LeadGit } from "./contracts";

// The only writes this module makes are `merge --ff-only <sha>` in the project
// folder and `fetch . <sha>:refs/heads/<base>` when the base is checked out
// nowhere. Both name the sha the caller proved, never a branch name, so a
// commit that lands on the worker branch afterwards cannot reach the base.
// The caller holds the project's worktree lock.

export type IntegrateResult =
  | { ok: true; mergedSha: string; mode: "ff_in_folder" | "fetch_ref" }
  | {
      ok: false;
      code: "BASE_CHECKED_OUT_ELSEWHERE" | "BASE_DIRTY" | "BASE_MOVED" | "NOT_FAST_FORWARD" | "INTEGRATE_FAILED";
      reason?: "busy";
      /** The folder was left changed by a merge that did not complete. */
      partial?: boolean;
      detail: string;
    };

export interface IntegrateArgs {
  repoPath: string;
  base: string;
  branch: string;
  expectedBaseSha: string;
  branchSha: string;
}

const DETAIL_MAX = 200;

function canonical(path: string): string {
  try { return realpathSync.native(path); } catch { return resolve(path); }
}

function samePath(a: string, b: string): boolean {
  const left = canonical(a);
  const right = canonical(b);
  return process.platform === "win32" ? left.toLowerCase() === right.toLowerCase() : left === right;
}

/** Exit codes only: locale-dependent prose is never parsed. */
export async function isAncestor(git: LeadGit, cwd: string, ancestor: string, descendant: string): Promise<boolean> {
  const run = await git(cwd, ["merge-base", "--is-ancestor", ancestor, descendant]);
  return run.exitCode === 0;
}

/** Untracked files count as dirty; a failed status counts as not clean. */
export async function isCleanTree(git: LeadGit, cwd: string): Promise<boolean> {
  const run = await git(cwd, ["status", "--porcelain=v1", "-uall"]);
  return run.exitCode === 0 && run.stdout.trim() === "";
}

export async function revParse(git: LeadGit, cwd: string, ref: string): Promise<string | null> {
  const run = await git(cwd, ["rev-parse", "--verify", "--quiet", `${ref}^{commit}`]);
  return run.exitCode === 0 ? run.stdout.trim() : null;
}

export async function gitDirPath(git: LeadGit, cwd: string, name: string): Promise<string | null> {
  const run = await git(cwd, ["rev-parse", "--git-path", name]);
  if (run.exitCode !== 0) return null;
  const out = run.stdout.trim();
  return out ? resolve(cwd, out) : null;
}

const realSleep = (ms: number): Promise<void> => new Promise((done) => setTimeout(done, ms));

export async function integrateBranch(
  git: LeadGit,
  args: IntegrateArgs,
  deps: { sleep?(ms: number): Promise<void> } = {},
): Promise<IntegrateResult> {
  const { repoPath, base, expectedBaseSha, branchSha } = args;
  const sleep = deps.sleep ?? realSleep;
  const baseRef = `refs/heads/${base}`;

  const list = await git(repoPath, ["worktree", "list", "--porcelain", "-z"]);
  if (list.exitCode !== 0) return { ok: false, code: "INTEGRATE_FAILED", detail: "Git could not list this project's worktrees." };
  const holders = parseWorktreeList(list.stdout).filter((entry) => entry.branch === baseRef);

  if (holders.some((entry) => samePath(entry.path, repoPath))) {
    return integrateInFolder(git, args, sleep);
  }
  if (holders.length > 0) {
    return { ok: false, code: "BASE_CHECKED_OUT_ELSEWHERE", detail: holders[0].path };
  }

  if (!(await isAncestor(git, repoPath, expectedBaseSha, branchSha))) {
    return { ok: false, code: "NOT_FAST_FORWARD", detail: "The branch is not ahead of the base." };
  }
  if ((await revParse(git, repoPath, baseRef)) !== expectedBaseSha) {
    return { ok: false, code: "BASE_MOVED", detail: "The base moved after the branch was checked." };
  }
  // No leading `+`: git itself refuses anything that is not a fast-forward.
  const fetched = await git(repoPath, ["fetch", ".", `${branchSha}:${baseRef}`]);
  if (fetched.exitCode !== 0) {
    const now = await revParse(git, repoPath, baseRef);
    if (now !== expectedBaseSha) return { ok: false, code: "BASE_MOVED", detail: "The base moved while it was being updated." };
    return { ok: false, code: "INTEGRATE_FAILED", detail: fetched.stderr.trim().slice(0, DETAIL_MAX) };
  }
  if ((await revParse(git, repoPath, baseRef)) !== branchSha) {
    return { ok: false, code: "BASE_MOVED", detail: "The base is not at the merged commit." };
  }
  return { ok: true, mergedSha: branchSha, mode: "fetch_ref" };
}

async function integrateInFolder(
  git: LeadGit,
  args: IntegrateArgs,
  sleep: (ms: number) => Promise<void>,
): Promise<IntegrateResult> {
  const { repoPath, expectedBaseSha, branchSha } = args;

  // A concurrent git command in the folder holds index.lock briefly; waiting
  // beats failing a merge that would have succeeded a moment later.
  const lock = await gitDirPath(git, repoPath, "index.lock");
  if (lock) {
    for (const wait of INDEX_LOCK_RETRY_MS) {
      if (!existsSync(lock)) break;
      await sleep(wait);
    }
    if (existsSync(lock)) return { ok: false, code: "INTEGRATE_FAILED", reason: "busy", detail: "index.lock" };
  }

  if (!(await isCleanTree(git, repoPath))) {
    return { ok: false, code: "BASE_DIRTY", detail: "The project folder has uncommitted changes." };
  }
  if ((await revParse(git, repoPath, "HEAD")) !== expectedBaseSha) {
    return { ok: false, code: "BASE_MOVED", detail: "The base moved after the branch was checked." };
  }
  if (!(await isAncestor(git, repoPath, expectedBaseSha, branchSha))) {
    return { ok: false, code: "NOT_FAST_FORWARD", detail: "The branch is not ahead of the base." };
  }

  const merged = await git(repoPath, ["merge", "--ff-only", "--no-edit", branchSha]);
  if (merged.exitCode !== 0) {
    return afterFailure(git, repoPath, merged.stderr.trim().slice(0, DETAIL_MAX));
  }
  if ((await revParse(git, repoPath, "HEAD")) !== branchSha) {
    return afterFailure(git, repoPath, "The base is not at the merged commit.");
  }
  return { ok: true, mergedSha: branchSha, mode: "ff_in_folder" };
}

async function afterFailure(git: LeadGit, repoPath: string, detail: string): Promise<IntegrateResult> {
  const clean = await isCleanTree(git, repoPath);
  return { ok: false, code: "INTEGRATE_FAILED", detail, ...(clean ? {} : { partial: true }) };
}
