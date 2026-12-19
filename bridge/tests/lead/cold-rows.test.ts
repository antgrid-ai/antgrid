import { afterEach, beforeEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { directoryRowsFor, machineDirectoryRows } from "../../src/session-bus/directory";
import { SessionBusSessionIndex } from "../../src/session-bus/session-index";
import { SessionManager } from "../../src/session-manager";

let abDir: string;
beforeEach(() => {
  abDir = mkdtempSync(join(tmpdir(), "antgrid-cold-rows-"));
});
afterEach(() => rmSync(abDir, { recursive: true, force: true }));

const PID = "projCold";
const base = { createdAt: 1, lastUsedAt: 1, archived: false, tool: "claude-code", mode: "chat" };

function seed(): void {
  const dir = join(abDir, "agents", PID);
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "sessions.json"), JSON.stringify({
    version: 1,
    sessions: [
      { ...base, id: "plain", name: "plain" },
      { ...base, id: "lead", name: "lead", role: "lead" },
      { ...base, id: "worker", name: "worker", leadTaskId: "t1" },
      { ...base, id: "damaged", name: "damaged", leadTaskId: 42 },
    ],
  }));
}

test("a cold read carries the lead fields, a damaged one as a marker", async () => {
  seed();
  const rows = await SessionManager.readPersisted(abDir, PID, true);
  const by = Object.fromEntries(rows.map((r) => [r.id, r]));
  expect(by.lead!.role).toBe("lead");
  expect(by.worker!.leadTaskId).toBe("t1");
  expect(by.damaged!.leadTaskId).toBeDefined();
  expect(by.plain!.role).toBeUndefined();
  expect(by.plain!.leadTaskId).toBeUndefined();
});

test("after a restart the directory and the machine adverts leave the lead and its workers out", async () => {
  seed();
  const index = new SessionBusSessionIndex({ liveSessions: () => null });
  await index.hydrate(abDir, [{ id: PID, label: "cold" }]);
  expect(directoryRowsFor(index, PID).map((r) => r.sessionId)).toEqual(["plain"]);
  const { rows } = machineDirectoryRows(index, [{ projectId: PID, repoKey: "k", branch: "main" }], 40);
  expect(rows.map((r) => r.sessionId)).toEqual(["plain"]);
  expect(index.isLeadContained("lead")).toBe(true);
  expect(index.isLeadContained("worker")).toBe(true);
  expect(index.isLeadContained("damaged")).toBe(true);
  expect(index.isLeadContained("plain")).toBe(false);
  expect(index.isLeadContained("nobody")).toBe(false);
});
