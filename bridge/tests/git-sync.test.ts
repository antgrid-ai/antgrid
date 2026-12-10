import { describe, it, expect, beforeEach, afterEach, spyOn } from "bun:test";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { classifySyncFailure, gitPull, gitPush, readSyncState } from "../src/git-sync";
import type { GitSyncFailureKind } from "../src/git-sync";

async function run(cwd: string, args: string[]) {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
  await proc.exited;
}

async function capture(cwd: string, args: string[]): Promise<string> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
  const out = await new Response(proc.stdout).text();
  await proc.exited;
  return out.trim();
}

async function commit(cwd: string, body: string) {
  writeFileSync(join(cwd, "f.txt"), body);
  await run(cwd, ["add", "."]);
  await run(cwd, ["commit", "-m", body]);
}

/** Bare repo as `origin` + a clone on `main`. A path remote keeps the whole
 *  suite offline — no push or fetch here ever leaves the filesystem. Same
 *  fixture shape as git-branch-remote-state.test.ts. */
async function makeRepoWithRemote(root: string) {
  const bare = join(root, "origin.git");
  const work = join(root, "work");
  await run(root, ["init", "--bare", "-b", "main", bare]);
  await run(root, ["clone", bare, work]);
  await run(work, ["config", "user.email", "test@antgrid.local"]);
  await run(work, ["config", "user.name", "Test"]);
  await run(work, ["checkout", "-b", "main"]);
  await commit(work, "one");
  await run(work, ["push", "-u", "origin", "main"]);
  return { bare, work };
}

/** A second clone, used to advance `origin` behind the first one's back. */
async function makeSecondClone(root: string, bare: string) {
  const other = join(root, "other");
  await run(root, ["clone", bare, other]);
  await run(other, ["config", "user.email", "other@antgrid.local"]);
  await run(other, ["config", "user.name", "Other"]);
  return other;
}

