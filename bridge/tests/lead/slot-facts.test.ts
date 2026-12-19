import { afterEach, describe, expect, test } from "bun:test";
import type { LeadCtx } from "../../src/lead/service";
import { LOCAL, draftTask, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = (r: Rig) => (r.svc as unknown as { ctx: LeadCtx }).ctx;
const lines = (needle: string) => rig.injected.filter((l) => l.text.includes(needle));

async function start(lead: string, n: number) {
  const { taskId } = await draftTask(rig, lead, n);
  const r = await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  return { taskId, r };
}

describe("start_task states the facts when a task is queued", () => {
  test("full slots: reason, count and holders in the result, holders in the event line", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    await ctxOf(rig).mutate((d) => {
      d.lead!.concurrency = 3;
    });
    for (let n = 1; n <= 3; n++) expect((await start(lead, n)).r.state).toBe("working");
    const { r } = await start(lead, 4);
    expect(r).toMatchObject({
      state: "queued",
      reason: "no free slot",
      slots: "3 of 3 in use",
      holders: ["Fix bug 1", "Fix bug 2", "Fix bug 3"],
    });
    expect(lines('Task "Fix bug 4" is queued: no free slot (3 of 3 in use: "Fix bug 1", "Fix bug 2", "Fix bug 3").')).toHaveLength(1);
    expect(JSON.stringify(r)).not.toMatch(/idle|stuck/i);
  });

  test("a dependency is named as the reason instead of the slots", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    const a = await start(lead, 1);
    const { taskId } = await draftTask(rig, lead, 2);
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((x) => x.id === taskId)!.afterTaskIds = [a.taskId];
    });
    const r = await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    expect(r).toMatchObject({ state: "queued", reason: "waits on Fix bug 1" });
    expect(lines('Task "Fix bug 2" is queued: it waits on "Fix bug 1".')).toHaveLength(1);
  });

  test("get_state carries the slot count, the holders and why a task is queued", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    await start(lead, 1);
    await start(lead, 2);
    const third = await start(lead, 3);
    const s = await rig.call(lead, "get_state", {});
    expect(s.ok).toBe(true);
    const res = (s.ok ? s.result : {}) as { slots: { used: number; limit: number; limitSetBy: string; holders: { title: string }[] }; tasks: { id: string; queuedBecause?: string }[] };
    expect(res.slots).toMatchObject({ used: 2, limit: 2, limitSetBy: "user" });
    expect(res.slots.holders.map((h) => h.title)).toEqual(["Fix bug 1", "Fix bug 2"]);
    expect(res.tasks.find((t) => t.id === third.taskId)!.queuedBecause).toBe("no_free_slot");
  });
});
