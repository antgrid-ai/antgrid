import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { buildAgentCatalog } from "../../src/agent-catalog";
import { leadEnabled } from "../../src/lead/enabled";
import { bootCore, createMessage, type CoreRig } from "./core-rig";

let rig: CoreRig | null = null;
afterEach(async () => {
  await rig?.cleanup();
  rig = null;
});

describe("the lead flag", () => {
  test("leadEnabled is false only for ANTGRID_LEAD=0", () => {
    expect(leadEnabled({ ANTGRID_LEAD: "0" })).toBe(false);
    for (const v of [undefined, "", "1", "true", "no", "0 "]) expect(leadEnabled({ ANTGRID_LEAD: v })).toBe(true);
    expect(leadEnabled({})).toBe(true);
  });

  test("with ANTGRID_LEAD=0 no LeadService is built and lead.json is never read", async () => {
    rig = await bootCore({
      env: { ANTGRID_LEAD: "0" },
      seedFiles: (abDir, projectId) => {
        const dir = join(abDir, "agents", projectId);
        mkdirSync(dir, { recursive: true });
        writeFileSync(join(dir, "handler-session-x.json"), "{}");
      },
    });
    expect(rig.core.lead).toBeNull();
    expect(rig.core.leadKeepsWarm()).toBe(false);
    const abDir = process.env.ANTGRID_DIR!;
    expect(existsSync(join(abDir, "agents", rig.core.projectId, "lead.json"))).toBe(false);
    // No service means no sweep: the Handler's leftovers stay until the Lead is turned back on.
    expect(existsSync(join(abDir, "agents", rig.core.projectId, "handler-session-x.json"))).toBe(true);
  });

  test("with ANTGRID_LEAD=0 no push planner exists and nothing is pushed", async () => {
    const pushes: unknown[] = [];
    rig = await bootCore({ env: { ANTGRID_LEAD: "0" }, leadPushSend: (c) => pushes.push(c) });
    expect(rig.core.lead).toBeNull();
    expect(pushes).toEqual([]);
  });

  test("by default a LeadService is built", async () => {
    rig = await bootCore({ env: {} });
    expect(rig.core.lead).not.toBeNull();
    expect(rig.core.lead!.projectId).toBe(rig.core.projectId);
  });

  test("with ANTGRID_LEAD=0 every lead:request answers LEAD_DISABLED", async () => {
    rig = await bootCore({ env: { ANTGRID_LEAD: "0" } });
    rig.dispatch(createMessage("lead:request", { requestId: "r1", action: { kind: "open", tool: "claude-code" } } as never));
    await rig.waitFor(() => rig!.sent.some((m) => m.type === "lead:result"), "a lead:result");
    const reply = rig.sent.find((m) => m.type === "lead:result");
    expect(reply).toMatchObject({ requestId: "r1", ok: false, error: { code: "LEAD_DISABLED" } });
  });

  test("with ANTGRID_LEAD=0 /lead/tool answers 503 INTERNAL", async () => {
    rig = await bootCore({ env: { ANTGRID_LEAD: "0" }, rows: [{ id: "p1" }] });
    const port = await apiPortOf(rig, "p1");
    const resp = await fetch(`http://127.0.0.1:${port}/lead/tool?terminalId=x`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ secret: "s", name: "say", args: {} }),
    });
    expect(resp.status).toBe(503);
    expect(await resp.json()).toMatchObject({ error: { code: "INTERNAL" } });
  });

  test("with ANTGRID_LEAD=0 leadCapable is false for every tool", () => {
    const catalog = buildAgentCatalog(undefined, { leadOn: false });
    expect(catalog.every((d) => d.leadCapable === false)).toBe(true);
    expect(catalog.every((d) => d.leadUnavailable !== undefined)).toBe(true);
    const on = buildAgentCatalog(undefined, { leadOn: true });
    expect(on.find((d) => d.tool === "claude-code")).toMatchObject({ leadCapable: true });
    expect(on.find((d) => d.tool === "claude-code")?.leadUnavailable).toBeUndefined();
  });

  test("with ANTGRID_LEAD=0 a lead-owned row is still refused as a bus target", async () => {
    rig = await bootCore({ env: { ANTGRID_LEAD: "0" }, rows: [{ id: "w1", leadTaskId: "t1" }, { id: "l1", role: "lead" }] });
    expect(rig.core.startSession("w1")).toBe(false);
    expect(await rig.core.startSessionForBus("w1")).toEqual({ ok: false, code: "SESSION_NOT_BUS_ELIGIBLE" });
    expect(await rig.core.startSessionForBus("l1")).toEqual({ ok: false, code: "SESSION_NOT_BUS_ELIGIBLE" });
  });
});

/** The core's loopback API port, read from the env it hands to a chat spawn. */
async function apiPortOf(r: CoreRig, id: string): Promise<string> {
  const chat = await r.startChat(id);
  return chat.augment().env.ANTGRID_API_PORT!;
}