describe("readSyncState", () => {
  let dir: string;
  beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "antgrid-git-sync-")); });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it("reports a freshly pushed branch as level with its upstream", async () => {
    const { work } = await makeRepoWithRemote(dir);
    const state = await readSyncState(work);
    expect(state).toMatchObject({
      branch: "main",
      remote: "origin",
      remoteBranch: "main",
      ahead: 0,
      behind: 0,
      hasUpstream: true,
      hasRemote: true,
    });
  });

  it("counts local commits as ahead", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await commit(work, "two");
    await commit(work, "three");
    const state = await readSyncState(work);
    expect(state.ahead).toBe(2);
    expect(state.behind).toBe(0);
  });

  it("counts fetched-but-unmerged commits as behind", async () => {
    const { bare, work } = await makeRepoWithRemote(dir);
    const other = await makeSecondClone(dir, bare);
    await commit(other, "remote-two");
    await run(other, ["push"]);

    // The counts read `refs/remotes`, so they move on the FETCH — which is the
    // documented contract, and why pulling is what refreshes the indicator.
    await run(work, ["fetch", "origin", "main"]);
    const state = await readSyncState(work);
    expect(state.behind).toBe(1);
    expect(state.ahead).toBe(0);
  });

  it("reports a branch with no upstream, without inventing counts", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await run(work, ["checkout", "-b", "feature"]);
    await commit(work, "feature-one");

    const state = await readSyncState(work);
    expect(state.hasUpstream).toBe(false);
    expect(state.hasRemote).toBe(true);
    // `resolvePushTarget` guesses same-name-on-origin, which is what a first
    // push would create — but the counts stay 0 rather than being guessed too.
    expect(state.remote).toBe("origin");
    expect(state.ahead).toBe(0);
    expect(state.behind).toBe(0);
  });

  it("reports a repository with no remote at all", async () => {
    const solo = join(dir, "solo");
    await run(dir, ["init", "-b", "main", solo]);
    await run(solo, ["config", "user.email", "test@antgrid.local"]);
    await run(solo, ["config", "user.name", "Test"]);
    await commit(solo, "one");

    const state = await readSyncState(solo);
    expect(state).toMatchObject({ branch: "main", hasRemote: false, hasUpstream: false });
  });

  it("reports a detached HEAD as having no branch, but keeps hasRemote", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await commit(work, "two");
    const head = await capture(work, ["rev-parse", "HEAD~1"]);
    await run(work, ["checkout", "--detach", head]);

    const state = await readSyncState(work);
    // `rev-parse --abbrev-ref` answers the literal "HEAD" here; reporting that
    // as a branch name would hand it to push/pull as one.
    expect(state.branch).toBeNull();
    expect(state.hasRemote).toBe(true);
  });

  it("reads the checkout's git identity, and omits it when unset", async () => {
    const { work } = await makeRepoWithRemote(dir);
    const state = await readSyncState(work);
    expect(state.userName).toBe("Test");
    expect(state.userEmail).toBe("test@antgrid.local");

    await run(work, ["config", "--unset", "user.name"]);
    await run(work, ["config", "--unset", "user.email"]);
    // A global identity on the machine running the suite would still resolve,
    // so only assert absence when none leaks in.
    const globalName = await capture(work, ["config", "--get", "user.name"]);
    const after = await readSyncState(work);
    if (!globalName) expect(after.userName).toBeUndefined();
  });

  it("does not re-read the identity while config is unchanged, and does when it changes", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await readSyncState(work);
    const real = Bun.spawn;
    const configReads: string[][] = [];
    const spy = spyOn(Bun, "spawn").mockImplementation(((cmd: string[], ...rest: unknown[]) => {
      if (cmd.includes("config") && cmd.includes("--get") && cmd.some((a) => a.startsWith("user."))) configReads.push(cmd);
      return (real as (...a: unknown[]) => unknown)(cmd, ...rest);
    }) as typeof Bun.spawn);
    try {
      const again = await readSyncState(work);
      expect(configReads).toEqual([]);
      expect(again.userName).toBe("Test");

      await run(work, ["config", "user.name", "Renamed"]);
      const changed = await readSyncState(work);
      expect(changed.userName).toBe("Renamed");
      expect(configReads.length).toBeGreaterThan(0);
    } finally {
      spy.mockRestore();
    }
  });

  it("lists unpushed commits newest first when ahead", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await commit(work, "two");
    await commit(work, "three");
    const state = await readSyncState(work);
    const expected = (await capture(work, ["rev-list", "HEAD~2..HEAD"])).split("\n");
    expect(state.unpushed).toEqual(expected);
    expect(state.unpushed).toHaveLength(2);
  });

  it("does not re-run rev-list for unchanged head and refs, and does when a ref moves", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await run(work, ["checkout", "-b", "feature"]);
    await commit(work, "feature-one");
    const first = await readSyncState(work);
    expect(first.unpushed).toHaveLength(1);

    const real = Bun.spawn;
    const listings: string[][] = [];
    const spy = spyOn(Bun, "spawn").mockImplementation(((cmd: string[], ...rest: unknown[]) => {
      if (cmd.includes("rev-list") && cmd.includes("--remotes")) listings.push(cmd);
      return (real as (...a: unknown[]) => unknown)(cmd, ...rest);
    }) as typeof Bun.spawn);
    try {
      const again = await readSyncState(work);
      expect(listings).toEqual([]);
      expect(again.unpushed).toEqual(first.unpushed);

      await run(work, ["push", "origin", "feature"]);
      const pushed = await readSyncState(work);
      expect(listings.length).toBe(1);
      expect(pushed.unpushed ?? []).toEqual([]);
    } finally {
      spy.mockRestore();
    }
  });

  it("lists nothing unpushed when level with the upstream", async () => {
    const { work } = await makeRepoWithRemote(dir);
    const state = await readSyncState(work);
    expect(state.unpushed ?? []).toEqual([]);
  });

  it("lists every commit of a never-pushed branch not on any remote ref", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await run(work, ["checkout", "-b", "feature"]);
    await commit(work, "feature-one");
    await commit(work, "feature-two");
    const state = await readSyncState(work);
    expect(state.hasUpstream).toBe(false);
    expect(state.unpushed).toEqual(
      (await capture(work, ["rev-list", "main..HEAD"])).split("\n"),
    );
    expect(state.unpushed).toHaveLength(2);
  });

  it("reports head as the sha HEAD resolves to", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await commit(work, "two");

    const state = await readSyncState(work);
    expect(state.head).toBe(await capture(work, ["rev-parse", "HEAD"]));
    expect(state.head).toMatch(/^[0-9a-f]{40,64}$/);
    expect(state.branch).toBe("main");
  });

  // An unborn HEAD fails `rev-parse` outright, so both halves of the combined
  // read come back null; it must not be mistaken for a detached HEAD with a sha.
  it("reports an unborn repository with null head and null branch", async () => {
    const empty = join(dir, "empty");
    await run(dir, ["init", "-b", "main", empty]);

    const state = await readSyncState(empty);
    expect(state.head).toBeNull();
    expect(state.branch).toBeNull();
    expect(state.hasRemote).toBe(false);
    expect(state.hasUpstream).toBe(false);
  });

  it("keeps head on a detached HEAD while branch is null", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await commit(work, "two");
    const target = await capture(work, ["rev-parse", "HEAD~1"]);
    await run(work, ["checkout", "--detach", target]);

    const state = await readSyncState(work);
    expect(state.branch).toBeNull();
    expect(state.head).toBe(target);
  });

  // `readSyncState` skips the `rev-list --left-right --count` entirely when no
  // `branch.<n>.remote` is configured — the shape it produces has to stay the
  // one that arm's exit-128 produced, and the skip must not swallow the
  // legitimate failure path or a `.` remote's real counts.
  it("a branch with no tracking config at all reports the same shape the upstream read did", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await run(work, ["checkout", "-b", "antgrid/isolated"]);
    await commit(work, "isolated-one");
    expect(await capture(work, ["config", "--get", "branch.antgrid/isolated.remote"])).toBe("");

    const state = await readSyncState(work);
    expect(state).toMatchObject({
      branch: "antgrid/isolated",
      hasUpstream: false,
      hasRemote: true,
      ahead: 0,
      behind: 0,
    });
  });

  it("a branch WITH tracking config but a missing remote ref still runs the upstream read", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await run(work, ["checkout", "-b", "ghost"]);
    await commit(work, "ghost-one");
    // Tracking config pointing at a ref that was never pushed: `@{upstream}`
    // fails, and that failure — not a skip — is what reports hasUpstream.
    await run(work, ["config", "branch.ghost.remote", "origin"]);
    await run(work, ["config", "branch.ghost.merge", "refs/heads/ghost"]);

    const state = await readSyncState(work);
    expect(state).toMatchObject({
      branch: "ghost",
      remote: "origin",
      remoteBranch: "ghost",
      hasUpstream: false,
      ahead: 0,
      behind: 0,
    });
  });

  it("a branch tracking a LOCAL branch still resolves @{upstream} with real counts", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await run(work, ["checkout", "-b", "local-base"]);
    await commit(work, "base-two");
    await run(work, ["checkout", "-b", "on-top"]);
    // `.` is the remote git itself writes for a branch that tracks a local one
    // — `resolvePushTarget` reports `tracked: false` for it while `@{upstream}`
    // genuinely resolves, which is why the skip keys on the CONFIG.
    await run(work, ["config", "branch.on-top.remote", "."]);
    await run(work, ["config", "branch.on-top.merge", "refs/heads/local-base"]);
    await commit(work, "on-top-one");

    const state = await readSyncState(work);
    expect(state.hasUpstream).toBe(true);
    expect(state.ahead).toBe(1);
    expect(state.behind).toBe(0);
  });
});

