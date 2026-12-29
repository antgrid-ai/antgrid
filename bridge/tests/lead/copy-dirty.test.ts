import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { copyDirty, copyState } from "../../src/lead/cleanup-rules";
import { defaultLeadGit } from "../../src/lead/contracts";
import { commitFile, git, gitCode, makeRepo } from "./support/git-repo";

let rigs: { cleanup(): void }[] = [];
let extra: string[] = [];
afterEach(() => {
  for (const r of rigs) r.cleanup();
  for (const d of extra) rmSync(d, { recursive: true, force: true });
  rigs = [];
  extra = [];
});

async function repo() {
  const r = await makeRepo();
  rigs.push(r);
  return r.repo;
}

describe("copyDirty", () => {
  test("a clean copy is not dirty", async () => {
    expect(await copyDirty(defaultLeadGit, await repo())).toBe(false);
  });

  test("a change that is only line endings is not work, though status lists it", async () => {
    const r = await repo();
    writeFileSync(join(r, "readme.txt"), "readme\r\n");
    expect(await git(r, ["status", "--porcelain"])).not.toBe("");
    expect(await copyDirty(defaultLeadGit, r)).toBe(false);
  });

  test("the same line-ending change staged is not work either", async () => {
    const r = await repo();
    writeFileSync(join(r, "readme.txt"), "readme\r\n");
    await git(r, ["add", "readme.txt"]);
    expect(await copyDirty(defaultLeadGit, r)).toBe(false);
  });

  test("a binary rewritten with the same bytes is not work beside a line-ending change", async () => {
    const r = await repo();
    const bin = join(r, "icon.bin");
    await commitFile(r, "icon.bin", "a\0b", "binary");
    const later = new Date(Date.now() + 10_000);
    utimesSync(bin, later, later);
    writeFileSync(join(r, "readme.txt"), "readme\r\n");
    expect(await copyDirty(defaultLeadGit, r)).toBe(false);
    writeFileSync(bin, "a\0c");
    expect(await copyDirty(defaultLeadGit, r)).toBe(true);
  });

  test("a real edit is work, staged or not", async () => {
    const r = await repo();
    writeFileSync(join(r, "readme.txt"), "changed\n");
    expect(await copyDirty(defaultLeadGit, r)).toBe(true);
    await git(r, ["add", "readme.txt"]);
    expect(await copyDirty(defaultLeadGit, r)).toBe(true);
  });

  test("an untracked file is work", async () => {
    const r = await repo();
    writeFileSync(join(r, "new.txt"), "x\n");
    expect(await copyDirty(defaultLeadGit, r)).toBe(true);
  });

  test("an ignored file is not work", async () => {
    const r = await repo();
    await commitFile(r, ".gitignore", "*.log\n", "ignore logs");
    writeFileSync(join(r, "debug.log"), "noise\n");
    expect(await copyDirty(defaultLeadGit, r)).toBe(false);
  });

  test("a merge conflict is work", async () => {
    const r = await repo();
    await git(r, ["checkout", "-q", "-b", "side"]);
    await commitFile(r, "readme.txt", "side\n", "side change");
    await git(r, ["checkout", "-q", "-"]);
    await commitFile(r, "readme.txt", "main\n", "main change");
    expect(await gitCode(r, ["merge", "side"])).not.toBe(0);
    expect(await git(r, ["status", "--porcelain"])).toContain("UU");
    expect(await copyDirty(defaultLeadGit, r)).toBe(true);
  });

  test("a folder that is not a repository is treated as work", async () => {
    const dir = mkdtempSync(join(tmpdir(), "antgrid-not-a-repo-"));
    extra.push(dir);
    mkdirSync(join(dir, "sub"));
    expect(await copyDirty(defaultLeadGit, join(dir, "sub"))).toBe(true);
  });
});

describe("copyState of a copy whose removal already started", () => {
  test("a file that is only missing is not work", async () => {
    const r = await repo();
    rmSync(join(r, "readme.txt"));
    expect(await copyState(defaultLeadGit, r)).toBe("dirty");
    expect(await copyState(defaultLeadGit, r, true)).toBe("clean");
  });

  test("an edit or a new file beside the missing ones is still work", async () => {
    const r = await repo();
    await commitFile(r, "b.txt", "b\n", "second file");
    rmSync(join(r, "readme.txt"));
    writeFileSync(join(r, "b.txt"), "edited\n");
    expect(await copyState(defaultLeadGit, r, true)).toBe("dirty");
    writeFileSync(join(r, "b.txt"), "b\n");
    writeFileSync(join(r, "new.txt"), "x\n");
    expect(await copyState(defaultLeadGit, r, true)).toBe("dirty");
  });

  test("a folder Git cannot read is unreadable, not clean", async () => {
    const dir = mkdtempSync(join(tmpdir(), "antgrid-not-a-repo-"));
    extra.push(dir);
    mkdirSync(join(dir, "sub"));
    expect(await copyState(defaultLeadGit, join(dir, "sub"), true)).toBe("unreadable");
  });
});
