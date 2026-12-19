import { afterEach, describe, expect, test } from "bun:test";
import { LEAD_DELIVERY_SETTLE_MS } from "../../src/lead/contracts";
import type { LeadCtx } from "../../src/lead/service";
import { draftTask, LOCAL, makeRig, openLeadRow, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;
const eventLines = () => rig.injected.filter((l) => l.kind === "lead-event");
const poke = (name: string) => ctxOf().event("could_not_deliver" as never, { t: name } as never, [] as never);
const timerOf = () => (rig.svc as unknown as { settleTimer: unknown }).settleTimer;

describe("lead delivery settle window", () => {
  test("the window is two seconds", () => {
    expect(LEAD_DELIVERY_SETTLE_MS).toBe(2000);
  });

  test("two events queued 500 ms apart reach an idle Lead as one batch after the window", async () => {
    let t = 1_000_000;
    rig = makeRig({ now: () => t, deliverySettleMs: 2000 });
    await openLeadRow(rig);
    const before = eventLines().length;
    poke("one");
    t += 500;
    poke("two");
    expect(eventLines().length).toBe(before);
    t += 1499;
    rig.svc.drainOutbox();
    expect(eventLines().length).toBe(before);
    t += 1;
    rig.svc.drainOutbox();
    const batch = eventLines().slice(before);
    expect(batch).toHaveLength(1);
    expect(batch[0]!.text).toContain("one");
    expect(batch[0]!.text).toContain("two");
  });

  test("the window runs from the first line, so a later line does not extend it", async () => {
    let t = 5_000;
    rig = makeRig({ now: () => t, deliverySettleMs: 2000 });
    await openLeadRow(rig);
    const before = eventLines().length;
    poke("one");
    t += 1900;
    poke("two");
    t += 100;
    rig.svc.drainOutbox();
    expect(eventLines().length).toBe(before + 1);
  });

  test("the timer hands the batch over on its own", async () => {
    rig = makeRig({ deliverySettleMs: 120 });
    await openLeadRow(rig);
    const before = eventLines().length;
    poke("one");
    expect(eventLines().length).toBe(before);
    await until(() => eventLines().length === before + 1, "the settled batch");
    expect(timerOf()).toBeNull();
  });

  test("an owner message is handed over at once, and an event queued before it goes with it, not after a wait", async () => {
    let t = 1_000;
    rig = makeRig({ now: () => t, deliverySettleMs: 2000 });
    await openLeadRow(rig);
    const events = eventLines().length;
    await rig.svc.request({ kind: "say", text: "hello lead" } as never, LOCAL);
    expect(rig.injected.some((l) => l.kind === "lead-user" && l.text.endsWith("hello lead"))).toBe(true);
    poke("one");
    expect(eventLines().length).toBe(events);
    await rig.svc.request({ kind: "say", text: "second" } as never, LOCAL);
    expect(eventLines().length).toBe(events + 1);
  });

  test("dispose and shutdown clear a pending timer", async () => {
    rig = makeRig({ deliverySettleMs: 60_000 });
    await openLeadRow(rig);
    poke("one");
    expect(timerOf()).not.toBeNull();
    rig.svc.beginShutdown();
    expect(timerOf()).toBeNull();

    rig.cleanup();
    rig = makeRig({ deliverySettleMs: 60_000 });
    await openLeadRow(rig);
    poke("one");
    expect(timerOf()).not.toBeNull();
    rig.svc.dispose();
    expect(timerOf()).toBeNull();
  });
});

describe("the turn's change counter follows the read-only flag", () => {
  test("a read tool leaves a turn retryable and a mutating one does not", async () => {
    rig = makeRig({ inject: (line) => (rig.injected.push(line), "awaiting-turn" as never) });
    const id = await openLeadRow(rig);
    await rig.svc.request({ kind: "say", text: "hello" } as never, LOCAL);
    rig.svc.deliveryEdges([], [id]);
    const changes = () => ctxOf().leadTurn?.changes;
    expect(changes()).toBe(0);
    await rig.call(id, "get_state");
    await rig.call(id, "read_proof_output", {});
    expect(changes()).toBe(0);
    await draftTask(rig, id);
    expect(changes()).toBe(1);
  });
});
