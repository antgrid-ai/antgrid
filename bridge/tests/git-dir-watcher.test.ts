import { describe, it, expect, beforeEach, afterEach } from "bun:test";
import { existsSync, mkdtempSync, rmSync, writeFileSync, realpathSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { GitDirWatcher, resolveGitDirs } from "../src/git-dir-watcher";

async function git(cwd: string, args: string[]): Promise<string> {
  const p = Bun.spawn(["git", ...args], {
    cwd,
    env: { ...process.env, GIT_OPTIONAL_LOCKS: "0" },
    stdout: "pipe",
    stderr: "pipe",
  });
  const out = await new Response(p.stdout).text();
  await p.exited;
  return out.trim();
}

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

// Each test measures what happens after its watcher is up, so whatever its own
// start stirred up (see "start alone does not fire") is not counted.
async function settle(reset: () => void): Promise<void> {
  await sleep(500);
  reset();
}

async function waitFor(cond: () => boolean, ms = 3000): Promise<boolean> {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (cond()) return true;
    await sleep(25);
  }
  return cond();
}

describe("GitDirWatcher", () => {
  let root: string;
  let repo: string;
  let watcher: GitDirWatcher | null = null;
  let extra: GitDirWatcher[] = [];

  beforeEach(async () => {
    root = realpathSync(mkdtempSync(join(tmpdir(), "antgrid-git-dirwatch-")));
    repo = join(root, "repo");
    await git(root, ["init", "-b", "main", repo]);
    await git(repo, ["config", "user.email", "t@antgrid.local"]);
    await git(repo, ["config", "user.name", "T"]);
    await git(repo, ["commit", "--allow-empty", "-m", "init"]);
    writeFileSync(join(repo, "f.txt"), "1");
  });
  afterEach(async () => {
    watcher?.stop();
    watcher = null;
    for (const w of extra) w.stop();
    extra = [];
    // A just-exited git child can still hold a handle on Windows.
    for (let i = 0; i < 20; i++) {
      try {
        rmSync(root, { recursive: true, force: true });
        break;
      } catch {
        await sleep(50);
      }
    }
  });

  async function watch(cwd: string) {
    const dirs = await resolveGitDirs(cwd);
    expect(dirs).not.toBeNull();
    let n = 0;
    watcher = new GitDirWatcher(dirs!, () => { n++; });
    watcher.start();
    await settle(() => { n = 0; });
    return { count: () => n, reset: () => { n = 0; } };
  }

  it("fires on commit and on stage", async () => {
    const w = await watch(repo);
    await git(repo, ["add", "f.txt"]);
    expect(await waitFor(() => w.count() > 0)).toBe(true);
    w.reset();
    await git(repo, ["commit", "--allow-empty", "-m", "x"]);
    expect(await waitFor(() => w.count() > 0)).toBe(true);
  });

  it("stays quiet for read-only status and diff", async () => {
    await git(repo, ["add", "f.txt"]);
    await sleep(300);
    const w = await watch(repo);
    await git(repo, ["status"]);
    await git(repo, ["diff", "HEAD", "--numstat"]);
    await git(repo, ["status", "--porcelain=v2", "--branch"]);
    await sleep(1000);
    expect(w.count()).toBe(0);
  });

  it("ignores lock files", async () => {
    const w = await watch(repo);
    writeFileSync(join(repo, ".git", "index.lock"), "");
    writeFileSync(join(repo, ".git", "tmp_obj_x"), "");
    writeFileSync(join(repo, ".git", "gc.pid"), "");
    await sleep(800);
    expect(w.count()).toBe(0);
  });

  it("stop is idempotent and silences the watcher", async () => {
    const w = await watch(repo);
    watcher!.stop();
    watcher!.stop();
    await git(repo, ["commit", "--allow-empty", "-m", "after"]);
    await sleep(500);
    expect(w.count()).toBe(0);
  });

  it("resolves a linked worktree's own git dir and notices its commits", async () => {
    const wt = join(root, "wt");
    await git(repo, ["worktree", "add", wt, "-b", "w"]);
    const dirs = await resolveGitDirs(wt);
    expect(dirs).not.toBeNull();
    expect(dirs!.gitDir.replace(/\\/g, "/")).toMatch(/worktrees\/wt$/);
    const main = await resolveGitDirs(repo);
    expect(dirs!.commonDir.toLowerCase()).toBe(main!.gitDir.toLowerCase());

    await git(wt, ["config", "user.email", "t@antgrid.local"]);
    const w = await watch(wt);
    await git(wt, ["commit", "--allow-empty", "-m", "in wt"]);
    expect(await waitFor(() => w.count() > 0)).toBe(true);
  });

  // Several watchers at once, one per checkout, as the host runs them.
  async function watchAlso(cwd: string) {
    const dirs = await resolveGitDirs(cwd);
    expect(dirs).not.toBeNull();
    let n = 0;
    const w = new GitDirWatcher(dirs!, () => { n++; });
    extra.push(w);
    w.start();
    await settle(() => { n = 0; });
    return { dirs: dirs!, count: () => n, reset: () => { n = 0; } };
  }

  async function linkedWorktree(): Promise<string> {
    const wt = join(root, "wt");
    // Before any watcher starts: a config write is one the linked watcher
    // is meant to hear, and a background gc would write the common dir.
    await git(repo, ["config", "gc.auto", "0"]);
    await git(repo, ["config", "maintenance.auto", "false"]);
    await git(repo, ["worktree", "add", wt, "-b", "w"]);
    return wt;
  }

  // Quiet windows are absence checks, so each one follows a positive control
  // that proves the same write reached a watcher on the same directory.
  const QUIET_MS = 1500;
  const ARRIVES_MS = 10_000;

  it("a linked worktree ignores main's own stage and commit in the shared common dir", async () => {
    const wt = await linkedWorktree();
    const main = await watchAlso(repo);
    const linked = await watchAlso(wt);
    expect(linked.dirs.commonDir.toLowerCase()).toBe(main.dirs.gitDir.toLowerCase());

    await git(repo, ["add", "f.txt"]);
    expect(await waitFor(() => main.count() > 0, ARRIVES_MS)).toBe(true);
    await sleep(QUIET_MS);
    expect(linked.count()).toBe(0);

    main.reset();
    await git(repo, ["commit", "-m", "main stage+commit"]);
    expect(await waitFor(() => main.count() > 0, ARRIVES_MS)).toBe(true);
    await sleep(QUIET_MS);
    expect(linked.count()).toBe(0);
  }, 30_000);

  it("a linked worktree still hears a common-dir fetch and its own stage and commit", async () => {
    const wt = await linkedWorktree();
    const linked = await watchAlso(wt);

    // The scheduler fetches with cwd at the common dir, so FETCH_HEAD lands
    // there rather than in the linked worktree's own git dir.
    await git(linked.dirs.commonDir, ["fetch", ".", "main"]);
    expect(existsSync(join(linked.dirs.commonDir, "FETCH_HEAD"))).toBe(true);
    expect(await waitFor(() => linked.count() > 0, ARRIVES_MS)).toBe(true);

    linked.reset();
    writeFileSync(join(wt, "g.txt"), "1");
    await git(wt, ["add", "g.txt"]);
    expect(await waitFor(() => linked.count() > 0, ARRIVES_MS)).toBe(true);

    linked.reset();
    await git(wt, ["-c", "user.email=t@antgrid.local", "-c", "user.name=T", "commit", "-m", "in wt"]);
    expect(await waitFor(() => linked.count() > 0, ARRIVES_MS)).toBe(true);
  }, 30_000);

  // On Windows volumes with last-access updates enabled (`fsutil behavior
  // query disablelastaccess`) opening the `logs/` watch stamps that directory,
  // and the gitDir watch reports its bare name. NTFS stamps at most hourly per
  // directory, which is why only a fresh repository reliably shows it.
  it("start alone does not fire", async () => {
    const dirs = await resolveGitDirs(repo);
    let n = 0;
    watcher = new GitDirWatcher(dirs!, () => { n++; });
    watcher.start();
    await sleep(1500);
    expect(n).toBe(0);
  });

  it("sees a push, which moves only a nested remote-tracking ref", async () => {
    const remote = join(root, "remote.git");
    await git(root, ["init", "--bare", "-b", "main", remote]);
    await git(repo, ["remote", "add", "origin", remote]);
    await git(repo, ["push", "-u", "origin", "main"]);
    await git(repo, ["commit", "--allow-empty", "-m", "second"]);
    const dirs = await resolveGitDirs(repo);
    let n = 0;
    watcher = new GitDirWatcher(dirs!, () => { n++; });
    watcher.start();
    await settle(() => { n = 0; });
    await git(repo, ["push", "origin", "main"]);
    expect(await waitFor(() => n > 0)).toBe(true);
  });

  it("sees a push of a branch whose name the git-dir filter would take for scratch", async () => {
    const remote = join(root, "remote.git");
    await git(root, ["init", "--bare", "-b", "main", remote]);
    await git(repo, ["remote", "add", "origin", remote]);
    await git(repo, ["push", "-u", "origin", "main"]);
    await git(repo, ["checkout", "-b", "tmp-wip"]);
    await git(repo, ["push", "-u", "origin", "tmp-wip"]);
    await git(repo, ["commit", "--allow-empty", "-m", "wip"]);
    const dirs = await resolveGitDirs(repo);
    let n = 0;
    watcher = new GitDirWatcher(dirs!, () => { n++; });
    watcher.start();
    await settle(() => { n = 0; });
    await git(repo, ["push", "origin", "tmp-wip"]);
    expect(await waitFor(() => n > 0)).toBe(true);
  });

  it("returns null outside a repository", async () => {
    expect(await resolveGitDirs(root)).toBeNull();
  });
});
