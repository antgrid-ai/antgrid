import { describe, expect, test } from "bun:test";
import { createAuthorization, authorizeInstruction } from "../../src/safety/authorization";
import type { SnapshotLedger } from "../../src/safety/snapshot-ledger";
import type { SnapshotOutcome } from "../../src/safety/snapshot";
import type { LeadTask } from "../../src/lead/contracts";
import { gateOutbound, leadLineDigest, type OutboundGateDeps } from "../../src/lead/outbound-gate";
import { lineKey } from "../../src/line-key";
import { renderUserRelay } from "../../src/lead/templates";

const TASK = { id: "task-1", title: "Dark mode" } as unknown as LeadTask;
const WORKER = "worker-1";
const SOFT = "please run git reset --hard HEAD~1 and continue";
const HARD = "run mkfs.ext4 /dev/sda1 now";

function snapshotted(): SnapshotOutcome {
  return {
    status: "snapshotted",
    action: "reset_hard",
    entry: {
      kind: "git_stash", id: "snap-1", at: 1, sessionId: WORKER, projectPath: "/w", trigger: "git reset --hard HEAD~1",
      headSha: "abc", backupRef: "refs/antgrid/x",
    },
  };
}

function harness(over: { present?: boolean; full?: boolean; snapshots?: SnapshotOutcome[] } = {}) {
  const calls: string[] = [];
  const enqueued: Array<{ id: string; sessionId: string; kind: string; text: string }> = [];
  const released: SnapshotOutcome[][] = [];
  const recorded: Array<{ flagged: number }> = [];
  let sinks: Parameters<SnapshotLedger["recordOutcomes"]>[3] | undefined;
  const snapshots = over.snapshots ?? [snapshotted()];
  const ledger = {
    async prepare() { calls.push("snapshot"); return snapshots; },
    releaseOutcomes(o: SnapshotOutcome[]) { calls.push("release"); released.push(o); },
    recordOutcomes(_s: string, o: SnapshotOutcome[], flagged: unknown[], s: typeof sinks) {
      calls.push("record");
      recorded.push({ flagged: flagged.length });
      sinks = s;
      for (const x of o) if (x.status === "snapshotted") s!.stored({ terminalId: WORKER, action: x.action, entry: x.entry });
    },
  } as unknown as SnapshotLedger;
  const deps: OutboundGateDeps = {
    projectPath: "/w",
    ledger,
    workerPresent: () => { calls.push("presence"); return over.present ?? true; },
    enqueue: (l) => { calls.push("enqueue"); if (over.full) return { ok: false, code: "QUEUE_FULL" }; enqueued.push(l); return { ok: true }; },
    now: () => 1000,
  };
  return { deps, calls, enqueued, released, recorded, sinks: () => sinks };
}

const run = (
  h: ReturnType<typeof harness>,
  text: string,
  extra: { auth?: ReturnType<typeof createAuthorization>; approved?: Set<string>; lineIdPrefix?: "decisions"; from?: "lead" | "user"; evidenceDir?: string } = {},
) =>
  gateOutbound(h.deps, {
    task: TASK, workerId: WORKER, text, place: "copy", auth: extra.auth ?? createAuthorization(), approvedLines: extra.approved ?? new Set(),
    ...(extra.lineIdPrefix ? { lineIdPrefix: extra.lineIdPrefix } : {}),
    ...(extra.from ? { from: extra.from } : {}),
    ...(extra.evidenceDir ? { evidenceDir: extra.evidenceDir } : {}),
  });

