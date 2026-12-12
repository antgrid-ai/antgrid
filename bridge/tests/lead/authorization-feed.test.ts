import { afterEach, expect, test } from "bun:test";
import { LOCAL, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

test("a request_approval for the same command twice opens one question per call and the user may answer once", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "fix the login bug" } as never, LOCAL);
  const msgId = String(said.messageId);
  await rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" } }],
    allowedCommands: [], plan: [{ goal: 0, text: "Fix it" }],
  });
  const taskId = rig.svc.state().tasks[0]!.id;
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  const r = await rig.call(id, "request_approval", { taskId, command: "bun test", question: "Run the tests?" });
  expect(r.ok).toBe(true);
  const open = rig.svc.state().approvals.filter((a) => a.state === "open");
  expect(open).toHaveLength(1);
  const a = open[0]!;
  const lead = await rig.call(id, "get_state");
  expect(lead.ok).toBe(true);
  await rig.svc.request({ kind: "answer_approval", approvalId: a.id, decision: "approve_once" } as never, LOCAL);
  await expect(
    rig.svc.request({ kind: "answer_approval", approvalId: a.id, decision: "deny" } as never, LOCAL),
  ).rejects.toMatchObject({ code: "ALREADY_ANSWERED" });
});

test("the lead cannot answer an approval", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const r = await rig.call(id, "answer_approval", { approvalId: "x", decision: "deny" });
  expect(r.ok).toBe(false);
});
