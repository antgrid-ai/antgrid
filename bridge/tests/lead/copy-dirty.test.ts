import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { copyDirty } from "../../src/lead/cleanup-rules";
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
