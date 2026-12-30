import { afterAll, afterEach, beforeAll, describe, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  CHANGE_DIFF_MAX_BYTES,
  CHANGES_LIST_MAX,
  changesPath,
  changesView,
  copyChanges,
  fileDiff,
  readChanges,
  saveCopyChanges,
  type LeadChanges,
  type LeadCopyChanges,
} from "../../src/lead/changes";
import { defaultLeadGit as run } from "../../src/lead/contracts";
import { addWorkerCopy, commitFile, git, makeRepo } from "./support/git-repo";

// The user's own settings (signing, hooks, pull and diff options) would change what git does here.
const configKeys = ["GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM", "GIT_EDITOR", "GIT_SEQUENCE_EDITOR"] as const;
const configBefore = configKeys.map((k) => process.env[k]);
beforeAll(() => {
  process.env.GIT_CONFIG_GLOBAL = join(tmpdir(), "antgrid-no-such-gitconfig");
  process.env.GIT_CONFIG_NOSYSTEM = "1";
  process.env.GIT_EDITOR = "true";
  process.env.GIT_SEQUENCE_EDITOR = "true";
});
afterAll(() => {
  configKeys.forEach((k, i) => {
    if (configBefore[i] === undefined) delete process.env[k];
    else process.env[k] = configBefore[i];
  });
});

const cleanups: (() => void)[] = [];
afterEach(() => {
  for (const c of cleanups.splice(0)) c();
});

/** A main folder on `development` and one agent's copy of it on `work`. */
async function rig() {
  const r = await makeRepo();
  cleanups.push(r.cleanup);
  const copy = await addWorkerCopy(r.repo, r.abDir, "work");
  return { repo: r.repo, abDir: r.abDir, copy };
}

async function changes(copy: string): Promise<LeadCopyChanges> {
  const found = await copyChanges(run, copy);
  if (!found) throw new Error("unknown changes");
  return found;
}

const one = (c: LeadCopyChanges): LeadChanges => ({ copies: { c } });
const view = async (copy: string) => changesView(one(await changes(copy)));
const listed = async (copy: string) => (await view(copy)).files.map((f) => `${f.status} ${f.path} +${f.additions} -${f.deletions}`);
const paths = async (copy: string) => (await view(copy)).files.map((f) => f.path);

async function diffOf(dir: string, saved: LeadChanges, path: string) {
  const id = changesView(saved).files.find((f) => f.path === path)!.id;
  return fileDiff(run, dir, saved, id);
}

/** A branch other tasks commit to, made in the main folder. Dated apart, as only the time tells one agent's commits from another's. */
async function sharedBranch(repo: string): Promise<void> {
  await git(repo, ["checkout", "-q", "-b", "shared"]);
  await commitFile(repo, "theirs.txt", "theirs\n", "theirs");
  await git(repo, ["commit", "-q", "--amend", "--no-edit", "--date=2020-01-01T00:00:00Z"]);
  await git(repo, ["checkout", "-q", "development"]);
}

