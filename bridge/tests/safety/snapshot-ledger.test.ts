// bridge/tests/safety/snapshot-ledger.test.ts
import { afterEach, describe, expect, it } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { classifyDestructive } from "../../src/safety/destructive-floor";
import {
  LEAD_SNAPSHOT_NAMESPACE, NO_SNAPSHOT_PATTERNS, SNAPSHOT_PATTERNS, sessionTrashDir,
  type SnapshotEntry, type SnapshotNamespace, type SnapshotOutcome, type StashSnapshot, type TrashSnapshot, type UndoResult,
} from "../../src/safety/snapshot";

const TEST_NAMESPACE: SnapshotNamespace = {
  refPrefix: "refs/antgrid/test-snapshot", trashDirName: "test-trash", storeFileName: "test-snapshots.json",
};
import { MAX_STORED, type StoredSnapshot } from "../../src/safety/snapshot-store";
import { SnapshotLedger, type SnapshotLedgerDeps, type SnapshotSinks } from "../../src/safety/snapshot-ledger";

const dirs: string[] = [];
afterEach(() => { for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true }); });
const tempDir = () => { const d = mkdtempSync(join(tmpdir(), "ab-ledger-")); dirs.push(d); return d; };

const stash = (id: string, sessionId = "s1"): StashSnapshot => ({
  kind: "git_stash", id, at: 1, sessionId, projectPath: "/p", trigger: "git reset --hard",
  headSha: "a".repeat(40), stashSha: "b".repeat(40), backupRef: `refs/antgrid/test-snapshot/${id}`,
});
const trash = (id: string, sessionId = "s1"): TrashSnapshot => ({
  kind: "trash_copy", id, at: 1, sessionId, projectPath: "/p", trigger: "rm -rf x",
  files: [{ relPath: "x", trashPath: `/t/${id}/x` }], bytes: 1,
});
const stored = (entry: SnapshotEntry, terminalId = "s1"): StoredSnapshot =>
  ({ terminalId, action: entry.kind === "trash_copy" ? "rm_rf" : "reset_hard", entry });
const snapshotted = (entry: SnapshotEntry): SnapshotOutcome =>
  ({ status: "snapshotted", action: entry.kind === "trash_copy" ? "rm_rf" : "reset_hard", entry });

interface Rig {
  ledger: SnapshotLedger;
  saves: StoredSnapshot[][];
  released: SnapshotEntry[][];
  trashCleared: string[];
  takes: unknown[];
  undos: unknown[];
}

function rig(over: Partial<SnapshotLedgerDeps> & { initial?: StoredSnapshot[] } = {}): Rig {
  const r: Rig = { ledger: undefined as never, saves: [], released: [], trashCleared: [], takes: [], undos: [] };
  const { initial, ...rest } = over;
  r.ledger = new SnapshotLedger({
    abDir: "/ab", projectId: "p1", namespace: TEST_NAMESPACE, now: () => 1000,
    loadSnapshotsFn: () => initial ?? [],
    saveSnapshotsFn: (e) => { r.saves.push(e); },
    releaseSnapshotsFn: async (e) => { r.released.push(e); },
    clearTrashFn: async (id) => { r.trashCleared.push(id); },
    ...rest,
  });
  return r;
}

function sinks(order: string[] = []): SnapshotSinks & { unprotected_: [string, string][]; irreversible_: string[]; stored_: StoredSnapshot[] } {
  const s = {
    unprotected_: [] as [string, string][], irreversible_: [] as string[], stored_: [] as StoredSnapshot[],
    stored(st: StoredSnapshot) { s.stored_.push(st); order.push("stored"); },
    unprotected(t: string, d: string) { s.unprotected_.push([t, d]); },
    irreversible(w: { matched: string }) { s.irreversible_.push(w.matched); },
  };
  return s;
}

const flush = () => new Promise((r) => setTimeout(r, 0));

describe("SnapshotLedger.prepare", () => {
  it("prepare passes text, path, session, abDir and namespace to takeSnapshots", async () => {
    const r = rig({
      namespace: LEAD_SNAPSHOT_NAMESPACE,
      takeSnapshotsFn: async (o) => { r.takes.push(o); return []; },
    });
    await r.ledger.prepare("s1", "git reset --hard", "/checkout");
    expect(r.takes).toEqual([{
      text: "git reset --hard", projectPath: "/checkout", sessionId: "s1", abDir: "/ab", namespace: LEAD_SNAPSHOT_NAMESPACE,
    }]);
  });

  it("prepare turns a thrown pass into failed io_error outcomes per planned action", async () => {
    const r = rig({ takeSnapshotsFn: async () => { throw new Error("boom"); } });
    const out = await r.ledger.prepare("s1", "git reset --hard", "/p");
    expect(out).toHaveLength(1);
    expect(out[0]).toMatchObject({ status: "failed", action: "reset_hard", reason: "io_error" });
    expect((out[0] as { detail: string }).detail).toContain("boom");
  });
});

