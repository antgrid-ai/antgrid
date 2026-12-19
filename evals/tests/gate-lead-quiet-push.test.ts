import { afterEach, describe, expect, test } from "bun:test";
import { generateEphemeralKeypair } from "../../bridge/src/key-exchange";
import { createMessage } from "../../bridge/src/protocol";
import { leadRequest, openSealedPush } from "../support/lead";
import { leadRigs, openLead, say, waitState, type LeadRig } from "../support/lead-rig";
import { firstProjectStream } from "../support/stream";

/**
 * Quiet pushes: the user can mute the "done" and "agent exited" pushes of a
 * project, and no approval, question or other needs-you card can be muted (the worker-exit card keeps waiting in the app).
 */

const rigs = leadRigs("lead-quiet");
afterEach(() => rigs.teardown());

const task = (name: string) => ({
  on: `\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nDo ${name.toLowerCase()}`,
  capture: { mid: 1 },
  calls: [{
    tool: "create_task",
    args: {
      title: name, short: name, areas: [name.toLowerCase()], userMessageIds: ["${mid}"],
      goals: [{ title: `${name} done`, quote: `Do ${name.toLowerCase()}`, userMessageId: "${mid}", expects: "The report says it is done.", proof: { kind: "report" } }],
    },
  }],
  reply: "Proposed.",
});

const run = (name: string) => ({
  on: `Task "${name}" started`,
  calls: [{ tool: "start_worker", args: { taskTitle: name, tool: "claude-code", name: name.toLowerCase(), instruction: `work ${name.toLowerCase()}` } }],
  reply: "Started.",
});

const finish = (name: string) => ({
  on: `Antgrid report for task "${name}"`,
  calls: [{ tool: "mark_goal_done", args: { taskTitle: name, goalTitle: `${name} done`, summary: "Done", quoteLastReport: true } }],
  reply: "Marked done.",
});

function script(sink: string): Record<string, unknown> {
  return {
    lead: [task("Alpha"), task("Beta"), task("Gamma"), run("Alpha"), run("Beta"), run("Gamma"), finish("Alpha"), finish("Gamma")],
    worker: {
      sinkDir: sink,
      onPrompt: [
        { on: "work alpha", actions: [], reply: "Alpha is done." },
        { on: "work beta", actions: [{ ask: { command: "bun run migrate", offerAlways: false } }], reply: "Waiting." },
        { on: "work gamma", actions: [], reply: "Gamma is done." },
      ],
    },
  };
}

async function draftAndStart(r: LeadRig, name: string): Promise<string> {
  await say(r, `Do ${name.toLowerCase()}`);
  const drafted = await waitState(r, (s) => s.tasks.some((t: any) => t.title === name && t.state === "draft"));
  const taskId = drafted.tasks.find((t: any) => t.title === name).id as string;
  expect((await leadRequest(r.env.app, r.projectId, { kind: "start_task", taskId })).ok).toBe(true);
  return taskId;
}

describe("gate: lead quiet pushes", () => {
  test("muting done and exit pushes silences a finished task and never an approval, and clearing the setting brings the done push back", async () => {
    const r = await rigs.boot(script);
    const { app, projectId } = r.env;
    const keys = generateEphemeralKeypair();
    const streamId = await firstProjectStream(app, projectId, 10_000);
    app.sendOnStream(streamId, createMessage("push:register", {
      pushToken: "EVAL_LEAD_QUIET", provider: "fcm", pushPubkey: keys.publicKey.toString("base64"),
    } as never));
    app.sendOnStream(streamId, createMessage("client:focus-state", { paused: true } as never));
    await Bun.sleep(500);
    const pushes = () => r.env.relay.pushDeliveries().map((d) => openSealedPush(d, keys.privateKey));
    const waitCount = async (want: number) => {
      const deadline = Date.now() + 30_000;
      while (pushes().length < want) {
        if (Date.now() >= deadline) throw new Error(`only ${pushes().length} pushes, wanted ${want}`);
        await Bun.sleep(100);
      }
    };

    await openLead(r);
    // Only a notice the user can do without has a switch.
    const refused = await leadRequest(app, projectId, { kind: "set_quiet_pushes", kinds: ["needs_you"] });
    expect(refused.ok).toBe(false);
    expect(refused.error!.code).toBe("INVALID_ARGUMENT");
    expect((await leadRequest(app, projectId, { kind: "set_quiet_pushes", kinds: ["done", "worker_exited"] })).ok).toBe(true);
    const quiet = await waitState(r, (s) => (s.lead?.quietPushes ?? []).length === 2);
    expect(quiet.lead.quietPushes.sort()).toEqual(["done", "worker_exited"]);

    const alpha = await draftAndStart(r, "Alpha");
    await waitState(r, (s) => s.tasks.find((t: any) => t.id === alpha)?.state === "done", 60_000);
    await Bun.sleep(3_000);
    expect(pushes()).toHaveLength(0);

    const beta = await draftAndStart(r, "Beta");
    await waitState(r, (s) => s.approvals.some((a: any) => a.state === "open" && a.taskId === beta), 60_000);
    await waitCount(1);
    const [approval] = pushes();
    expect(approval!.leadEvent).toBe("needs_you");
    expect(approval!.taskId).toBe(beta);

    expect((await leadRequest(app, projectId, { kind: "set_quiet_pushes", kinds: [] })).ok).toBe(true);
    await waitState(r, (s) => (s.lead?.quietPushes ?? []).length === 0);
    const gamma = await draftAndStart(r, "Gamma");
    await waitCount(2);
    const done = pushes().find((p) => p.leadEvent === "done");
    expect(done?.taskId).toBe(gamma);
  }, 240_000);
});