describe("own commits", () => {
  test("lists only what the copy committed", async () => {
    const { copy } = await rig();
    await commitFile(copy, "mine.txt", "a\nb\n", "mine");
    expect(await listed(copy)).toEqual(["A mine.txt +2 -0"]);
  });

  test("neighbouring commits are one range", async () => {
    const { copy } = await rig();
    await commitFile(copy, "a.txt", "a\n", "a");
    await commitFile(copy, "b.txt", "b\n", "b");
    expect((await changes(copy)).ranges).toHaveLength(1);
  });

  test("leaves out a base that was merged in", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    await commitFile(repo, "base.txt", "b\n", "base moved");
    await git(copy, ["merge", "-q", "--no-edit", "development"]);
    await commitFile(copy, "after.txt", "c\n", "after");
    expect(await paths(copy)).toEqual(["after.txt", "mine.txt"]);
  });

  test("leaves out a shared branch merged with --no-ff", async () => {
    const { repo, copy } = await rig();
    await sharedBranch(repo);
    await git(copy, ["merge", "-q", "--no-ff", "--no-edit", "shared"]);
    expect((await changes(copy)).ranges).toEqual([]);
    await commitFile(copy, "mine.txt", "a\n", "mine");
    expect(await paths(copy)).toEqual(["mine.txt"]);
  });

  test("keeps only its own commit after fast-forwarding onto the branch it was merged into", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    await sharedBranch(repo);
    await git(repo, ["checkout", "-q", "shared"]);
    await git(repo, ["merge", "-q", "--no-ff", "--no-edit", "work"]);
    await git(copy, ["merge", "-q", "--ff-only", "shared"]);
    expect(await paths(copy)).toEqual(["mine.txt"]);
  });

  test("an amended commit counts once, as amended", async () => {
    const { copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    writeFileSync(join(copy, "mine.txt"), "a\nb\n");
    await git(copy, ["commit", "-q", "--amend", "-am", "mine"]);
    expect(await listed(copy)).toEqual(["A mine.txt +2 -0"]);
    expect((await changes(copy)).ranges).toHaveLength(1);
  });

  test.each([["plain", []], ["interactive", ["-i"]]])("a %s rebase onto a moved base", async (_, flags) => {
    const { repo, copy } = await rig();
    await commitFile(copy, "a.txt", "a\n", "a");
    await commitFile(copy, "b.txt", "b\n", "b");
    await commitFile(repo, "base.txt", "b\n", "base moved");
    await git(copy, ["rebase", "-q", ...flags, "development"]);
    expect(await paths(copy)).toEqual(["a.txt", "b.txt"]);
  });

  test("a rebase stopped by a conflict and continued", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "readme.txt", "mine\n", "mine");
    await commitFile(repo, "readme.txt", "base\n", "base moved");
    expect((await run(copy, ["rebase", "-q", "development"])).exitCode).not.toBe(0);
    writeFileSync(join(copy, "readme.txt"), "both\n");
    await git(copy, ["add", "readme.txt"]);
    await git(copy, ["rebase", "--continue"]);
    expect(await listed(copy)).toEqual(["M readme.txt +1 -1"]);
  });

  test("a pull --rebase", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    await commitFile(repo, "base.txt", "b\n", "base moved");
    await git(copy, ["pull", "-q", "--rebase", repo, "development"]);
    expect(await paths(copy)).toEqual(["mine.txt"]);
  });

  test("a rebase leaves out the commits of others that it replays", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    await sharedBranch(repo);
    await git(copy, ["merge", "-q", "--no-edit", "shared"]);
    await commitFile(repo, "base.txt", "b\n", "base moved");
    await git(copy, ["rebase", "-q", "development"]);
    expect(await git(copy, ["ls-files"])).toContain("theirs.txt");
    expect(await paths(copy)).toEqual(["mine.txt"]);
  });

  test("a pull --rebase after fast-forwarding onto a shared branch", async () => {
    const { repo, copy } = await rig();
    await sharedBranch(repo);
    await git(copy, ["merge", "-q", "--ff-only", "shared"]);
    await commitFile(repo, "base.txt", "b\n", "base moved");
    await git(copy, ["pull", "-q", "--rebase", repo, "development"]);
    expect(await git(copy, ["ls-files"])).toContain("theirs.txt");
    expect((await changes(copy)).ranges).toEqual([]);
  });

  test("a rebase that left the old commits on a backup branch counts them once", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    await git(copy, ["branch", "backup"]);
    await commitFile(repo, "base.txt", "b\n", "base moved");
    await git(copy, ["rebase", "-q", "development"]);
    expect(await listed(copy)).toEqual(["A mine.txt +1 -0"]);
  });

  test("work left on another branch still counts", async () => {
    const { copy } = await rig();
    await git(copy, ["checkout", "-q", "-b", "pr"]);
    await commitFile(copy, "mine.txt", "a\n", "mine");
    await git(copy, ["checkout", "-q", "work"]);
    expect(await paths(copy)).toEqual(["mine.txt"]);
  });

  test("work squash-merged elsewhere counts while its branch exists, and is unknown after that", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    await git(repo, ["merge", "-q", "--squash", "work"]);
    await git(repo, ["commit", "-q", "-m", "squashed"]);
    await git(copy, ["checkout", "-q", "--detach", "development"]);
    expect(await paths(copy)).toEqual(["mine.txt"]);
    await git(copy, ["branch", "-q", "-D", "work"]);
    expect(await copyChanges(run, copy)).toBeUndefined();
  });

  test("a cherry-pick and a revert", async () => {
    const { repo, copy } = await rig();
    await sharedBranch(repo);
    await git(copy, ["cherry-pick", "shared"]);
    expect(await paths(copy)).toEqual(["theirs.txt"]);
    await commitFile(repo, "base.txt", "b\n", "base moved");
    await git(copy, ["merge", "-q", "--no-edit", "development"]);
    await git(copy, ["revert", "--no-edit", await git(repo, ["rev-parse", "development"])]);
    expect(await listed(copy)).toEqual(["D base.txt +0 -1", "A theirs.txt +1 -0"]);
  });

  test("a commit dropped by reset --hard is gone", async () => {
    const { copy } = await rig();
    await commitFile(copy, "kept.txt", "a\n", "kept");
    await commitFile(copy, "dropped.txt", "a\n", "dropped");
    await git(copy, ["reset", "-q", "--hard", "HEAD~1"]);
    expect(await paths(copy)).toEqual(["kept.txt"]);
  });

  test("the first commit of a repository", async () => {
    const dir = mkdtempSync(join(tmpdir(), "antgrid-changes-root-"));
    cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
    await git(dir, ["init", "-q", "--template="]);
    await git(dir, ["config", "user.email", "test@antgrid.local"]);
    await git(dir, ["config", "user.name", "Test"]);
    expect(await copyChanges(run, dir)).toBeUndefined();
    await commitFile(dir, "first.txt", "a\n", "first");
    await commitFile(dir, "second.txt", "b\n", "second");
    expect((await changes(dir)).ranges.map((r) => r.from === null)).toEqual([true, false]);
    expect(await listed(dir)).toEqual(["A first.txt +1 -0", "A second.txt +1 -0"]);
    expect(await diffOf(dir, one(await changes(dir)), "first.txt")).toMatchObject({ kind: "ok", diff: expect.stringContaining("+a") });
  });

  test("a copy that committed nothing has no changes", async () => {
    const { copy } = await rig();
    expect(await changes(copy)).toEqual({ ranges: [] });
    expect((await view(copy)).totals).toEqual({ files: 0, additions: 0, deletions: 0 });
  });

  test("without a reflog the changes are unknown", async () => {
    const r = await makeRepo();
    cleanups.push(r.cleanup);
    await git(r.repo, ["config", "core.logAllRefUpdates", "false"]);
    const copy = await addWorkerCopy(r.repo, r.abDir, "work");
    await commitFile(copy, "mine.txt", "a\n", "mine");
    expect(await copyChanges(run, copy)).toBeUndefined();
  });

  test("with only the newer part of its reflog left the changes are unknown", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    await git(copy, ["reflog", "expire", "--expire=now", "--all"]);
    await commitFile(repo, "base.txt", "b\n", "base moved");
    await git(copy, ["merge", "-q", "--no-edit", "development"]);
    expect(await copyChanges(run, copy)).toBeUndefined();
  });
});

