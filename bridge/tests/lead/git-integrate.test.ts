import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { existsSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { defaultLeadGit } from "../../src/lead/contracts";
import { gitDirPath, integrateBranch, isAncestor, isCleanTree, revParse } from "../../src/lead/git-integrate";
import { addWorkerCopy, commitFile, git, makeRepo, spyGit } from "./support/git-repo";

const FORBIDDEN = ["update-ref", "branch", "reset", "push", "rebase", "checkout", "switch", "stash", "clean", "commit"];

describe("integrateBranch", () => {
  let rig: Awaited<ReturnType<typeof makeRepo>>;
  let repo: string;
  let base: string;
  let worker: string;
  let branchSha: string;

  beforeEach(async () => {
    rig = await makeRepo();
    repo = rig.repo;
    base = await git(repo, ["rev-parse", "HEAD"]);
    worker = await addWorkerCopy(repo, rig.abDir, "task/one");
    branchSha = await commitFile(worker, "feature.txt", "feature\n", "feature");
  });
  afterEach(() => rig.cleanup());

  const args = (over: Partial<Parameters<typeof integrateBranch>[1]> = {}) => ({
    repoPath: repo, base: "development", branch: "task/one", expectedBaseSha: base, branchSha, ...over,
  });

  test("ff in folder when development is checked out and clean", async () => {
    const result = await integrateBranch(defaultLeadGit, args());
    expect(result).toEqual({ ok: true, mergedSha: branchSha, mode: "ff_in_folder" });
    expect(await git(repo, ["rev-parse", "HEAD"])).toBe(branchSha);
  });

  test("refuses any untracked file in the folder", async () => {
    writeFileSync(join(repo, "scratch.txt"), "x");
    const result = await integrateBranch(defaultLeadGit, args());
    expect(result).toMatchObject({ ok: false, code: "BASE_DIRTY" });
    expect(await git(repo, ["rev-parse", "HEAD"])).toBe(base);
    expect(existsSync(join(repo, "scratch.txt"))).toBe(true);
  });

  test("refuses when HEAD moved since expectedBaseSha (CAS)", async () => {
    await commitFile(repo, "other.txt", "o\n", "other");
    const result = await integrateBranch(defaultLeadGit, args());
    expect(result).toMatchObject({ ok: false, code: "BASE_MOVED" });
  });

  test("refuses non-fast-forward by is-ancestor, without touching the folder", async () => {
    const side = await addWorkerCopy(repo, rig.abDir, "task/side");
    const sideSha = await commitFile(side, "side.txt", "s\n", "side");
    // Base gains a commit, so the side branch no longer descends from it.
    const moved = await commitFile(repo, "other.txt", "o\n", "other");
    const spy = spyGit();
    const result = await integrateBranch(spy.git, args({ branchSha: sideSha, expectedBaseSha: moved }));
    expect(result).toMatchObject({ ok: false, code: "NOT_FAST_FORWARD" });
    expect(spy.calls.some((c) => c[0] === "merge" && c[1] !== "--is-ancestor")).toBe(false);
    expect(await git(repo, ["status", "--porcelain"])).toBe("");
    expect(await git(repo, ["rev-parse", "HEAD"])).toBe(moved);
  });

  test("merges the sha read at claim, not a later branch tip", async () => {
    await commitFile(worker, "late.txt", "late\n", "late");
    const result = await integrateBranch(defaultLeadGit, args());
    expect(result).toMatchObject({ ok: true });
    expect(await git(repo, ["rev-parse", "HEAD"])).toBe(branchSha);
  });

  test("fetch . branch:development when checked out nowhere", async () => {
    await git(repo, ["checkout", "-q", "-b", "other"]);
    const result = await integrateBranch(defaultLeadGit, args());
    expect(result).toEqual({ ok: true, mergedSha: branchSha, mode: "fetch_ref" });
    expect(await git(repo, ["rev-parse", "refs/heads/development"])).toBe(branchSha);
    expect(await git(repo, ["rev-parse", "HEAD"])).toBe(base);
  });

  test("refuses when development is checked out in another worktree", async () => {
    await git(repo, ["checkout", "-q", "-b", "other"]);
    await git(repo, ["worktree", "add", "-q", join(rig.abDir, "wt", "dev"), "development"]);
    const elsewhere = realpathSync.native(join(rig.abDir, "wt", "dev"));
    const result = await integrateBranch(defaultLeadGit, args());
    expect(result).toMatchObject({ ok: false, code: "BASE_CHECKED_OUT_ELSEWHERE" });
    if (!result.ok) expect(realpathSync.native(result.detail)).toBe(elsewhere);
  });

  test("never calls update-ref/branch -f/reset", async () => {
    const spy = spyGit();
    await integrateBranch(spy.git, args());
    await git(repo, ["reset", "-q", "--hard", base]);
    await git(repo, ["checkout", "-q", "-b", "other"]);
    await integrateBranch(spy.git, args());
    expect(spy.calls.filter((c) => FORBIDDEN.includes(c[0]))).toEqual([]);
  });

  test("git runs with LC_ALL=C", async () => {
    const run = await defaultLeadGit(repo, ["-c", "alias.envlc=!printenv LC_ALL", "envlc"]);
    expect(run.stdout.trim()).toBe("C");
  });

  test("an index.lock that clears within the retries merges; one that stays raises busy", async () => {
    const lock = (await gitDirPath(defaultLeadGit, repo, "index.lock"))!;
    writeFileSync(lock, "");
    const waits: number[] = [];
    const cleared = await integrateBranch(defaultLeadGit, args(), {
      sleep: async (ms) => { waits.push(ms); if (waits.length === 2) rmSync(lock); },
    });
    expect(cleared).toMatchObject({ ok: true });
    expect(waits).toEqual([250, 1000]);

    await git(repo, ["reset", "-q", "--hard", base]);
    writeFileSync(lock, "");
    const stuck: number[] = [];
    const busy = await integrateBranch(defaultLeadGit, args(), { sleep: async (ms) => { stuck.push(ms); } });
    expect(busy).toMatchObject({ ok: false, code: "INTEGRATE_FAILED", reason: "busy" });
    expect(stuck).toEqual([250, 1000, 4000]);
    rmSync(lock);
  });

  test("a failed merge that leaves the folder dirty sets partial", async () => {
    const result = await integrateBranch(
      async (cwd, a) => {
        if (a[0] === "merge" && a[1] === "--ff-only") {
          writeFileSync(join(cwd, "half.txt"), "half");
          return { exitCode: 1, stdout: "", stderr: "boom" };
        }
        return defaultLeadGit(cwd, a);
      },
      args(),
    );
    expect(result).toMatchObject({ ok: false, code: "INTEGRATE_FAILED", partial: true, detail: "boom" });
  });

  test("helpers answer from exit codes", async () => {
    expect(await isAncestor(defaultLeadGit, repo, base, branchSha)).toBe(true);
    expect(await isAncestor(defaultLeadGit, repo, branchSha, base)).toBe(false);
    expect(await isCleanTree(defaultLeadGit, repo)).toBe(true);
    expect(await revParse(defaultLeadGit, repo, "nope")).toBeNull();
    expect(await revParse(defaultLeadGit, repo, "development")).toBe(base);
  });
});
