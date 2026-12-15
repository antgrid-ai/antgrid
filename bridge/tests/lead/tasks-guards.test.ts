import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { assignSlots } from "../../src/lead/commands/tasks";
import { draftDigest } from "../../src/lead/draft-digest";
import type { LeadCtx } from "../../src/lead/service";
import { LOCAL, draftTask, git, makeRig, openLeadRow, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = (r: Rig) => (r.svc as unknown as { ctx: LeadCtx }).ctx;
const code = (r: { ok: boolean; error?: unknown }): string | undefined => (r.ok ? undefined : (r.error as { code: string }).code);

async function say(text = "please fix the login bug"): Promise<string> {
  return String((await rig.svc.request({ kind: "say", text } as never, LOCAL)).messageId);
}

const research = (msgId: string, over: Record<string, unknown> = {}) => ({
  title: "Look at login", short: "Login", areas: ["auth"], userMessageIds: [msgId], research: true,
  goals: [{ title: "Report", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" } }],
  allowedCommands: [],
  ...over,
});

describe("a research task", () => {
  test("is refused when any goal would merge or any command is allowed", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say();
    const merging = await rig.call(id, "create_task", research(m, {
      goals: [
        { title: "Report", quote: "fix the login bug", userMessageId: m, proof: { kind: "report" } },
        { title: "Land it", quote: "fix the login bug", userMessageId: m, proof: { kind: "merge" } },
      ],
    }));
    expect(code(merging)).toBe("INVALID_ARGUMENT");
    expect(JSON.stringify(merging)).toContain("reading and reporting");
    const running = await rig.call(id, "create_task", research(m, { allowedCommands: [{ command: "bun test", userMessageId: m }] }));
    expect(code(running)).toBe("INVALID_ARGUMENT");
    expect(rig.svc.state().tasks).toHaveLength(0);
  });

  test("gets no integration record and cannot be integrated", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say();
    expect((await rig.call(id, "create_task", research(m))).ok).toBe(true);
    await until(() => rig.svc.state().tasks[0]!.state === "working", "the research task to start");
    const t = rig.svc.state().tasks[0]!;
    expect(t.research).toBe(true);
    expect(t.integration).toBeUndefined();
    const r = await rig.call(id, "integrate", { taskId: t.id, workerId: "w1" });
    expect(code(r)).toBe("RESEARCH_TASK");
  });
});

test("a research task reads the branch the user named for it", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  git(rig.repo, "checkout", "-q", "-b", "feature-x");
  writeFileSync(join(rig.repo, "only-on-feature.txt"), "x");
  git(rig.repo, "add", ".");
  git(rig.repo, "commit", "-q", "-m", "feature");
  git(rig.repo, "checkout", "-q", "-");
  const m = await say("look at the login code on feature-x and report");
  const made = await rig.call(id, "create_task", research(m, {
    goals: [{ title: "Report", quote: "look at the login code", userMessageId: m, proof: { kind: "report" } }],
    base: { branch: "feature-x", quote: "on feature-x", userMessageId: m },
  }));
  expect(made.ok).toBe(true);
  await until(() => rig.svc.state().tasks[0]!.state === "working", "the research task to start");
  const t = rig.svc.state().tasks[0]!;
  const started = await rig.call(id, "start_worker", { taskId: t.id, goalIds: [t.goals[0]!.id], tool: "claude-code", name: "Reader", instruction: "Read and report." });
  expect(started.ok).toBe(true);
  const w = rig.svc.state().workers.find((x) => x.taskId === t.id)!;
  expect(existsSync(join(w.profile.checkoutPath, "only-on-feature.txt"))).toBe(true);
});

describe("start_task with a digest", () => {
  test("is refused once the draft changed, and starts when the digest still matches", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    const seen = draftDigest(rig.svc.state().tasks.find((t) => t.id === taskId)!);
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((t) => t.id === taskId)!.title = "Something else entirely";
    });
    await expect(rig.svc.request({ kind: "start_task", taskId, digest: seen } as never, LOCAL)).rejects.toMatchObject({
      code: "DRAFT_CHANGED",
      message: "This changed since you looked. Review it again.",
    });
    expect(rig.svc.state().tasks[0]!.state).toBe("draft");
    const fresh = draftDigest(rig.svc.state().tasks[0]!);
    await rig.svc.request({ kind: "start_task", taskId, digest: fresh } as never, LOCAL);
    expect(rig.svc.state().tasks[0]!.state).not.toBe("draft");
  });

  test("is refused when the draft changes while the start is waiting on git", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    const seen = draftDigest(rig.svc.state().tasks[0]!);
    const ctx = ctxOf(rig);
    const original = ctx.mutate;
    let raced = false;
    ctx.mutate = (async (fn: never, opts: never) => {
      if (!raced) {
        raced = true;
        await original((d) => {
          d.tasks.find((t) => t.id === taskId)!.title = "Changed under the tap";
        });
      }
      return original(fn, opts);
    }) as typeof ctx.mutate;
    await expect(rig.svc.request({ kind: "start_task", taskId, digest: seen } as never, LOCAL)).rejects.toMatchObject({ code: "DRAFT_CHANGED" });
    ctx.mutate = original;
    expect(rig.svc.state().tasks[0]!.state).toBe("draft");
  });
});

