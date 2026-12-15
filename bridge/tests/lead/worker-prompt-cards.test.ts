import { afterEach, expect, test } from "bun:test";
import { setTimeout as sleep } from "node:timers/promises";
import { LOCAL, makeRig, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const OPTIONS = [
  { optionId: "once", label: "Once", kind: "allow_once" as const },
  { optionId: "no", label: "No", kind: "reject" as const },
];
const ask = (permissionId: string, command: string) =>
  rig.svc.onWorkerPermissionRequest(rig.svc.state().workers[0]!.sessionId, {
    permissionId, title: "Run it", command, commandExact: true, options: OPTIONS,
  });
const ctxOf = () => (rig.svc as unknown as { ctx: { mutate<T>(fn: (d: any) => T): Promise<T> } }).ctx;
const answer = (approvalId: string, decision: string) =>
  rig.svc.request({ kind: "answer_approval", approvalId, decision } as never, LOCAL);

test("even a command the task allows reaches the user as an open card", async () => {
  const answered: Array<[string, string]> = [];
  rig = makeRig({ answerPermission: (_w, permissionId, optionId) => void answered.push([permissionId, optionId]) });
  await working(rig);
  await ctxOf().mutate((d) => {
    d.tasks[0].allowedCommands.push({ command: "git status", sourceMessageId: "m1", at: 1 });
  });
  expect(ask("p1", "git status")).toBe("held");
  await sleep(30);
  expect(answered).toEqual([]);
  expect(rig.svc.state().approvals.filter((a) => a.state === "open")).toHaveLength(1);
});

test("allowing once answers the agent's own allow_once option; denying answers its reject", async () => {
  const answered: Array<[string, string]> = [];
  rig = makeRig({ answerPermission: (_w, permissionId, optionId) => void answered.push([permissionId, optionId]) });
  await working(rig);
  ask("p1", "make lint");
  ask("p2", "make lint");
  await sleep(30);
  const [first, second] = rig.svc.state().approvals.filter((a) => a.state === "open");
  await answer(first!.id, "approve_once");
  await answer(second!.id, "deny");
  expect(answered).toEqual([["p1", "once"], ["p2", "no"]]);
});

test("approving a worker prompt for the task is refused and changes nothing", async () => {
  rig = makeRig();
  await working(rig);
  ask("p1", "make lint");
  await sleep(30);
  const card = rig.svc.state().approvals.find((a) => a.state === "open")!;
  await expect(answer(card.id, "approve_task")).rejects.toMatchObject({ code: "APPROVE_ONCE_ONLY" });
  expect(rig.svc.state().approvals.find((a) => a.id === card.id)!.state).toBe("open");
  expect(rig.svc.state().tasks[0]!.approvedCommands).toEqual([]);
});

test("allowing a worker prompt once does not pre-approve the next identical one", async () => {
  rig = makeRig();
  await working(rig);
  ask("p1", "make lint");
  await sleep(30);
  await answer(rig.svc.state().approvals.find((a) => a.state === "open")!.id, "approve_once");
  expect(rig.svc.state().tasks[0]!.approvedCommands).toEqual([]);
  expect(ask("p2", "make lint")).toBe("held");
  await sleep(30);
  expect(rig.svc.state().approvals.filter((a) => a.state === "open")).toHaveLength(1);
});
