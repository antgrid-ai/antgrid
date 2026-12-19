import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { ProjectCore } from "../../src/project-core";
import type { MessageBus } from "../../src/message-bus";
import type { LeadAdvertSummary } from "../../src/lead/contracts";

const cleanup: Array<() => void | Promise<unknown>> = [];
afterEach(async () => { for (const fn of cleanup.splice(0).reverse()) try { await fn(); } catch {} });

function fakeLead() {
  const state = { advert: undefined as LeadAdvertSummary | undefined };
  let listener: (() => void) | null = null;
  const lead = {
    isLeadOwned: (id: string) => id === "w1",
    isLeadSession: (id: string) => id === "L",
    advert: () => state.advert,
    keepsWarm: () => false,
    onChange: (fn: () => void) => { listener = fn; return () => { listener = null; }; },
    wire: () => ({ needsYou: [], tasks: [], approvals: [], workers: [], quiet: false, lead: null }),
  };
  return { state, lead, fire: () => listener?.() };
}

async function startCore(withLead: boolean) {
  // The lead is on by default, so the real core reads and writes the Antgrid home directory.
  const realAbDir = process.env.ANTGRID_DIR;
  const abDir = mkdtempSync(join(tmpdir(), "antgrid-core-lead-home-"));
  process.env.ANTGRID_DIR = abDir;
  cleanup.push(() => {
    if (realAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = realAbDir;
    rmSync(abDir, { recursive: true, force: true });
  });
  if (!withLead) {
    // ProjectCore reads the flag from process.env; it has no env seam of its own.
    const realFlag = process.env.ANTGRID_LEAD;
    process.env.ANTGRID_LEAD = "0";
    cleanup.push(() => { if (realFlag === undefined) delete process.env.ANTGRID_LEAD; else process.env.ANTGRID_LEAD = realFlag; });
  }
  const folder = mkdtempSync(join(tmpdir(), "antgrid-core-lead-"));
  cleanup.push(() => rmSync(folder, { recursive: true, force: true }));
  writeFileSync(join(folder, "antgrid.yaml"), "");
  const pc = new ProjectCore({
    folder, mode: "local",
    identity: { deviceId: randomUUID(), deviceName: "local", createdAt: new Date().toISOString() },
  });
  cleanup.push(() => pc.shutdown());
  await pc.start();
  const core = (pc as unknown as { core: { refreshSessionWork(): void } }).core;
  core.refreshSessionWork = () => {};
  const fake = fakeLead();
  if (withLead) {
    Object.defineProperty(core, "lead", { value: fake.lead, configurable: true });
    (pc as unknown as { leadUnsub: unknown }).leadUnsub = (fake.lead.onChange as any)(() => queueMicrotask(() => (pc as any).checkLeadAdvert()));
  }
  const bus = (pc as unknown as { bus: MessageBus }).bus;
  await new Promise((r) => setTimeout(r, 100));
  let adverts = 0;
  pc.onWorkStatusChange(() => { adverts++; });
  const publish = (m: Record<string, unknown>) => bus.publish({ id: "m", timestamp: 0, ...m } as any, "control");
  const running = (...ids: string[]) =>
    publish({
      type: "session:updated",
      sessions: ids.map((id) => ({ id, name: id, createdAt: 1, lastUsedAt: 1, archived: false, running: true })),
    });
  return { pc, fake, publish, running, adverts: () => adverts };
}

describe("ProjectCore with a lead", () => {
  test("hidden sessions leave the advert getters", async () => {
    const { pc, publish, running } = await startCore(true);
    running("s1", "w1", "L");
    publish({ type: "notification:push", notificationType: "question", sessionId: "w1", message: "?" });
    expect(Object.keys(pc.sessionWorkStatuses)).toEqual(["s1"]);
    expect(pc.workRunningCount).toBe(1);
    // The unfiltered map is what the branch-switch guard reads: a working lead worker still blocks it.
    expect(Object.keys(pc.mainSessionWorkStatuses).sort()).toEqual(["L", "s1", "w1"]);
    expect(pc.workStatus).not.toBe("attention");
    expect(pc.sessionAttention.w1).toBeUndefined();
  });

  test("a waiting lead raises the project status", async () => {
    const { pc, fake } = await startCore(true);
    fake.state.advert = { open: true, status: "running", tasks: 1, drafts: 0, unfinished: 1, needsYou: 1, needsYouItems: [] };
    expect(pc.workStatus).toBe("attention");
    expect(pc.leadAdvert).toEqual(fake.state.advert);
  });

  test("a lead change re-advertises once", async () => {
    const { fake, adverts } = await startCore(true);
    const before = adverts();
    fake.state.advert = { open: true, status: "running", tasks: 1, drafts: 0, unfinished: 1, needsYou: 1, needsYouItems: [] };
    fake.fire();
    fake.fire();
    await new Promise((r) => setTimeout(r, 20));
    expect(adverts() - before).toBe(1);
  });
});

describe("ProjectCore with the lead off", () => {
  test("the getters match the reduction", async () => {
    const { pc, running } = await startCore(false);
    expect((pc as any).core.lead).toBeNull();
    running("s1", "w1");
    expect(pc.leadAdvert).toBeUndefined();
    expect(Object.keys(pc.sessionWorkStatuses).sort()).toEqual(["s1", "w1"]);
    expect(pc.workRunningCount).toBe(2);
    expect(pc.workStatus).toBe((pc as any)._work.status);
  });
});
