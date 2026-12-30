import { expect, test } from "bun:test";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { resolveAbDir } from "../src/antgrid-dir";

test("the suite never resolves a real Antgrid directory by default", () => {
  const dir = resolve(resolveAbDir());
  expect(dir).not.toBe(resolve(join(homedir(), ".antgrid")));
  expect(dir).not.toBe(resolve(join(homedir(), ".antgrid-dev")));
  expect(dir).toContain("antgrid-bridge-tests-");
});

test("temp folders land in the run's own folder, beside the state dir and not in it", () => {
  const runDir = dirname(resolve(tmpdir()));
  expect(basename(runDir)).toStartWith("antgrid-bridge-tests-");
  expect(dirname(resolve(resolveAbDir()))).toBe(runDir);
});
