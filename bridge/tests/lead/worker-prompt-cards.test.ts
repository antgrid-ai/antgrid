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
    permissionId, title: "Run it", command, options: OPTIONS,
  });
const answer = (approvalId: string, decision: string) =>
  rig.svc.request({ kind: "answer_approval", approvalId, decision } as never, LOCAL);

test("every worker prompt reaches the user as an open card, unjudged", async () => {
  const answered: Array<[string, string]> = [];
  rig = makeRig({ answerPermission: (_w, permissionId, optionId) => void answered.push([permissionId, optionId]) });
  await working(rig);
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

test("a deny passes the user's reason to the agent; an allow never carries one", async () => {
  const answered: Array<[string, string, string | undefined]> = [];
  rig = makeRig({ answerPermission: (_w, permissionId, optionId, note) => void answered.push([permissionId, optionId, note]) });
  await working(rig);
  ask("p1", "git push");
  ask("p2", "make lint");
  ask("p3", "make test");
  await sleep(30);
  const [first, second, third] = rig.svc.state().approvals.filter((a) => a.state === "open");
  await rig.svc.request({ kind: "answer_approval", approvalId: first!.id, decision: "deny", note: " open a pull request instead " } as never, LOCAL);
  await rig.svc.request({ kind: "answer_approval", approvalId: second!.id, decision: "approve_once", note: "ignored" } as never, LOCAL);
  await rig.svc.request({ kind: "answer_approval", approvalId: third!.id, decision: "deny", note: "   " } as never, LOCAL);
  expect(answered).toEqual([["p1", "no", "open a pull request instead"], ["p2", "once", undefined], ["p3", "no", undefined]]);
});

test("allowing a worker prompt once does not pre-approve the next identical one", async () => {
  rig = makeRig();
  await working(rig);
  ask("p1", "make lint");
  await sleep(30);
  await answer(rig.svc.state().approvals.find((a) => a.state === "open")!.id, "approve_once");
  expect(ask("p2", "make lint")).toBe("held");
  await sleep(30);
  expect(rig.svc.state().approvals.filter((a) => a.state === "open")).toHaveLength(1);
});
