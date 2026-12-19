import { afterEach, expect, test } from "bun:test";

import { Database } from "bun:sqlite";
import { appendFileSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { AntigravityTitleWatcher } from "../../packages/antgrid-agents/src/agents/antigravity/title-watcher";
import { resolveAntigravityTitle } from "../../packages/antgrid-agents/src/agents/antigravity/title";
import { SessionManager } from "../src/session-manager";
import { SessionNamer } from "../src/session-namer";

const dirs: string[] = [];
const watchers: AntigravityTitleWatcher[] = [];
function tmp() { const d = mkdtempSync(join(tmpdir(), "ab-agy-title-")); dirs.push(d); return d; }
afterEach(() => {
  for (const w of watchers.splice(0)) w.stop();
  for (const d of dirs.splice(0)) try { rmSync(d, { recursive: true, force: true }); } catch {}
});

function makeWatcher(home: string, calls: Array<[string, string]>): AntigravityTitleWatcher {
  const w = new AntigravityTitleWatcher(home, (cid, title) => calls.push([cid, title]), 20, 50);
  watchers.push(w);
  return w;
}

const line = (cid: string, display: string) =>
  `${JSON.stringify({ display, conversationId: cid, type: "slash_command" })}\n`;

function writeSummariesDb(home: string, rows: Array<{ id: string; title?: string; preview?: string }>) {
  const db = new Database(join(home, "conversation_summaries.db"));
  db.run("CREATE TABLE IF NOT EXISTS conversation_summaries (conversation_id TEXT PRIMARY KEY, title TEXT, preview TEXT)");
  const stmt = db.query(
    "INSERT INTO conversation_summaries (conversation_id, title, preview) VALUES (?, ?, ?) " +
    "ON CONFLICT(conversation_id) DO UPDATE SET title=excluded.title, preview=excluded.preview",
  );
  for (const r of rows) stmt.run(r.id, r.title ?? "", r.preview ?? "");
  db.close();
}

test("emits (conversationId, name) once when a /rename is appended after start", async () => {
  const home = tmp();
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  appendFileSync(join(home, "history.jsonl"), line("c1", "/rename my chat"));
  await Bun.sleep(300);
  expect(calls).toEqual([["c1", "my chat"]]);
});

// agy writes its own conversation preview into that DB, and we deliberately do
// not read it: Antgrid names the session itself, so the only title this watcher
// carries is one the user typed (see ResolvedTitle in agents/types.ts).
test("ignores agy's generated preview, and still emits a later /rename", async () => {
  const home = tmp();
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  writeSummariesDb(home, [{ id: "c1", preview: "Casual Greeting And Introduction" }]);
  await Bun.sleep(300);
  expect(calls).toEqual([]);
  appendFileSync(join(home, "history.jsonl"), line("c1", "/rename mine"));
  await Bun.sleep(300);
  expect(calls).toEqual([["c1", "mine"]]);
});

test("does not re-emit a title that has not changed", async () => {
  const home = tmp();
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  appendFileSync(join(home, "history.jsonl"), line("c1", "/rename stable"));
  await Bun.sleep(300);
  appendFileSync(join(home, "history.jsonl"), line("c1", "/logout"));
  await Bun.sleep(300);
  expect(calls).toEqual([["c1", "stable"]]);
});

test("seeds pre-existing titles at start without emitting them", async () => {
  const home = tmp();
  writeFileSync(join(home, "history.jsonl"), line("c1", "/rename before start"));
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  await Bun.sleep(300);
  expect(calls).toEqual([]);
});

test("bare /rename does not emit", async () => {
  const home = tmp();
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  appendFileSync(join(home, "history.jsonl"), line("c1", "/rename"));
  await Bun.sleep(300);
  expect(calls).toEqual([]);
});

test("start() no-ops (no throw, no emit) when the agy home dir is absent", async () => {
  const home = join(tmp(), "does-not-exist");
  const calls: Array<[string, string]> = [];
  expect(() => makeWatcher(home, calls).start()).not.toThrow();
  await Bun.sleep(100);
  expect(calls).toEqual([]);
});

// An F2 rename from agy's `/resume` picker rewrites only conversation_summaries.db
// `title`, the same column agy writes its own generated name to. Every DB here
// is a scratch copy under a temp home, shaped like agy's (title/preview columns).
const setDbTitle = (home: string, id: string, title: string, preview: string) =>
  writeSummariesDb(home, [{ id, title, preview }]);

test("an F2 rename of an agy-named conversation is reported", async () => {
  const home = tmp();
  setDbTitle(home, "c1", "Greeting And Introduction", "Greeting And Introduction");
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  setDbTitle(home, "c1", "my f2 name", "Greeting And Introduction");
  await Bun.sleep(300);
  expect(calls).toEqual([["c1", "my f2 name"]]);
});

test("agy naming a conversation for the first time is not reported", async () => {
  const home = tmp();
  setDbTitle(home, "c1", "", "say hi");
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  // Older builds left the raw prompt in `preview`; current ones match `title`.
  setDbTitle(home, "c1", "Greeting And Introduction", "say hi");
  setDbTitle(home, "c2", "Fresh Conversation", "Fresh Conversation");
  await Bun.sleep(300);
  expect(calls).toEqual([]);
});

test("agy renaming a conversation in both columns is not reported", async () => {
  const home = tmp();
  setDbTitle(home, "c1", "First Guess", "First Guess");
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  setDbTitle(home, "c1", "Better Guess", "Better Guess");
  await Bun.sleep(300);
  expect(calls).toEqual([]);
});

test("an F2 rename committed only to the -wal is reported", async () => {
  const home = tmp();
  setDbTitle(home, "c1", "Generated", "Generated");
  // agy keeps its DB open in WAL mode, so a commit lands in the -wal and the
  // main file is untouched until a checkpoint.
  const writer = new Database(join(home, "conversation_summaries.db"));
  writer.run("PRAGMA journal_mode = WAL");
  writer.run("PRAGMA wal_autocheckpoint = 0");
  try {
    const calls: Array<[string, string]> = [];
    makeWatcher(home, calls).start();
    writer.run("UPDATE conversation_summaries SET title = 'wal rename' WHERE conversation_id = 'c1'");
    await Bun.sleep(300);
    expect(calls).toEqual([["c1", "wal rename"]]);
  } finally {
    writer.close();
  }
});

test("an F2 rename is reported when the DB did not exist at start", async () => {
  const home = tmp();
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  setDbTitle(home, "c1", "Generated", "Generated");
  await Bun.sleep(300);
  expect(calls).toEqual([]);
  setDbTitle(home, "c1", "picked later", "Generated");
  await Bun.sleep(300);
  expect(calls).toEqual([["c1", "picked later"]]);
});

test("a rename agy records in both stores is reported once", async () => {
  const home = tmp();
  setDbTitle(home, "c1", "Generated", "Generated");
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  appendFileSync(join(home, "history.jsonl"), line("c1", "/rename both"));
  setDbTitle(home, "c1", "both", "Generated");
  await Bun.sleep(300);
  expect(calls).toEqual([["c1", "both"]]);
});

test("/rename, then F2, then the same /rename again reports each one", async () => {
  const home = tmp();
  setDbTitle(home, "c1", "Generated", "Generated");
  const calls: Array<[string, string]> = [];
  makeWatcher(home, calls).start();
  appendFileSync(join(home, "history.jsonl"), line("c1", "/rename a"));
  await Bun.sleep(300);
  setDbTitle(home, "c1", "b", "Generated");
  await Bun.sleep(300);
  appendFileSync(join(home, "history.jsonl"), line("c1", "/rename a"));
  await Bun.sleep(300);
  expect(calls).toEqual([["c1", "a"], ["c1", "b"], ["c1", "a"]]);
});

test("an F2 rename reaches the session title and outlasts the next turn's re-read", async () => {
  const home = tmp();
  const store = tmp();
  setDbTitle(home, "conv-1", "Generated", "Generated");
  writeFileSync(join(home, "transcript_full.jsonl"), `{"type":"USER_INPUT","content":"say hi"}\n`);

  const sm = new SessionManager({
    projectId: "p1", storeDir: store, projectPath: store,
    terminalManager: {
      has: () => true, kill: () => {}, forget: () => {},
      treeKilled: () => Promise.resolve(), spawn: (cfg: any) => cfg.terminalId,
    } as any,
    agentSpec: { command: "agy", name: "antigravity" },
    sendMessage: () => {},
  });
  const slot = sm.create();
  expect(sm.setAgentSession(slot.id, "conv-1")).toBe(true);
  const namer = new SessionNamer({ applyAutoName: (id, name, rank) => sm.applyAutoName(id, name, rank) });

  // The same routing agent-core gives every spec's observeTitles.
  const w = new AntigravityTitleWatcher(home, (cid, title) => {
    const id = sm.findSlotByAgentSession(cid);
    if (id) namer.onStructuredTitle(id, title, "manual");
  }, 20, 50);
  watchers.push(w);
  w.start();

  setDbTitle(home, "conv-1", "my f2 name", "Generated");
  await Bun.sleep(300);
  namer.flush();
  expect(sm.get(slot.id)!.name).toBe("my f2 name");

  // The next turn's hook re-derives a first-message title; it must not win.
  const resolved = await resolveAntigravityTitle("conv-1", home, join(home, "transcript_full.jsonl"));
  expect(resolved).toEqual({ title: "say hi", kind: "first-message" });
  namer.onStructuredTitle(slot.id, resolved!.title, resolved!.kind);
  namer.flush();
  expect(sm.get(slot.id)!.name).toBe("my f2 name");
});
