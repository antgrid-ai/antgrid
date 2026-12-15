import { afterEach, expect, test } from "bun:test";
import { execFileSync } from "node:child_process";
import { setTimeout as sleep } from "node:timers/promises";
import { makeRig, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const OPTIONS = [
  { optionId: "once", label: "Once", kind: "allow_once" as const },
  { optionId: "no", label: "No", kind: "reject" as const },
];
const ask = (permissionId: string, command: string) =>
  rig.svc.onWorkerPermissionRequest(rig.svc.state().workers[0]!.sessionId, {
    permissionId, title: "Run it", command, commandExact: true, commandShell: "posix", options: OPTIONS,
  });
const leadLines = () => rig.injected.filter((l) => l.kind === "lead-event" && /agent on task|allowed/i.test(l.text));
const ctxOf = () => (rig.svc as unknown as { ctx: { mutate<T>(fn: (d: any) => T): Promise<T> } }).ctx;

test("an all-routine chain is allowed, described in a safeguard, and queues nothing for the Lead", async () => {
  rig = makeRig();
  await working(rig);
  await sleep(30);
  const before = rig.injected.length;
  expect(ask("p1", "git status && git log")).toBe("auto_allowed");
  await sleep(30);
  const task = rig.svc.state().tasks[0]!;
  const sg = task.safeguards.at(-1)!;
  expect(sg).toMatchObject({ kind: "unallowed_prompt_held", routine: true, command: "git status && git log" });
  expect(sg.description).toStartWith("Allowed (chain: ");
  expect(rig.injected.slice(before).filter((l) => l.kind === "lead-event")).toEqual([]);
  expect(leadLines()).toEqual([]);
});

test("a chain with a commit looks the hooks folder up in the worker's copy", async () => {
  rig = makeRig();
  await working(rig);
  const copy = rig.svc.state().workers[0]!.profile.checkoutPath;
  expect(ask("p1", "git status && git commit -m 'x'")).toBe("auto_allowed");

  execFileSync("git", ["config", "core.hooksPath", "hooks"], { cwd: copy });
  expect(ask("p2", "git status && git commit -m 'x'")).toBe("held");
});

test("a once-approved part of an allowed chain is spent by the chain", async () => {
  rig = makeRig();
  await working(rig);
  await ctxOf().mutate((d) => {
    d.tasks[0].approvedCommands.push({ command: "make lint", approvalId: "a1", at: 1, once: true });
  });
  expect(ask("p1", "make lint; git status")).toBe("auto_allowed");
  await sleep(30);
  expect(rig.svc.state().tasks[0]!.approvedCommands.some((a) => a.command === "make lint")).toBe(false);
  expect(ask("p2", "make lint; git status")).toBe("held");
});
