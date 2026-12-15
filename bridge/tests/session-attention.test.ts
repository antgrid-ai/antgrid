// What a blocked session is waiting on, carried on the advert beside
// sessionStatuses. The text rides frames the pure work-status reduction ignores,
// so it lives in ProjectCore and must re-advertise on its own.
import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { ProjectCore } from "../src/project-core";
import type { MessageBus } from "../src/message-bus";
import { HostServer } from "../src/host-server";
import { createHostPolicyFixture } from "./host-policy-fixture";

const cleanup: Array<() => void | Promise<unknown>> = [];
afterEach(async () => { for (const fn of cleanup.splice(0).reverse()) try { await fn(); } catch {} });

async function startCore() {
  const folder = mkdtempSync(join(tmpdir(), "antgrid-attention-"));
  cleanup.push(() => rmSync(folder, { recursive: true, force: true }));
  writeFileSync(join(folder, "antgrid.yaml"), "");
  const pc = new ProjectCore({
    folder, mode: "local",
    identity: { deviceId: randomUUID(), deviceName: "local", createdAt: new Date().toISOString() },
  });
  cleanup.push(() => pc.shutdown());
  await pc.start();
  const bus = (pc as unknown as { bus: MessageBus }).bus;
  // The real session manager answers a status change by re-emitting its own
  // (empty) list, which would prune the synthetic running session mid-test.
  (pc as unknown as { core: { refreshSessionWork(): void } }).core.refreshSessionWork = () => {};
  await new Promise((r) => setTimeout(r, 100));
  let adverts = 0;
  pc.onWorkStatusChange(() => { adverts++; });
  const publish = (m: Record<string, unknown>) => bus.publish({ id: "m", timestamp: 0, ...m } as any, "control");
  publish({
    type: "session:updated",
    sessions: [{ id: "s1", name: "s1", createdAt: 1, lastUsedAt: 1, archived: false, running: true }],
  });
  const notify = (notificationType: string, message?: string) =>
    publish({ type: "notification:push", notificationType, sessionId: "s1", message });
  return { pc, publish, notify, adverts: () => adverts };
}

describe("sessionAttention", () => {
  test("is empty, not absent, when nothing is blocked", async () => {
    const { pc } = await startCore();
    expect(pc.sessionAttention).toEqual({});
  });

  test("records the notification text with a since stamp", async () => {
    const { pc, notify } = await startCore();
    notify("permission_request", "Allow  Bash\n to run ls?");
    const a = pc.sessionAttention.s1;
    expect(a.message).toBe("Allow Bash to run ls?");
    expect(a.since).toBeGreaterThan(0);
  });

  test("caps the text at 280 characters", async () => {
    const { pc, notify } = await startCore();
    notify("permission_request", "x".repeat(500));
    expect(pc.sessionAttention.s1.message).toHaveLength(280);
  });

  test("a second notification with new text re-advertises with the new message", async () => {
    const { pc, notify, adverts } = await startCore();
    notify("permission_request", "first");
    const before = adverts();
    notify("permission_request", "second");
    expect(pc.sessionAttention.s1.message).toBe("second");
    expect(adverts()).toBeGreaterThan(before);
  });

  test("since is stable across repeated notifications", async () => {
    const { pc, notify } = await startCore();
    notify("permission_request", "first");
    const since = pc.sessionAttention.s1.since;
    await new Promise((r) => setTimeout(r, 10));
    notify("permission_request", "second");
    expect(pc.sessionAttention.s1.since).toBe(since);
  });

  test("a permission request frame supplies the text when no notification does", async () => {
    const { pc, publish } = await startCore();
    publish({
      type: "agent:permission-request", sessionId: "s1", permissionId: "p1",
      title: "Run rm -rf build", options: [],
    });
    expect(pc.sessionAttention.s1.message).toBe("Run rm -rf build");
  });

  test("a permission request's detail joins its title, flattened to one line", async () => {
    const { pc, publish } = await startCore();
    publish({
      type: "agent:permission-request", sessionId: "s1", permissionId: "p1",
      title: "Run command?", detail: "cd site\nrm -rf build", options: [],
    });
    expect(pc.sessionAttention.s1.message).toBe("Run command?: cd site rm -rf build");
  });

  test("the entry goes away when the session returns to working or done", async () => {
    const { pc, publish, notify } = await startCore();
    notify("permission_request", "Allow?");
    expect(pc.sessionAttention.s1).toBeDefined();
    publish({ type: "agent:turn-start", sessionId: "s1", turnId: "t1" });
    expect(pc.sessionAttention).toEqual({});
    notify("permission_request", "Allow again?");
    expect(pc.sessionAttention.s1.message).toBe("Allow again?");
    notify("task_complete");
    publish({ type: "agent:turn-end", sessionId: "s1", turnId: "t1", stopReason: "end_turn" });
    expect(pc.sessionAttention).toEqual({});
  });

  test("text recorded for a session that never blocks does not leak into a later block", async () => {
    const { pc, publish, notify } = await startCore();
    notify("task_complete", "all done");
    expect(pc.sessionAttention).toEqual({});
    publish({ type: "agent:turn-start", sessionId: "s1", turnId: "t1" });
    notify("permission_request");
    expect(pc.sessionAttention.s1.message).toBeUndefined();
  });
});

describe("advert", () => {
  let abDir: string;
  let prev: string | undefined;
  let host: HostServer | null = null;
  beforeEach(() => {
    prev = process.env.ANTGRID_DIR;
    abDir = mkdtempSync(join(tmpdir(), "antgrid-attention-host-"));
    process.env.ANTGRID_DIR = abDir;
    host = createHostPolicyFixture({});
  });
  afterEach(async () => {
    await host?.shutdown();
    host = null;
    if (prev === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prev;
    rmSync(abDir, { recursive: true, force: true });
  });

  test("agent:projects carries sessionAttention for a warm core and omits it for a cold one", async () => {
    const h = host as any;
    await host!.handleRemoteAccessVerb({ id: "t", type: "mobile-access:set", enabled: true });
    h.seenProjects.set("warm", { path: "/w", label: "w" });
    h.seenProjects.set("cold", { path: "/c", label: "c" });
    h.cores.set("warm", {
      path: "/w", mode: "local",
      core: {
        shutdown: async () => {}, isRelayRegistered: () => true, workStatus: "attention", workRunningCount: 1,
        sessionWorkStatuses: { s1: "attention" },
        sessionAttention: { s1: { since: 7, message: "Allow?" } },
      },
    });
    const adverts = host!.buildProjectsAdvertisement();
    expect(adverts.find((p) => p.projectId === "warm")!.sessionAttention).toEqual({ s1: { since: 7, message: "Allow?" } });
    expect(adverts.find((p) => p.projectId === "cold")!.sessionAttention).toBeUndefined();
  });
});