describe("gitPush", () => {
  let dir: string;
  beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "antgrid-git-push-")); });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it("pushes local commits and clears the ahead count", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await commit(work, "two");

    const res = await gitPush(work);
    expect(res.success).toBe(true);
    expect(res.branch).toBe("main");
    expect(await readSyncState(work)).toMatchObject({ ahead: 0, behind: 0 });
  });

  it("sets an upstream on a branch that has none", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await run(work, ["checkout", "-b", "feature"]);
    await commit(work, "feature-one");

    const res = await gitPush(work);
    expect(res.success).toBe(true);
    expect(await capture(work, ["config", "--get", "branch.feature.remote"])).toBe("origin");
    expect(await readSyncState(work)).toMatchObject({ hasUpstream: true, ahead: 0 });
  });

  it("refuses a first push when several remotes and no origin make the target a guess", async () => {
    const { bare, work } = await makeRepoWithRemote(dir);
    const second = join(dir, "second.git");
    await run(dir, ["init", "--bare", "-b", "main", second]);
    await run(work, ["remote", "rename", "origin", "alpha"]);
    await run(work, ["remote", "add", "beta", second]);
    await run(work, ["checkout", "-b", "feature"]);
    await commit(work, "feature-one");

    const res = await gitPush(work);
    expect(res.success).toBe(false);
    expect(res.failureKind).toBe("ambiguous-remote");
    // Nothing was published to either remote.
    expect(await capture(bare, ["for-each-ref", "--format=%(refname:short)", "refs/heads"]))
      .not.toContain("feature");
  });

  it("reports no-remote in a repository with none", async () => {
    const solo = join(dir, "solo");
    await run(dir, ["init", "-b", "main", solo]);
    await run(solo, ["config", "user.email", "test@antgrid.local"]);
    await run(solo, ["config", "user.name", "Test"]);
    await commit(solo, "one");

    const res = await gitPush(solo);
    expect(res.success).toBe(false);
    expect(res.failureKind).toBe("no-remote");
  });

  it("reports a detached HEAD rather than pushing from one", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await commit(work, "two");
    await run(work, ["checkout", "--detach", await capture(work, ["rev-parse", "HEAD"])]);

    const res = await gitPush(work);
    expect(res.success).toBe(false);
    expect(res.failureKind).toBe("detached");
    expect(res.branch).toBeNull();
  });

  it("returns the rejection intact when the remote has moved on, and force-pushes nothing", async () => {
    const { bare, work } = await makeRepoWithRemote(dir);
    const other = await makeSecondClone(dir, bare);
    await commit(other, "remote-two");
    await run(other, ["push"]);
    const remoteHead = await capture(other, ["rev-parse", "HEAD"]);

    await commit(work, "local-two");
    const localHead = await capture(work, ["rev-parse", "HEAD"]);

    const res = await gitPush(work);
    expect(res.success).toBe(false);
    expect(res.failureKind).toBe("not-fast-forward");
    // The two halves the agent handoff forwards.
    expect(res.command).toContain("git push");
    expect(res.stderr && res.stderr.length).toBeGreaterThan(0);
    // The remote still holds the OTHER clone's commit — nothing was forced over
    // it — and the local branch is untouched.
    expect(await capture(bare, ["rev-parse", "refs/heads/main"])).toBe(remoteHead);
    expect(await capture(work, ["rev-parse", "HEAD"])).toBe(localHead);
  });
});

