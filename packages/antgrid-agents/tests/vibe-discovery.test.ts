import { afterEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { vibeDiscoveryPaths } from "../src/agents/mistral-vibe/discovery";
import { AGENTS } from "../src/agents/registry";

const roots: string[] = [];
afterEach(() => { while (roots.length) rmSync(roots.pop()!, { recursive: true, force: true }); });

test("Windows covers every pip --user Scripts folder, newest Python first", () => {
  const appData = mkdtempSync(join(tmpdir(), "vibe-disc-"));
  roots.push(appData);
  for (const d of ["Python311", "Python312", "Other"]) mkdirSync(join(appData, "Python", d, "Scripts"), { recursive: true });
  expect(vibeDiscoveryPaths("win32", { APPDATA: appData }, "unused")).toEqual([
    join(appData, "Python", "Python312", "Scripts"),
    join(appData, "Python", "Python311", "Scripts"),
  ]);
});

test("Windows with no user Python installs yields nothing", () => {
  expect(vibeDiscoveryPaths("win32", { APPDATA: join(tmpdir(), "vibe-none-xyz") }, "h")).toEqual([]);
});

test("POSIX covers ~/.local/bin", () => {
  expect(vibeDiscoveryPaths("linux", {}, "/home/u")).toEqual([join("/home/u", ".local", "bin")]);
});

test("the vibe registry entry declares discovery paths", () => {
  expect(typeof (AGENTS["mistral-vibe"] as { discoveryPaths?: unknown }).discoveryPaths).toBe("function");
});
