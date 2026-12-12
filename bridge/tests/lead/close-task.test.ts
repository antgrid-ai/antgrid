import { afterEach, expect, test } from "bun:test";
import { LOCAL, git, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

test("closing a task that is still running is refused", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "fix the login bug" } as never, LOCAL);
  await rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [String(said.messageId)],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: String(said.messageId), proof: { kind: "report" } }],
    allowedCommands: [], plan: [{ goal: 0, text: "Fix it" }],
  });
  const taskId = rig.svc.state().tasks[0]!.id;
  await expect(rig.svc.request({ kind: "close_task", taskId } as never, LOCAL)).rejects.toMatchObject({ code: "TASK_NOT_FINISHED" });
});

test("a cancelled task's clean merged copy is removed and an unmerged one is kept", async () => {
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
  const goalId = rig.svc.state().tasks[0]!.goals[0]!.id;
  await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
  const w = rig.svc.state().workers[0]!;
  // Unmerged commit in the copy.
  const { writeFileSync } = await import("node:fs");
  const { join } = await import("node:path");
  writeFileSync(join(w.profile.checkoutPath, "b.txt"), "b\n");
  git(w.profile.checkoutPath, "add", ".");
  git(w.profile.checkoutPath, "-c", "user.email=t@e.com", "-c", "user.name=t", "commit", "-q", "-m", "work");

  const cancel = await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
  expect(cancel).toBeDefined();
  expect(rig.svc.state().tasks[0]!.state).toBe("cancelled");
  const preview = await rig.svc.closePreview(taskId);
  expect(preview.kept[0]!.reason).toBe("unmerged");
  await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
  expect(rig.removed).toHaveLength(0);
  expect(rig.svc.state().tasks.find((t) => t.id === taskId)?.closedAt).toBeDefined();
  expect(git(rig.repo, "branch", "--list", w.branch!)).toContain(w.branch!);
});
