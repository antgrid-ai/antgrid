import { expect, test } from "bun:test";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import { resolveAbDir } from "../src/antgrid-dir";

test("the suite never resolves a real Antgrid directory by default", () => {
  const dir = resolve(resolveAbDir());
  expect(dir).not.toBe(resolve(join(homedir(), ".antgrid")));
  expect(dir).not.toBe(resolve(join(homedir(), ".antgrid-dev")));
  expect(dir).toContain("antgrid-bridge-tests-");
});