describe("SnapshotLedger.recordOutcomes", () => {
  it("stores a snapshotted outcome, saves before notifying", () => {
    const order: string[] = [];
    const r = rig();
    const orig = r.ledger as unknown as { save(e: StoredSnapshot[]): void };
    const save = orig.save.bind(r.ledger);
    orig.save = (e) => { order.push("save"); save(e); };
    const s = sinks(order);
    r.ledger.recordOutcomes("s1", [snapshotted(stash("e1"))], [], s);
    expect(order).toEqual(["save", "stored"]);
    expect(r.saves).toHaveLength(1);
    expect(s.stored_[0]).toEqual({ terminalId: "s1", action: "reset_hard", entry: stash("e1") });
    expect(r.ledger.all()).toHaveLength(1);
  });

  it("reports a failed outcome as unprotected with reason and detail", () => {
    const s = sinks();
    rig().ledger.recordOutcomes("s1", [
      { status: "failed", action: "rm_rf", trigger: "rm -rf x", reason: "too_large", detail: "9 GB" },
    ], [], s);
    expect(s.unprotected_).toEqual([["rm -rf x", "too_large: 9 GB"]]);
  });

  it("reports a flagged pattern with no snapshot action as irreversible", () => {
    const w = classifyDestructive("git branch -D topic", "/p").warnings.find((x) => NO_SNAPSHOT_PATTERNS.has(x.pattern))!;
    expect(w).toBeDefined();
    const s = sinks();
    rig().ledger.recordOutcomes("s1", [], [w], s);
    expect(s.irreversible_).toEqual([w.matched]);
    expect(s.unprotected_).toEqual([]);
  });

  it("reports a flagged preparable shape the planner missed as unprotected", () => {
    const w = classifyDestructive("git reset --hard HEAD", "/p").warnings.find((x) => SNAPSHOT_PATTERNS.has(x.pattern))!;
    expect(w).toBeDefined();
    const s = sinks();
    rig().ledger.recordOutcomes("s1", [], [w], s);
    expect(s.unprotected_).toEqual([[w.matched, "reset_hard: the flagged command could not be parsed into a snapshot plan"]]);
  });
});

describe("SnapshotLedger store handling", () => {
  it("saving past MAX_STORED releases the pruned entries", () => {
    const initial = Array.from({ length: MAX_STORED }, (_, i) => stored(trash(`old${i}`)));
    const r = rig({ initial });
    r.ledger.recordOutcomes("s1", [snapshotted(trash("new"))], [], sinks());
    expect(r.ledger.all()).toHaveLength(MAX_STORED);
    expect(r.released).toHaveLength(1);
    expect(r.released[0]!.map((e) => e.id)).toEqual(["old0"]);
  });

  it("releaseOutcomes releases only snapshotted entries", () => {
    const r = rig();
    r.ledger.releaseOutcomes([
      snapshotted(trash("a")),
      { status: "nothing", action: "reset_hard", trigger: "t", detail: "d" },
      { status: "failed", action: "rm_rf", trigger: "t", reason: "io_error", detail: "d" },
    ]);
    expect(r.released.map((g) => g.map((e) => e.id))).toEqual([["a"]]);
  });

  it("releaseOutcomes with nothing snapshotted releases nothing", () => {
    const r = rig();
    r.ledger.releaseOutcomes([]);
    expect(r.released).toEqual([]);
  });
});

describe("SnapshotLedger.retire", () => {
  it("drops the session's entries, releases them and clears its trash", () => {
    const r = rig({ initial: [stored(trash("a"), "s1"), stored(trash("b"), "s2")] });
    r.ledger.retire("s1");
    expect(r.ledger.all().map((e) => e.entry.id)).toEqual(["b"]);
    expect(r.saves).toHaveLength(1);
    expect(r.released.map((g) => g.map((e) => e.id))).toEqual([["a"]]);
    expect(r.trashCleared).toEqual(["s1"]);
  });

  it("clears trash even when the session has no entries", () => {
    const r = rig({ initial: [stored(trash("b"), "s2")] });
    r.ledger.retire("s1");
    expect(r.saves).toEqual([]);
    expect(r.released).toEqual([]);
    expect(r.trashCleared).toEqual(["s1"]);
  });

  it("with the default trash cleaner clears only its namespace", async () => {
    const abDir = tempDir();
    const lead = sessionTrashDir("s1", LEAD_SNAPSHOT_NAMESPACE, abDir);
    const other = sessionTrashDir("s1", TEST_NAMESPACE, abDir);
    mkdirSync(lead, { recursive: true });
    mkdirSync(other, { recursive: true });
    const ledger = new SnapshotLedger({
      abDir, projectId: "p1", namespace: LEAD_SNAPSHOT_NAMESPACE, now: () => 1, loadSnapshotsFn: () => [],
    });
    ledger.retire("s1");
    for (let i = 0; i < 20 && existsSync(lead); i++) await flush();
    expect(existsSync(lead)).toBe(false);
    expect(existsSync(other)).toBe(true);
  });
});

