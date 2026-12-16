import { afterEach, expect, test } from "bun:test";
import { setTimeout as sleep } from "node:timers/promises";
import type { WorkerPermissionInfo } from "../../src/lead/contracts";
import { LOCAL, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const OPTIONS = [
  { optionId: "once", label: "Once", kind: "allow_once" as const },
  { optionId: "no", label: "No", kind: "reject" as const },
];
const ask = (leadId: string, permissionId: string, command = "git log", options: WorkerPermissionInfo["options"] = OPTIONS) =>
  rig.svc.onLeadPermissionRequest(leadId, { permissionId, title: "Run it", command, options });
const open = () => rig.svc.state().approvals.filter((a) => a.state === "open");
const answer = (approvalId: string, decision: string) =>
  rig.svc.request({ kind: "answer_approval", approvalId, decision } as never, LOCAL);

test("the Lead's own request opens a taskless lead_prompt card and waits for the user", async () => {
  const answered: unknown[] = [];
  rig = makeRig({ answerPermission: (...a) => void answered.push(a) });
  const id = await openLeadRow(rig);
  ask(id, "p1");
  await sleep(30);
  expect(open()).toHaveLength(1);
  expect(open()[0]).toMatchObject({ kind: "lead_prompt", taskId: null, workerId: id, command: "git log", hard: false });
  expect(rig.svc.state().needsYou.filter((n) => n.resolvedAt === undefined)).toMatchObject([
    { kind: "approval", taskId: null, workerId: id },
  ]);
  expect(answered).toEqual([]);
});

test("allowing once answers the Lead's allow_once option and denying its reject", async () => {
  const answered: Array<[string, string, string]> = [];
  rig = makeRig({ answerPermission: (s, p, o) => void answered.push([s, p, o]) });
  const id = await openLeadRow(rig);
  ask(id, "p1");
  ask(id, "p2");
  await sleep(30);
  const [first, second] = open();
  await answer(first!.id, "approve_once");
  await answer(second!.id, "deny");
  expect(answered).toEqual([[id, "p1", "once"], [id, "p2", "no"]]);
  expect(open()).toHaveLength(0);
});

test("a request without an allow-once option is rejected at once and opens no card", async () => {
  const answered: Array<[string, string]> = [];
  rig = makeRig({ answerPermission: (_s, p, o) => void answered.push([p, o]) });
  const id = await openLeadRow(rig);
  ask(id, "p1", "git log", [
    { optionId: "always", label: "Always", kind: "allow_always" as const },
    { optionId: "no", label: "No", kind: "reject" as const },
  ]);
  await sleep(30);
  expect(answered).toEqual([["p1", "no"]]);
  expect(open()).toHaveLength(0);
});

test("a request from a session that is not the current Lead is ignored", async () => {
  const answered: unknown[] = [];
  rig = makeRig({ answerPermission: (...a) => void answered.push(a) });
  await openLeadRow(rig);
  ask("someone-else", "p1");
  await sleep(30);
  expect(open()).toHaveLength(0);
  expect(answered).toEqual([]);
});

test("the agent retracting its request withdraws the card", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  ask(id, "p1");
  await sleep(30);
  rig.svc.onWorkerRequestRetracted(id, "p1");
  await sleep(30);
  expect(open()).toHaveLength(0);
  expect(rig.svc.state().approvals[0]!.state).toBe("withdrawn");
  expect(rig.svc.state().needsYou.filter((n) => n.resolvedAt === undefined)).toHaveLength(0);
});

test("the Lead exiting withdraws its open cards, and an answer afterwards says it was answered", async () => {
  const answered: unknown[] = [];
  rig = makeRig({ answerPermission: (...a) => void answered.push(a) });
  const id = await openLeadRow(rig);
  ask(id, "p1");
  await sleep(30);
  const approvalId = open()[0]!.id;
  rig.svc.onLeadExited({ exitCode: 1 });
  await sleep(50);
  expect(open()).toHaveLength(0);
  await expect(answer(approvalId, "approve_once")).rejects.toMatchObject({ code: "ALREADY_ANSWERED" });
  expect(answered).toEqual([]);
});

test("restarting the Lead withdraws cards left by its earlier run", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  ask(id, "p1");
  await sleep(30);
  rig.svc.onLeadExited({ exitCode: 1 });
  await sleep(50);
  ask(id, "p2");
  await sleep(30);
  expect(open()).toHaveLength(1);
  await rig.svc.request({ kind: "restart_lead" } as never, LOCAL);
  await sleep(30);
  expect(open()).toHaveLength(0);
});

test("pausing and resuming a running Lead keeps the card it is waiting on", async () => {
  const answered: unknown[] = [];
  rig = makeRig({ answerPermission: (...a) => void answered.push(a) });
  const id = await openLeadRow(rig);
  ask(id, "p1");
  await sleep(30);
  await rig.svc.request({ kind: "pause_lead" } as never, LOCAL);
  await rig.svc.request({ kind: "resume_lead" } as never, LOCAL);
  await sleep(30);
  expect(open()).toHaveLength(1);
  await answer(open()[0]!.id, "approve_once");
  expect(answered).toHaveLength(1);
});

test("closing the Lead withdraws its open cards", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  ask(id, "p1");
  await sleep(30);
  expect(open()).toHaveLength(1);
  await rig.svc.request({ kind: "close" } as never, LOCAL);
  await sleep(30);
  expect(open()).toHaveLength(0);
  expect(rig.svc.state().needsYou.filter((n) => n.resolvedAt === undefined && n.kind === "approval")).toEqual([]);
});

test("the Lead cannot describe its own request", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  ask(id, "p1");
  await sleep(30);
  const r = await rig.call(id, "describe_approval", { approvalId: open()[0]!.id, question: "Is this fine?" });
  expect(r.ok).toBe(false);
  expect(open()[0]!.question).toBeUndefined();
});

test("a taskless card is counted in the advert and does not hold any task", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  ask(id, "p1");
  await sleep(30);
  const advert = rig.svc.advert();
  expect(advert?.needsYou).toBe(1);
  expect(advert?.needsYouItems[0]).toMatchObject({ taskId: null, question: "The lead wants to run a command." });
});
