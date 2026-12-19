// bridge/src/safety/snapshot-ledger.ts
import { logger } from "../logger";
import {
  clearSessionTrash, planSnapshots, releaseSnapshots, takeSnapshots, undoSnapshot,
  NO_SNAPSHOT_PATTERNS, SNAPSHOT_PATTERNS,
  type SnapshotEntry, type SnapshotNamespace, type SnapshotOutcome, type UndoResult,
} from "./snapshot";
import { loadSnapshots, pruneSnapshots, saveSnapshots, type StoredSnapshot } from "./snapshot-store";
import type { FloorWarning } from "./destructive-floor";

const log = logger.child({ component: "safety-snapshots" });

export interface SnapshotLedgerDeps {
  abDir: string;
  projectId: string;
  /** Where this ledger's refs, trash and store file live. Required: a default would hand one supervisor another's store. */
  namespace: SnapshotNamespace;
  now: () => number;
  takeSnapshotsFn?: typeof takeSnapshots;
  undoSnapshotFn?: typeof undoSnapshot;
  clearTrashFn?: (sessionId: string) => Promise<void>;
  releaseSnapshotsFn?: (entries: SnapshotEntry[]) => Promise<void>;
  loadSnapshotsFn?: () => StoredSnapshot[];
  saveSnapshotsFn?: (entries: StoredSnapshot[]) => void;
}

/** Where recordOutcomes reports what the user must be told. */
export interface SnapshotSinks {
  stored(st: StoredSnapshot): void;
  unprotected(trigger: string, detail: string): void;
  irreversible(warning: FloorWarning): void;
}

export type UndoOutcome =
  | { kind: "unknown" }
  | { kind: "busy" }
  | { kind: "already"; entry: StoredSnapshot }
  | { kind: "done"; updated?: StoredSnapshot; safety?: StoredSnapshot };

export class SnapshotLedger {
  // Read-through cache of the project's snapshot store. Cached because status
  // broadcasts read the whole list; every mutation writes through and prunes on
  // the same terms as the file, so the two agree.
  private stored: StoredSnapshot[] | null = null;
  // Undos in flight, by snapshot id. Two taps on one row must not run two undos:
  // the second would be acting on a tree the first already moved.
  private undoing = new Set<string>();

  constructor(private deps: SnapshotLedgerDeps) {}

  all(): StoredSnapshot[] {
    const d = this.deps;
    this.stored ??= d.loadSnapshotsFn ? d.loadSnapshotsFn() : loadSnapshots(d.abDir, d.projectId, d.namespace);
    return this.stored;
  }

  // Prunes before caching, not only before writing: an entry the file drops is an
  // undo offer the next restart cannot honor, so advertising it would promise a
  // tap that silently stops working. Whatever the prune drops takes its bytes and
  // its gc pin with it.
  private save(entries: StoredSnapshot[]): void {
    const d = this.deps;
    const { kept, dropped } = pruneSnapshots(entries);
    this.stored = kept;
    (d.saveSnapshotsFn ?? ((e: StoredSnapshot[]) => saveSnapshots(d.abDir, d.projectId, d.namespace, e)))(kept);
    if (dropped.length) this.release(dropped);
  }

  // Fire-and-forget: the entries are already unreachable through the store, so
  // nothing the user can still act on waits on the cleanup.
  private release(entries: StoredSnapshot[]): void {
    this.releaseEntries(entries.map((e) => e.entry));
  }

  // The same cleanup for captures that never made it INTO the store, which the store
  // can therefore never retire on their behalf.
  private releaseEntries(entries: SnapshotEntry[]): void {
    if (entries.length === 0) return;
    const d = this.deps;
    void (d.releaseSnapshotsFn ?? ((e: SnapshotEntry[]) =>
      releaseSnapshots(e, { abDir: d.abDir, namespace: d.namespace })))(entries)
      .catch((err: unknown) => log.warn("snapshot cleanup failed: %s", err));
  }

  /** Releases captures that were never stored because the line they protected was never sent. */
  releaseOutcomes(outcomes: SnapshotOutcome[]): void {
    this.releaseEntries(outcomes.flatMap((o) => (o.status === "snapshotted" ? [o.entry] : [])));
  }

  /**
   * Take the snapshots the about-to-be-injected text calls for. Records and
   * advertises nothing: the inject that would justify an undo offer has not
   * happened yet, and a promise about a reply that was never sent is worse than
   * no promise at all.
   */
  async prepare(sessionId: string, text: string, projectPath: string): Promise<SnapshotOutcome[]> {
    const d = this.deps;
    try {
      return await (d.takeSnapshotsFn ?? takeSnapshots)({
        text, projectPath, sessionId, abDir: d.abDir, namespace: d.namespace,
      });
    } catch (err) {
      // takeSnapshots reports its own failures as outcomes, so reaching here means
      // it could not even do that. planSnapshots is pure, so the rows can still
      // name which actions went unprotected.
      log.error("snapshot pass failed for %s: %s", sessionId, err);
      return planSnapshots(text).map((p): SnapshotOutcome => ({
        status: "failed", action: p.action, trigger: p.trigger, reason: "io_error", detail: String(err),
      }));
    }
  }