describe("SnapshotLedger.undo", () => {
  const ok: UndoResult = { ok: true, detail: "restored" };

  it("unknown id", async () => {
    expect(await rig().ledger.undo("nope")).toEqual({ kind: "unknown" });
  });

  it("already undone returns the entry", async () => {
    const e = { ...stored(trash("a")), undoneAt: 5 };
    expect(await rig({ initial: [e] }).ledger.undo("a")).toEqual({ kind: "already", entry: e });
  });

  it("a concurrent second call is busy", async () => {
    let release!: (r: UndoResult) => void;
    const r = rig({
      initial: [stored(trash("a"))],
      undoSnapshotFn: () => new Promise<UndoResult>((res) => { release = res; }),
    });
    const first = r.ledger.undo("a");
    expect(await r.ledger.undo("a")).toEqual({ kind: "busy" });
    release(ok);
    expect((await first).kind).toBe("done");
  });

  it("success stamps undoneAt from now", async () => {
    const r = rig({ initial: [stored(trash("a"))], undoSnapshotFn: async () => ok, now: () => 4242 });
    const out = await r.ledger.undo("a");
    expect(out).toMatchObject({ kind: "done", updated: { undoneAt: 4242 } });
    expect(r.ledger.all()[0]!.undoneAt).toBe(4242);
  });

  it("failure records the detail and leaves it spendable", async () => {
    const r = rig({ initial: [stored(trash("a"))], undoSnapshotFn: async () => ({ ok: false, detail: "push rejected" }) });
    const out = await r.ledger.undo("a");
    expect(out).toMatchObject({ kind: "done", updated: { failure: "push rejected" } });
    expect(r.ledger.all()[0]!.undoneAt).toBeUndefined();
  });

  it("a thrown undo is recorded as a failure", async () => {
    const r = rig({ initial: [stored(trash("a"))], undoSnapshotFn: async () => { throw new Error("kaput"); } });
    const out = await r.ledger.undo("a");
    expect((out as { updated: StoredSnapshot }).updated.failure).toContain("kaput");
  });

  it("a returned safety snapshot is stored as force_push for pre_push_sha", async () => {
    const safety = {
      kind: "pre_push_sha" as const, id: "sf", at: 1, sessionId: "s1", projectPath: "/p", trigger: "undo",
      remote: "origin", ref: "refs/heads/main", remoteSha: "c".repeat(40), backupRef: "refs/x/sf",
    };
    const r = rig({ initial: [stored(trash("a"), "s7")], undoSnapshotFn: async () => ({ ok: true, detail: "", safety }) });
    const out = await r.ledger.undo("a");
    expect(out).toMatchObject({ kind: "done", safety: { terminalId: "s7", action: "force_push", entry: safety } });
    expect(r.ledger.all().map((e) => e.entry.id)).toEqual(["a", "sf"]);
  });

  it("a returned stash safety is stored as reset_hard", async () => {
    const r = rig({ initial: [stored(trash("a"))], undoSnapshotFn: async () => ({ ok: true, detail: "", safety: stash("sf") }) });
    const out = await r.ledger.undo("a");
    expect(out).toMatchObject({ kind: "done", safety: { action: "reset_hard" } });
  });

  it("passes the ledger's namespace to undoSnapshot", async () => {
    const r = rig({
      namespace: LEAD_SNAPSHOT_NAMESPACE, abDir: "/ab", initial: [stored(trash("a"))],
      undoSnapshotFn: async (_e, o) => { r.undos.push(o); return ok; },
    });
    await r.ledger.undo("a");
    expect(r.undos).toEqual([{ abDir: "/ab", namespace: LEAD_SNAPSHOT_NAMESPACE }]);
  });
});

describe("SnapshotLedger namespaces on disk", () => {
  it("a lead-namespace ledger keeps its own store file", () => {
    const abDir = tempDir();
    const lead = new SnapshotLedger({ abDir, projectId: "p1", namespace: LEAD_SNAPSHOT_NAMESPACE, now: () => 1 });
    lead.recordOutcomes("s1", [snapshotted(trash("a"))], [], sinks());
    expect(existsSync(join(abDir, "agents", "p1", "safety-snapshots.json"))).toBe(true);
    expect(existsSync(join(abDir, "agents", "p1", "test-snapshots.json"))).toBe(false);
    const other = new SnapshotLedger({ abDir, projectId: "p1", namespace: TEST_NAMESPACE, now: () => 1 });
    expect(other.all()).toEqual([]);
  });
});