describe("files", () => {
  test("a rename, followed across ranges", async () => {
    const { repo, copy } = await rig();
    await commitFile(repo, "old.txt", "one\ntwo\nthree\nfour\n", "seed");
    await git(copy, ["merge", "-q", "--ff-only", "development"]);
    await commitFile(copy, "old.txt", "one\ntwo\nthree\nFOUR\n", "edit");
    await commitFile(repo, "base.txt", "b\n", "base moved");
    await git(copy, ["merge", "-q", "--no-edit", "development"]);
    await git(copy, ["mv", "old.txt", "new.txt"]);
    await git(copy, ["commit", "-q", "-m", "rename"]);
    expect((await view(copy)).files).toEqual([
      { id: expect.any(String), path: "new.txt", oldPath: "old.txt", status: "R", additions: 1, deletions: 1 },
    ]);
    const diff = await diffOf(repo, one(await changes(copy)), "new.txt");
    expect(diff).toMatchObject({ kind: "ok", oldPath: "old.txt" });
    const text = (diff as { diff: string }).diff;
    expect(text).toContain("+FOUR");
    expect(text).toContain("rename from old.txt");
    expect(text).toContain("rename to new.txt");
  });

  test("added then changed is added; added then removed is left out", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "kept.txt", "a\n", "add");
    await commitFile(copy, "brief.txt", "a\n", "add brief");
    await commitFile(repo, "base.txt", "b\n", "base moved");
    await git(copy, ["merge", "-q", "--no-edit", "development"]);
    await commitFile(copy, "kept.txt", "a\nb\n", "more");
    await git(copy, ["rm", "-q", "brief.txt"]);
    await git(copy, ["commit", "-q", "-m", "drop"]);
    expect(await listed(copy)).toEqual(["A kept.txt +2 -0"]);
  });

  describe("two changes that end on one path", () => {
    const lines = (word: string) => `${word}\n`.repeat(20);

    /** `a.txt` and `n.txt` are the base's; `first` and `second` are commits with a merge of the base between them. */
    async function twice(first: (copy: string) => Promise<void>, second: (copy: string) => Promise<void>) {
      const { repo, copy } = await rig();
      await commitFile(repo, "a.txt", lines("alpha"), "a");
      await commitFile(repo, "n.txt", lines("nu"), "n");
      await git(copy, ["merge", "-q", "--ff-only", "development"]);
      await first(copy);
      await git(copy, ["commit", "-q", "-m", "first"]);
      await commitFile(repo, "base.txt", "b\n", "base moved");
      await git(copy, ["merge", "-q", "--no-edit", "development"]);
      await second(copy);
      await git(copy, ["commit", "-q", "-m", "second"]);
      return { repo, copy };
    }

    test("a renamed file is removed and its old name used again", async () => {
      const { repo, copy } = await twice(
        async (c) => void (await git(c, ["mv", "a.txt", "b.txt"])),
        async (c) => {
          await git(c, ["rm", "-q", "b.txt"]);
          writeFileSync(join(c, "a.txt"), "fresh\n");
          await git(c, ["add", "a.txt"]);
        },
      );
      expect(await listed(copy)).toEqual(["M a.txt +1 -20"]);
      expect(await diffOf(repo, one(await changes(copy)), "a.txt")).toMatchObject({ diff: expect.stringContaining("+fresh") });
    });

    test("a renamed file's old name is used again before it is removed", async () => {
      const { copy } = await twice(
        async (c) => void (await git(c, ["mv", "a.txt", "b.txt"])),
        async (c) => {
          writeFileSync(join(c, "a.txt"), "fresh\n");
          await git(c, ["add", "a.txt"]);
          await git(c, ["commit", "-q", "-m", "again"]);
          await git(c, ["merge", "-q", "--no-ff", "--no-edit", "development"]);
          await git(c, ["rm", "-q", "b.txt"]);
        },
      );
      expect(await listed(copy)).toEqual(["M a.txt +1 -20"]);
    });

    test("another file takes a removed one's name", async () => {
      const { copy } = await twice(
        async (c) => void (await git(c, ["rm", "-q", "a.txt"])),
        async (c) => void (await git(c, ["mv", "n.txt", "a.txt"])),
      );
      expect((await view(copy)).files).toEqual([{ id: expect.any(String), path: "a.txt", oldPath: "n.txt", status: "R", additions: 0, deletions: 20 }]);
    });

    test("one copy adds the name another copy renames to", async () => {
      const { repo, abDir, copy } = await rig();
      const other = await addWorkerCopy(repo, abDir, "other");
      await commitFile(copy, "new.txt", "one\ntwo\nthree\n", "add");
      await git(other, ["mv", "readme.txt", "new.txt"]);
      await git(other, ["commit", "-q", "-m", "rename"]);
      const saved = { copies: { a: await changes(copy), b: await changes(other) } };
      expect(changesView(saved).files).toEqual([{ id: expect.any(String), path: "new.txt", status: "A", additions: 3, deletions: 0 }]);
      expect(await diffOf(repo, saved, "new.txt")).toMatchObject({ diff: expect.stringContaining("+two") });
    });
  });

  test("a binary file", async () => {
    const { copy } = await rig();
    await commitFile(copy, "icon.bin", "a\0b", "binary");
    expect((await view(copy)).files).toEqual([{ id: expect.any(String), path: "icon.bin", status: "A", additions: 0, deletions: 0, binary: true }]);
    await git(copy, ["mv", "icon.bin", "logo.bin"]);
    await git(copy, ["commit", "-q", "-m", "rename"]);
    expect((await view(copy)).files).toEqual([{ id: expect.any(String), path: "logo.bin", status: "A", additions: 0, deletions: 0, binary: true }]);
  });

  test("paths are the project folder's when that is below the repository root", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "app/inside.txt", "a\n", "inside");
    await commitFile(copy, "outside.txt", "a\n", "outside");
    const project = join(copy, "app");
    expect(await paths(project)).toEqual(["inside.txt"]);
    mkdirSync(join(repo, "app"));
    const diff = await diffOf(join(repo, "app"), one(await changes(project)), "inside.txt");
    expect(diff).toMatchObject({ kind: "ok", diff: expect.stringContaining("+++ b/inside.txt") });
  });

  test("commits that are all outside the project folder are told apart from none", async () => {
    const { copy } = await rig();
    await commitFile(copy, "app/inside.txt", "a\n", "inside");
    await git(copy, ["revert", "--no-edit", "HEAD"]);
    mkdirSync(join(copy, "app"), { recursive: true });
    expect((await changes(copy)).outside).toBeUndefined();
    expect((await changes(join(copy, "app"))).outside).toBeUndefined();
    await commitFile(copy, "outside.txt", "a\n", "outside");
    expect(await changes(join(copy, "app"))).toMatchObject({ ranges: [{ files: [] }], outside: true });
  });

  test("names with spaces, quotes, non-ASCII and glob characters are taken literally", async () => {
    const { repo, copy } = await rig();
    const odd = ["[ab].txt", "sp ace/it's {1} é 名.txt", ...(process.platform === "win32" ? [] : ['q"uo*te?.txt'])];
    for (const name of ["a.txt", ...odd]) await commitFile(copy, name, `body of ${name}\n`, "add");
    const saved = one(await changes(copy));
    expect(changesView(saved).files.map((f) => f.path).sort()).toEqual(["a.txt", ...odd].sort());
    for (const name of odd) {
      const diff = (await diffOf(repo, saved, name)) as { diff: string };
      expect(diff.diff).toContain(`+body of ${name}`);
      expect(diff.diff.match(/^diff --git /gm)).toHaveLength(1);
    }
  });

  test("a file replaced by a folder of its name opens alone", async () => {
    const { repo, copy } = await rig();
    await git(copy, ["rm", "-q", "readme.txt"]);
    await commitFile(copy, "readme.txt/x", "x\n", "folder");
    const saved = one(await changes(copy));
    expect(changesView(saved).files.map((f) => `${f.status} ${f.path}`)).toEqual(["D readme.txt", "A readme.txt/x"]);
    for (const [path, line] of [["readme.txt", "-readme"], ["readme.txt/x", "+x"]] as const) {
      const { diff } = (await diffOf(repo, saved, path)) as { diff: string };
      expect(diff).toContain(line);
      expect(diff.match(/^diff --git /gm)).toHaveLength(1);
    }
  });

  test("a submodule opens with its own change", async () => {
    const { repo, copy } = await rig();
    await git(copy, ["update-index", "--add", "--cacheinfo", `160000,${await git(repo, ["rev-parse", "HEAD"])},sub`]);
    await git(copy, ["commit", "-q", "-m", "submodule"]);
    const saved = one(await changes(copy));
    expect(changesView(saved).files).toMatchObject([{ path: "sub", status: "A", additions: 1 }]);
    expect(await diffOf(repo, saved, "sub")).toMatchObject({ diff: expect.stringContaining("+Subproject commit") });
  });

  test("copies of one task are merged", async () => {
    const { repo, abDir, copy } = await rig();
    const other = await addWorkerCopy(repo, abDir, "other");
    await commitFile(copy, "readme.txt", "readme\nfirst\n", "first");
    await commitFile(other, "readme.txt", "readme\nsecond\n", "second");
    await commitFile(other, "new.txt", "n\n", "new");
    const saved = { copies: { a: await changes(copy), b: await changes(other) } };
    expect(changesView(saved).totals).toEqual({ files: 2, additions: 3, deletions: 0 });
    const diff = (await diffOf(repo, saved, "readme.txt")) as { diff: string };
    expect(diff.diff).toContain("+first");
    expect(diff.diff).toContain("+second");
  });

  test("totals count the files past the list's limit", async () => {
    const { repo, copy } = await rig();
    const count = CHANGES_LIST_MAX + 3;
    for (let i = 0; i < count; i++) writeFileSync(join(copy, `f${String(i).padStart(4, "0")}.txt`), "a\n");
    await git(copy, ["add", "."]);
    await git(copy, ["commit", "-q", "-m", "many"]);
    const saved = one(await changes(copy));
    const got = changesView(saved);
    expect(got.files).toHaveLength(CHANGES_LIST_MAX);
    expect(got.totals).toEqual({ files: count, additions: count, deletions: 0 });
    expect(got.notListed).toBe(3);
    const past = `f${String(CHANGES_LIST_MAX).padStart(4, "0")}.txt`;
    expect(await fileDiff(run, repo, saved, createHash("sha1").update(past).digest("hex").slice(0, 16))).toBeUndefined();
  });
});