  /**
   * Turn the outcomes into what the user can act on. Only a captured snapshot
   * becomes an undo offer; an action that could NOT be protected becomes an
   * unsuppressible advisory row instead, because the one thing worse than a
   * flagged action is being told it can be undone when it cannot.
   *
   * The failure row is written even when authorization suppressed the warning:
   * the user authorized the operation, never the loss of its undo.
   *
   * `flagged` is the floor's own verdict, and it is the backstop for the two
   * parsers disagreeing: a preparable shape the floor recognized but the planner
   * produced no plan for would otherwise pass in complete silence, which reads to
   * the user exactly like an action that was fully snapshotted. A flagged shape no
   * snapshot action can EVER cover reports that fact rather than passing in silence.
   */
  recordOutcomes(sessionId: string, outcomes: SnapshotOutcome[], flagged: FloorWarning[], sinks: SnapshotSinks): void {
    for (const o of outcomes) {
      if (o.status === "snapshotted") {
        const st: StoredSnapshot = { terminalId: sessionId, action: o.action, entry: o.entry };
        this.save([...this.all(), st]);
        sinks.stored(st);
        continue;
      }
      // "nothing" means nothing was at risk, which needs no row of its own.
      if (o.status !== "failed") continue;
      sinks.unprotected(o.trigger, `${o.reason}: ${o.detail}`);
    }

    const covered = new Set(outcomes.map((o) => o.action));
    for (const w of flagged) {
      const action = SNAPSHOT_PATTERNS.get(w.pattern);
      if (!action) {
        if (NO_SNAPSHOT_PATTERNS.has(w.pattern)) sinks.irreversible(w);
        continue;
      }
      if (covered.has(action)) continue;
      sinks.unprotected(w.matched, `${action}: the flagged command could not be parsed into a snapshot plan`);
    }
  }

  // Drops this session's undo offers and the copies behind them. Called only for
  // a genuinely new session on the slot, never on a disarm.
  retire(sessionId: string): void {
    const d = this.deps;
    const before = this.all();
    const kept = before.filter((e) => e.terminalId !== sessionId);
    const retired = before.filter((e) => e.terminalId === sessionId);
    if (retired.length) {
      this.save(kept);
      // A backup ref pins its stash commit against `git gc` for as long as it
      // exists, so the git side of a retire needs the same cleanup the trash side
      // has always had.
      this.release(retired);
    }
    void (d.clearTrashFn ?? ((id: string) => clearSessionTrash(id, d.namespace, d.abDir)))(sessionId)
      .catch((err: unknown) => log.warn("trash cleanup failed for %s: %s", sessionId, err));
  }

  async undo(snapshotId: string): Promise<UndoOutcome> {
    const d = this.deps;
    const st = this.all().find((e) => e.entry.id === snapshotId);
    if (!st) return { kind: "unknown" };
    if (st.undoneAt !== undefined) return { kind: "already", entry: st };
    if (this.undoing.has(snapshotId)) return { kind: "busy" };
    this.undoing.add(snapshotId);

    let result: UndoResult;
    try {
      result = await (d.undoSnapshotFn ?? undoSnapshot)(st.entry, { abDir: d.abDir, namespace: d.namespace });
    } catch (err) {
      result = { ok: false, detail: String(err) };
    } finally {
      this.undoing.delete(snapshotId);
    }

    // Re-read rather than mutating the entry found before the await: a snapshot
    // taken while the undo ran has already rewritten the list.
    const entries = this.all().map((e) => e.entry.id !== snapshotId ? e : {
      ...e,
      undoneAt: result.ok ? d.now() : undefined,
      failure: result.ok ? undefined : result.detail,
    });
    // The undo had to discard live state to get back, so that state was stashed on
    // the way past. Recording it is what keeps the undo from being the second
    // destructive act.
    const safety: StoredSnapshot | undefined = result.safety
      ? {
        terminalId: st.terminalId,
        action: result.safety.kind === "pre_push_sha" ? "force_push" : "reset_hard",
        entry: result.safety,
      }
      : undefined;
    this.save(safety ? [...entries, safety] : entries);

    return { kind: "done", updated: this.all().find((e) => e.entry.id === snapshotId), safety };
  }
}
