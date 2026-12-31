import { afterEach, expect, spyOn, test } from "bun:test";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import type { LeadStoreState } from "../../src/lead/contracts";
import { leadStorePath } from "../../src/lead/store";
import { bootCore, createMessage, type CoreRig, type FakeChat, type SeedRow } from "./core-rig";
import { LOCAL } from "./support";
import { goal, store, task } from "./wire-fixtures";

let rig: CoreRig | null = null;
afterEach(async () => {
  await rig?.cleanup();
  rig = null;
});

const LEAD: SeedRow = { id: "l1", role: "lead" };
const MINE: SeedRow = { id: "u1", agentSessionId: "c1" };
const HANDED_OVER: SeedRow = { ...MINE, leadTaskId: "t1", leadHandedOver: true };
const openLead = (s: LeadStoreState): void => { s.lead = { ...store().lead!, sessionId: "l1" }; };

const profileOf = (chat: FakeChat): string | undefined => chat.augment().env.ANTGRID_MCP_PROFILE;
const turn = (chat: FakeChat, type: "agent:turn-start" | "agent:turn-end", turnId: string, stopReason = "end_turn"): void =>
  chat.send(createMessage(type, { sessionId: "u1", turnId, ...(type === "agent:turn-end" ? { stopReason } : {}) } as never));

test("a session is taken when its own reply ends, runs as an agent, and runs as the user's again once it is taken back", async () => {
  rig = await bootCore({
    projectCore: true,
    rows: [LEAD, MINE],
    seedStore: (s) => {
      openLead(s);
      s.tasks.push(task({
        id: "t1", goals: [goal()],
        handOver: {
          sessionId: "u1", name: "u1", tool: "claude-code", step: "planned", since: 1,
          instruction: "Finish it.", failed: { code: "HAND_OVER_FAILED", message: "It did not start." },
        },
      }));
    },
  });
  const { chats, waitFor } = rig;
  const lead = rig.core.lead!;
  const step = () => lead.state().tasks[0]!.handOver!.step;
  await lead.start();
  const own = await rig.startChat("u1");
  expect([own.worker, profileOf(own)]).toEqual([undefined, undefined]);

  turn(own, "agent:turn-start", "a");
  await lead.request({ kind: "hand_over_now", taskId: "t1" }, LOCAL);
  // One more write, so an attempt the request began would have shown by now.
  await lead.request({ kind: "set_quiet_pushes", kinds: [] }, LOCAL);
  expect(step()).toBe("waiting");
  expect(chats.get("u1")).toBe(own);

  const edges = spyOn(lead, "deliveryEdges");
  turn(own, "agent:turn-end", "a");
  expect(edges.mock.calls.flatMap(([released]) => released)).toContain("u1");
  await waitFor(() => step() === "running", "the session to be taken over");
  const agent = chats.get("u1")!;
  expect(agent).not.toBe(own);
  expect(agent.worker?.checkoutPath).toBe(rig.folder);
  expect(profileOf(agent)).toBe("lead-worker");
  await waitFor(() => agent.prompts.length === 1, "the first message");

  expect(await lead.request({ kind: "take_back", sessionId: "u1" }, LOCAL)).toEqual({ restarted: true });
  const again = chats.get("u1")!;
  expect(again).not.toBe(agent);
  expect([again.worker, profileOf(again)]).toEqual([undefined, undefined]);
  expect(again.prompts).toEqual([]);
});

test("what the user's session said before the hand over is not a report on the task", async () => {
  const active = goal({ state: "active" });
  rig = await bootCore({
    rows: [LEAD, HANDED_OVER],
    seedStore: (s) => {
      openLead(s);
      s.tasks[0]!.goals = [active as never];
      s.workers[0]!.startedAt = 2000;
    },
  });
  const lead = rig.core.lead!;
  await lead.start();
  const chat = rig.chats.get("u1")!;
  const said = (text: string, timestamp: number) => ({
    ...createMessage("agent:item-added", { sessionId: "u1", turnId: "x", itemId: text, item: { itemId: text, kind: "message", role: "assistant", text } }), timestamp,
  });
  const secret = lead.mintToolSecret("l1", rig.manager().hookRunId("l1")!);
  const cite = (citation: string) =>
    lead.tool({ terminalId: "l1", secret }, "mark_goal_done", { goalId: active.id, summary: "Fixed", citation });

  chat.snapshot = [said("Tests pass at commit abc123.", 1000)];
  turn(chat, "agent:turn-start", "a");
  turn(chat, "agent:turn-end", "a", "cancelled");
  await rig.waitFor(() => lead.state().workers[0]!.lastReportAt !== undefined, "the first turn to be recorded");
  const first = lead.state().workers[0]!.lastReportAt;
  expect(await cite("Tests pass at commit abc123.")).toMatchObject({ ok: false });

  chat.snapshot.push(said("Tests pass at commit def456.", 3000));
  turn(chat, "agent:turn-start", "b");
  turn(chat, "agent:turn-end", "b");
  await rig.waitFor(() => lead.state().workers[0]!.lastReportAt !== first, "the second turn to be recorded");
  expect(await cite("Tests pass at commit abc123.")).toMatchObject({ ok: false, error: { code: "CITATION_NOT_FOUND" } });
  expect(await cite("Tests pass at commit def456.")).toMatchObject({ ok: true });
});

test("with the lead off the user's sessions are theirs again, and agents the lead made stay contained", async () => {
  rig = await bootCore({ env: { ANTGRID_LEAD: "0" }, rows: [HANDED_OVER, { id: "w1", leadTaskId: "t2" }] });
  const rows: Record<string, unknown>[] = JSON.parse(
    readFileSync(join(process.env.ANTGRID_DIR!, "agents", rig.core.projectId, "sessions.json"), "utf8"),
  ).sessions;
  for (const row of [rig.manager().get("u1")!, rows.find((r) => r.id === "u1")!] as Record<string, unknown>[]) {
    expect([row.leadTaskId, row.leadHandedOver, row.agentSessionId]).toEqual([undefined, undefined, "c1"]);
  }
  expect(rig.manager().get("w1")!.leadTaskId).toBe("t2");
  const own = await rig.startChat("u1");
  expect([own.worker, profileOf(own)]).toEqual([undefined, undefined]);
  expect(() => rig!.manager().start("w1")).toThrow(expect.objectContaining({ code: "LEAD_WORKER_GATED" }));
});

test("while the lead's data cannot be read a handed-over session stays contained and says why", async () => {
  rig = await bootCore({
    rows: [HANDED_OVER, { id: "w1", leadTaskId: "t2" }],
    seedFiles: (abDir, projectId) => { writeFileSync(leadStorePath(abDir, projectId), "{ not json"); },
  });
  await rig.core.lead!.start();
  expect(() => rig!.manager().start("u1")).toThrow(expect.objectContaining({ code: "LEAD_STORE_UNREADABLE" }));
  expect(() => rig!.manager().start("w1")).toThrow(expect.objectContaining({ code: "LEAD_WORKER_GATED" }));
  expect(rig.manager().get("u1")).toMatchObject({ leadTaskId: "t1", leadHandedOver: true });
});