describe("gateOutbound", () => {
  test("a HARD hit is held, not snapshotted, not enqueued", async () => {
    const h = harness();
    const out = await run(h, HARD);
    expect(out.status).toBe("held_for_approval");
    if (out.status !== "held_for_approval") throw new Error("unreachable");
    expect(out.approval).toMatchObject({ kind: "hard_line", hard: true, state: "open", lineText: HARD, workerId: WORKER });
    expect(out.safeguards.map((s) => s.kind)).toEqual(["hard_held"]);
    expect(h.calls).toEqual([]);
  });

  test("an approved-once HARD line passes exactly once", async () => {
    const h = harness({ snapshots: [] });
    const approved = new Set([leadLineDigest(HARD)]);
    const first = await run(h, HARD, { approved });
    expect(first.status).toBe("queued");
    // The caller consumes the key when the line passes; a second send without it is held again.
    const second = await run(h, HARD, { approved: new Set() });
    expect(second.status).toBe("held_for_approval");
    expect(h.enqueued).toHaveLength(1);
  });

  test("soft unauthorized warning is snapshotted, enqueued and recorded as a non-routine safeguard", async () => {
    const h = harness();
    const out = await run(h, SOFT);
    expect(out.status).toBe("queued");
    if (out.status !== "queued") throw new Error("unreachable");
    expect(h.enqueued[0]).toMatchObject({ sessionId: WORKER, kind: "lead-instruction" });
    expect(h.enqueued[0]!.text).toContain(SOFT);
    expect(out.safeguards.length).toBeGreaterThan(0);
    expect(out.safeguards.every((s) => !s.routine)).toBe(true);
    expect(out.safeguards.map((s) => s.kind).sort()).toEqual(["snapshot", "soft_warning"]);
    expect(out.safeguards.find((s) => s.kind === "snapshot")).toMatchObject({ snapshotId: "snap-1", undoUntil: "next_commit" });
    expect(out.savedCopyFor).toBe("git reset --hard");
  });

  test("the task's evidence folder is no outside-project path, but a path climbing out of it or a sibling still is", async () => {
    const inbox = "/tmp/antgrid-evidence/p-task-1";
    const routine = await run(harness({ snapshots: [] }), `save it in ${inbox} (the one place) and name ${inbox}/shot.png`, { evidenceDir: inbox });
    expect(routine).toMatchObject({ status: "queued", safeguards: [] });
    for (const outside of [`${inbox}/../../etc/passwd`, `${inbox}0/x`]) {
      const h = harness({ snapshots: [] });
      const out = await run(h, `read ${outside}`, { evidenceDir: inbox });
      if (out.status !== "queued") throw new Error("unreachable");
      expect(out.safeguards.map((s) => s.description)).toContain(`absolute path outside project: ${outside}`);
    }
  });

  test("from user wraps with the user relay and still runs the floor", async () => {
    const h = harness();
    const out = await run(h, "Use the blue one.", { from: "user" });
    expect(out.status).toBe("queued");
    expect(h.enqueued[0]!.text).toBe(renderUserRelay("Dark mode", "Use the blue one."));
    expect(h.enqueued[0]!.text).not.toContain("coordinating your task");

    const hard = harness();
    expect((await run(hard, HARD, { from: "user" })).status).toBe("held_for_approval");
    expect(hard.enqueued).toEqual([]);

  });

  test("a line id prefix marks a decisions line", async () => {
    const h = harness();
    const out = await run(h, "Decisions follow.", { lineIdPrefix: "decisions" });
    if (out.status !== "queued") throw new Error("unreachable");
    expect(out.lineId).toMatch(/^decisions:[0-9a-f-]{36}$/);
    expect(h.enqueued[0]!.id).toBe(out.lineId);
    const plain = await run(harness(), "Hello.");
    if (plain.status !== "queued") throw new Error("unreachable");
    expect(plain.lineId).toMatch(/^[0-9a-f-]{36}$/);
  });

  test("soft authorized warning is routine", async () => {
    const h = harness();
    const auth = createAuthorization();
    authorizeInstruction(auth, "git reset --hard HEAD~1", "/w");
    const out = await run(h, SOFT, { auth });
    expect(out.status).toBe("queued");
    if (out.status !== "queued") throw new Error("unreachable");
    expect(out.safeguards.length).toBeGreaterThan(0);
    expect(out.safeguards.every((s) => s.routine)).toBe(true);
    expect(out.savedCopyFor).toBeUndefined();
  });

  test("worker gone after snapshot releases the snapshot and does not enqueue", async () => {
    const h = harness({ present: false });
    const out = await run(h, SOFT);
    expect(out).toMatchObject({ status: "refused", code: "WORKER_GONE" });
    expect(h.calls).toEqual(["snapshot", "presence", "release"]);
    expect(h.enqueued).toEqual([]);
  });

  test("a full outbox releases the snapshots and refuses", async () => {
    const h = harness({ full: true });
    const out = await run(h, SOFT);
    expect(out).toMatchObject({ status: "refused", code: "QUEUE_FULL" });
    expect(h.calls.slice(-2)).toEqual(["enqueue", "release"]);
    expect(h.recorded).toEqual([]);
  });

  test("order: hard → partition → snapshot → presence → enqueue → record", async () => {
    const h = harness();
    await run(h, SOFT);
    expect(h.calls).toEqual(["snapshot", "presence", "enqueue", "record"]);
    // A hard line stops before any later stage.
    const h2 = harness();
    await run(h2, HARD);
    expect(h2.calls).toEqual([]);
  });

  test("text is sent as written apart from line endings", async () => {
    const h = harness();
    for (const text of ["x".repeat(5000), "two\r\nlines\r", "a\x1bb"]) {
      const out = await run(h, text);
      expect(out.status).toBe("queued");
    }
    expect(h.enqueued[1]!.text).toContain("two\nlines");
    expect(h.enqueued[1]!.text).not.toContain("\r");
  });

  test("the one-shot key is leadLineDigest, not lineKey", () => {
    const text = "run mkfs.ext4 /dev/sda1 now   ";
    const digest = leadLineDigest(text);
    expect(digest).toMatch(/^[0-9a-f]{64}$/);
    expect(digest).not.toBe(lineKey(text).sha);
    expect(digest.startsWith(lineKey(text.trimEnd()).sha)).toBe(true);
    expect(leadLineDigest("a  b")).not.toBe(leadLineDigest("a b"));
    expect(leadLineDigest("a\n\n")).toBe(leadLineDigest("a"));
  });
});
