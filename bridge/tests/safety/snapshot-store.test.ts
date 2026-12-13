// bridge/tests/safety/snapshot-store.test.ts
import { afterEach, describe, expect, it } from "bun:test";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LEAD_SNAPSHOT_NAMESPACE, type SnapshotNamespace } from "../../src/safety/snapshot";

const TEST_NAMESPACE: SnapshotNamespace = {
  refPrefix: "refs/antgrid/test-snapshot", trashDirName: "test-trash", storeFileName: "test-snapshots.json",
};

import { loadSnapshots, saveSnapshots, type StoredSnapshot } from "../../src/safety/snapshot-store";

const dirs: string[] = [];
afterEach(() => { for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true }); });

const entry: StoredSnapshot = {
  terminalId: "t1",
  action: "rm_rf",
  entry: {
    kind: "trash_copy", id: "s1", at: 1, sessionId: "t1", projectPath: "/p", trigger: "rm -rf x",
    files: [{ relPath: "x", trashPath: "/t/x" }], bytes: 1,
  },
};

describe("snapshot store namespaces", () => {
  it("save writes the namespace's store file", () => {
    const abDir = mkdtempSync(join(tmpdir(), "ab-store-"));
    dirs.push(abDir);
    saveSnapshots(abDir, "p1", LEAD_SNAPSHOT_NAMESPACE, [entry]);
    expect(existsSync(join(abDir, "agents", "p1", "safety-snapshots.json"))).toBe(true);
    expect(existsSync(join(abDir, "agents", "p1", "test-snapshots.json"))).toBe(false);
  });

  it("load reads only its own namespace", () => {
    const abDir = mkdtempSync(join(tmpdir(), "ab-store-"));
    dirs.push(abDir);
    saveSnapshots(abDir, "p1", LEAD_SNAPSHOT_NAMESPACE, [entry]);
    expect(loadSnapshots(abDir, "p1", TEST_NAMESPACE)).toEqual([]);
    expect(loadSnapshots(abDir, "p1", LEAD_SNAPSHOT_NAMESPACE)).toEqual([entry]);
  });
});