describe("gitPull", () => {
  let dir: string;
  beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "antgrid-git-pull-")); });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it("fast-forwards onto the remote's new commits", async () => {
    const { bare, work } = await makeRepoWithRemote(dir);
    const other = await makeSecondClone(dir, bare);
    await commit(other, "remote-two");
    await run(other, ["push"]);
    const remoteHead = await capture(other, ["rev-parse", "HEAD"]);

    const res = await gitPull(work);
    expect(res.success).toBe(true);
    expect(await capture(work, ["rev-parse", "HEAD"])).toBe(remoteHead);
    expect(await readSyncState(work)).toMatchObject({ ahead: 0, behind: 0 });
  });

  it("reports already-up-to-date without moving HEAD", async () => {
    const { work } = await makeRepoWithRemote(dir);
    const before = await capture(work, ["rev-parse", "HEAD"]);

    const res = await gitPull(work);
    expect(res.success).toBe(true);
    expect(res.summary).toBe("Already up to date");
    expect(await capture(work, ["rev-parse", "HEAD"])).toBe(before);
  });

  it("leaves HEAD and the worktree byte-identical on a diverged branch", async () => {
    const { bare, work } = await makeRepoWithRemote(dir);
    const other = await makeSecondClone(dir, bare);
    await commit(other, "remote-two");
    await run(other, ["push"]);

    await commit(work, "local-two");
    const before = await capture(work, ["rev-parse", "HEAD"]);
    const beforeFile = readFileSync(join(work, "f.txt"), "utf8");

    const res = await gitPull(work);
    expect(res.success).toBe(false);
    expect(res.failureKind).toBe("diverged");
    // The whole safety property of --ff-only: no merge commit, no rebase in
    // progress, no conflict markers written into the tree.
    expect(await capture(work, ["rev-parse", "HEAD"])).toBe(before);
    expect(readFileSync(join(work, "f.txt"), "utf8")).toBe(beforeFile);
    expect(await capture(work, ["status", "--porcelain"])).toBe("");
  });

  it("refuses while the checkout holds unresolved merge conflicts", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await run(work, ["checkout", "-b", "side"]);
    await commit(work, "side-change");
    await run(work, ["checkout", "main"]);
    await commit(work, "main-change");
    await run(work, ["merge", "side"]);

    const res = await gitPull(work);
    expect(res.success).toBe(false);
    expect(res.failureKind).toBe("conflict");
  });

  it("reports a detached HEAD rather than pulling onto one", async () => {
    const { work } = await makeRepoWithRemote(dir);
    await run(work, ["checkout", "--detach", await capture(work, ["rev-parse", "HEAD"])]);

    const res = await gitPull(work);
    expect(res.success).toBe(false);
    expect(res.failureKind).toBe("detached");
  });
});

