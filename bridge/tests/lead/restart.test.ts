import { afterEach, expect, test } from "bun:test";
import { LeadService } from "../../src/lead/service";
import { LOCAL, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

async function working(r: Rig) {
  const id = await openLeadRow(r);
  const said = await r.svc.request({ kind: "say", text: "fix the login bug" } as never, LOCAL);
  const msgId = String(said.messageId);
  await r.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" } }],
    allowedCommands: [], plan: [{ goal: 0, text: "Fix it" }],
  });
  const taskId = r.svc.state().tasks[0]!.id;
  await r.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  const goalId = r.svc.state().tasks[0]!.goals[0]!.id;
  await r.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
  return { id, taskId };
}

test("a restart clears claims and resumes workers that should be running", async () => {
  rig = makeRig();
  const { taskId } = await working(rig);
  const workerId = rig.svc.state().workers[0]!.sessionId;
  rig.rows.get(workerId)!.running = false;
  rig.started.length = 0;
  const again = new LeadService({
    projectId: "p", projectPath: rig.repo, abDir: rig.abDir,
    sessions: {
      get: (i) => rig.rows.get(i), list: () => [...rig.rows.values()], create: () => { throw new Error("no"); },
      start: (i) => { rig.started.push(i); }, stop: () => {}, archive: () => {}, delete: () => true,
      isRunning: () => false, isLiveRun: () => false,
    },
    worktrees: { recordFor: async (_p, c) => rig.records.get(c), remove: async () => {} },
    delivery: { busDeliverable: () => true }, inject: () => "submitted" as never, answerPermission: () => {},
    leadToolStatus: () => "ok",
  });
  await again.start();
  expect(again.state().tasks.find((t) => t.id === taskId)!.busy).toBeUndefined();
  expect(rig.started).toContain(workerId);
  again.dispose();
});