describe("ids", () => {
  test("name the same file after more commits, and each file its own", async () => {
    const { copy } = await rig();
    await commitFile(copy, "m.txt", "a\n", "m");
    const before = (await view(copy)).files[0]!.id;
    await commitFile(copy, "a.txt", "a\n", "a");
    const after = (await view(copy)).files;
    expect(after.find((f) => f.path === "m.txt")!.id).toBe(before);
    expect(new Set(after.map((f) => f.id)).size).toBe(2);
  });
});

describe("diffs", () => {
  test("still open from the main folder once the copy is removed", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    const saved = one(await changes(copy));
    await git(repo, ["worktree", "remove", "--force", copy]);
    expect(await diffOf(repo, saved, "mine.txt")).toMatchObject({ kind: "ok", truncated: false, diff: expect.stringContaining("+a") });
  });

  test("a commit git no longer has is gone, which is not the same as a failure", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    const saved = one(await changes(copy));
    saved.copies.c!.ranges[0]!.to = "1".repeat(40);
    expect(await diffOf(repo, saved, "mine.txt")).toEqual({ kind: "gone" });
    const bare = mkdtempSync(join(tmpdir(), "antgrid-changes-none-"));
    cleanups.push(() => rmSync(bare, { recursive: true, force: true }));
    expect(await diffOf(bare, saved, "mine.txt")).toEqual({ kind: "failed" });
  });

  test("an id the list does not hold", async () => {
    const { repo, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    const saved = one(await changes(copy));
    for (const id of ["", "0", "mine.txt", "f".repeat(16)]) expect(await fileDiff(run, repo, saved, id)).toBeUndefined();
  });

  test("a long diff is cut after a whole line", async () => {
    const { repo, copy } = await rig();
    const line = `${"é名".repeat(40)}\n`;
    await commitFile(copy, "big.txt", line.repeat(Math.ceil((CHANGE_DIFF_MAX_BYTES * 2) / Buffer.byteLength(line))), "big");
    const diff = (await diffOf(repo, one(await changes(copy)), "big.txt")) as { diff: string; truncated: boolean };
    expect(diff.truncated).toBe(true);
    expect(Buffer.byteLength(diff.diff)).toBeLessThanOrEqual(CHANGE_DIFF_MAX_BYTES);
    expect(Buffer.byteLength(diff.diff)).toBeGreaterThan(CHANGE_DIFF_MAX_BYTES - 1024);
    expect(diff.diff.endsWith("名\n")).toBe(true);
    expect(diff.diff).not.toContain("�");
  });
});