describe("classifySyncFailure", () => {
  // Every string here is real git output. The point of the table is that these
  // keep classifying correctly as git rewords itself between versions — which
  // is also why the app is never allowed to parse them itself.
  const cases: Array<[string, GitSyncFailureKind]> = [
    [
      "! [rejected]        main -> main (non-fast-forward)\nerror: failed to push some refs to '/tmp/origin.git'",
      "not-fast-forward",
    ],
    [
      "! [rejected]        main -> main (fetch first)\nerror: failed to push some refs",
      "not-fast-forward",
    ],
    ["fatal: Not possible to fast-forward, aborting.", "diverged"],
    [
      "fatal: Need to specify how to reconcile divergent branches.",
      "diverged",
    ],
    [
      "fatal: could not read Username for 'https://github.com': terminal prompts disabled",
      "auth",
    ],
    ["git@github.com: Permission denied (publickey).", "auth"],
    ["remote: Invalid username or token. Password authentication is not supported.", "auth"],
    [
      "error: Your local changes to the following files would be overwritten by merge:\n\tf.txt",
      "dirty-tree",
    ],
    ["fatal: repository 'https://example.invalid/x.git' not found", "no-remote"],
    ["fatal: The current branch feature has no upstream branch.", "no-upstream"],
    ["", "unknown"],
  ];

  for (const [stderr, expected] of cases) {
    it(`classifies ${JSON.stringify(stderr.slice(0, 44))} as ${expected}`, () => {
      expect(classifySyncFailure(stderr, 1)).toBe(expected);
    });
  }

  it("classifies the timeout sentinel as unknown", () => {
    // A hung credential prompt and a black-holed host are indistinguishable
    // from here, so `unknown` is the honest answer rather than a guess.
    expect(classifySyncFailure("git push exceeded 120000ms", 124)).toBe("unknown");
  });

  it("prefers the non-fast-forward reading over the bare rejection", () => {
    // Both words appear in the same stderr; the more specific one is what the
    // app branches its copy on.
    expect(
      classifySyncFailure("! [rejected] main -> main (non-fast-forward)", 1),
    ).toBe("not-fast-forward");
  });
});