describe("start_task while waiting on git", () => {
  test("is refused when a change needing the user's OK arrives meanwhile", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    const ctx = ctxOf(rig);
    const original = ctx.mutate;
    let raced = false;
    ctx.mutate = (async (fn: never, opts: never) => {
      if (!raced) {
        raced = true;
        await original((d) => {
          d.tasks.find((t) => t.id === taskId)!.backlog!.needsOk = { at: Date.now(), reason: "Scope changed", changeId: "c1" };
        });
      }
      return original(fn, opts);
    }) as typeof ctx.mutate;
    await expect(rig.svc.request({ kind: "start_task", taskId } as never, LOCAL)).rejects.toMatchObject({ code: "NEEDS_OK" });
    ctx.mutate = original;
    expect(rig.svc.state().tasks[0]!.state).toBe("draft");
  });
});

describe("keep going between the pick and the start", () => {
  const FILE = "TODO.md";
  const item = (n: number) => ({
    title: `Item ${n}`, short: `I${n}`, orderNote: "", after: [] as number[],
    goals: [{ title: `Do ${n}`, quote: `do thing ${n}`, proof: { kind: "report" } }], commands: [] as string[],
  });

  async function twoReadyItems(): Promise<void> {
    rig = makeRig();
    writeFileSync(join(rig.repo, FILE), "- do thing 1\n- do thing 2\n- do thing 3\n");
    const id = await openLeadRow(rig);
    const r = await rig.call(id, "propose_backlog", {
      source: { kind: "file", path: FILE }, intro: "Plan.", items: [item(1), item(2), item(3)], leftOut: [],
    });
    const planId = String((r as unknown as { result: { planId: string } }).result.planId);
    await rig.svc.request({ kind: "confirm_plan", planId } as never, LOCAL);
    await ctxOf(rig).mutate((d) => {
      d.backlog.keepGoing = true;
    });
  }

  const titled = (title: string) => rig.svc.state().tasks.find((t) => t.title === title)!;

  test("does not start an item after keep going was turned off meanwhile", async () => {
    await twoReadyItems();
    const ctx = ctxOf(rig);
    const original = ctx.mutate;
    let raced = false;
    ctx.mutate = (async (fn: never, opts: never) => {
      if (!raced) {
        raced = true;
        await original((d) => {
          d.backlog.keepGoing = false;
        });
      }
      return original(fn, opts);
    }) as typeof ctx.mutate;
    await assignSlots(ctx);
    ctx.mutate = original;
    expect(titled("Item 2").state).toBe("draft");
  });

  test("starts it when nothing changed", async () => {
    await twoReadyItems();
    await assignSlots(ctxOf(rig));
    expect(titled("Item 2").state).not.toBe("draft");
  });
});

describe("dropping goals", () => {
  test("dropping the last open goal of a working task finishes it", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const t = () => rig.svc.state().tasks.find((x) => x.id === taskId)!;
    expect(t().state).toBe("working");
    await ctxOf(rig).mutate((d) => {
      const task = d.tasks.find((x) => x.id === taskId)!;
      task.goals[0]!.state = "done";
      task.goals.push({ ...structuredClone(task.goals[0]!), id: "last-goal", state: "open" });
    });
    await rig.svc.request({ kind: "drop_goal", goalId: "last-goal" } as never, LOCAL);
    expect(t().state).toBe("done");
    expect(t().finishedAt).toBeDefined();
  });

  test("dropping the last open goal resolves the cards and the failed merge that belonged to it", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const open = () => rig.svc.state().needsYou.filter((n) => n.taskId === taskId && n.resolvedAt === undefined).map((n) => `${n.kind}:${n.detail?.reason ?? ""}`).sort();
    await ctxOf(rig).mutate((d) => {
      const task = d.tasks.find((x) => x.id === taskId)!;
      task.goals[0]!.state = "done";
      task.goals.push({ ...structuredClone(task.goals[0]!), id: "last-goal", state: "open" });
      task.integration = { base: "development", state: "refused" };
      for (const [i, n] of [
        { kind: "base_blocked", detail: { reason: "INTERRUPTED" } },
        { kind: "base_blocked", detail: { reason: "git_settings_changed" } },
        { kind: "final_check_blocked" },
      ].entries()) d.needsYou.push({ id: `n${i}`, since: 1, taskId, ...n } as never);
    });
    await rig.svc.request({ kind: "drop_goal", goalId: "last-goal" } as never, LOCAL);
    expect(rig.svc.state().tasks.find((x) => x.id === taskId)!.state).toBe("done");
    expect(open()).toEqual(["base_blocked:git_settings_changed"]);
    expect(rig.svc.state().tasks.find((x) => x.id === taskId)!.integration).toEqual({ base: "development", state: "pending" });
  });

  test("dropping the merge goal while integrate holds the task is TASK_BUSY", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    await ctxOf(rig).mutate((d) => {
      const task = d.tasks.find((x) => x.id === taskId)!;
      task.goals.push({ ...structuredClone(task.goals[0]!), id: "merge-goal", proof: { kind: "merge" } });
      task.busy = { op: "integrate", attemptId: "a", since: 1 };
    });
    const r = await rig.svc.request({ kind: "drop_goal", goalId: "merge-goal" } as never, LOCAL).then(() => "ok", (e: { code: string }) => e.code);
    expect(r).toBe("TASK_BUSY");
  });
});