describe("the kept file", () => {
  test("keeps each copy, replacing one that is saved again", async () => {
    const { abDir, copy } = await rig();
    await commitFile(copy, "mine.txt", "a\n", "mine");
    const first = await changes(copy);
    saveCopyChanges(abDir, "p", "t1", "one", first);
    saveCopyChanges(abDir, "p", "t1", "two", { ranges: [] });
    await commitFile(copy, "next.txt", "b\n", "next");
    const second = await changes(copy);
    saveCopyChanges(abDir, "p", "t1", "one", second);
    expect(readChanges(abDir, "p", "t1")).toEqual({ copies: { one: second, two: { ranges: [] } } });
  });

  test("nothing kept, a damaged file and an id that would name a path", async () => {
    const { abDir } = await rig();
    expect(readChanges(abDir, "p", "t1")).toBeUndefined();
    saveCopyChanges(abDir, "p", "t1", "one", { ranges: [] });
    writeFileSync(changesPath(abDir, "p", "t1")!, '{"copies":{"one":{"ranges":[{"from":null,"to":"--output=x","files":[]}]}}}');
    expect(readChanges(abDir, "p", "t1")).toBeUndefined();
    expect(changesPath(abDir, "p", "../t1")).toBeUndefined();
    saveCopyChanges(abDir, "p", "../t1", "one", { ranges: [] });
    expect(readChanges(abDir, "p", "../t1")).toBeUndefined();
  });
});
