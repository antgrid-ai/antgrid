import { expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { bundledPluginPath, materializeAgentAssets, refreshInstalledHooks } from "../src/plugin-root";

test("materialized assets match their source and have stable content addresses", () => {
  const dir = mkdtempSync(join(tmpdir(), "antgrid-assets-"));
  try {
    const first = materializeAgentAssets(dir);
    expect(materializeAgentAssets(dir)).toBe(first);
    for (const file of ["opencode/plugin.ts", "antigravity/post-title.js", "hooks/on-stop", "hooks/on-notification", "hooks/_resolve-api-port.sh"]) {
      expect(readFileSync(join(first, file), "utf8")).toBe(readFileSync(join(import.meta.dir, "../assets", file), "utf8"));
    }
    expect(() => bundledPluginPath(dir, "..", "outside")).toThrow("Unknown bundled agent asset");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("this version's own hook scripts are repaired after another build replaced them", () => {
  const dir = mkdtempSync(join(tmpdir(), "antgrid-assets-"));
  try {
    const script = join(materializeAgentAssets(dir), "hooks", "on-stop");
    const shipped = readFileSync(script, "utf8");
    writeFileSync(script, "another build's");
    const neverInstalled = join(dir, "agent-assets", "b".repeat(64));
    mkdirSync(neverInstalled);

    refreshInstalledHooks(dir);

    expect(readFileSync(script, "utf8")).toBe(shipped);
    expect(existsSync(join(neverInstalled, "hooks"))).toBe(false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("hook scripts installed by an earlier version are brought up to date in place", () => {
  const dir = mkdtempSync(join(tmpdir(), "antgrid-assets-"));
  try {
    const old = join(dir, "agent-assets", "a".repeat(64));
    const foreign = join(dir, "agent-assets", "not-a-digest");
    for (const root of [old, foreign]) {
      mkdirSync(join(root, "hooks"), { recursive: true });
      writeFileSync(join(root, "hooks", "on-stop"), "old");
    }
    mkdirSync(join(old, "opencode"));
    writeFileSync(join(old, "opencode", "plugin.ts"), "old");

    refreshInstalledHooks(dir);

    // The whole set, so an updated script never sources a helper that is not there.
    for (const name of ["on-stop", "on-notification", "_resolve-api-port.sh"]) {
      expect(readFileSync(join(old, "hooks", name), "utf8"))
        .toBe(readFileSync(join(import.meta.dir, "../assets/hooks", name), "utf8"));
    }
    expect(readFileSync(join(old, "opencode", "plugin.ts"), "utf8")).toBe("old");
    expect(readFileSync(join(foreign, "hooks", "on-stop"), "utf8")).toBe("old");
    expect(() => refreshInstalledHooks(join(dir, "missing"))).not.toThrow();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
