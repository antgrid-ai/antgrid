import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { authorizes } from "../../src/lead/contracts";
import { LOCAL, REMOTE, git, makeRig, openLeadRow, until, type Rig } from "./support";

let rig: Rig;
let bare = "";
afterEach(() => {
  rig?.cleanup();
  if (bare) rmSync(bare, { recursive: true, force: true });
  bare = "";
});

const state = () => rig.svc.state();
const ctxOf = () => (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => unknown, o?: unknown): Promise<unknown> } }).ctx;

/** A task that finished on a new branch with an agent, the landing forced to ready, and an optional bare remote. */
async function readyLanding(opts: { remote?: boolean } = { remote: true }) {
  rig = makeRig();
  if (opts.remote !== false) {
    bare = mkdtempSync(join(tmpdir(), "antgrid-lead-bare-"));
    git(bare, "init", "-q", "--bare");
    git(rig.repo, "remote", "add", "origin", bare);
  }
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "please fix the login bug on a new branch" } as never, LOCAL);
  const msgId = String(said.messageId);
  const made = await rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" } }],
    allowedCommands: [], newBranch: { name: "feat-pr" },
  });
  const taskId = String(((made as any).result as { taskId: string }).taskId);
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  const landingId = state().landings[0]!.id;
  const goalId = state().tasks[0]!.goals[0]!.id;
  await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
  const workerId = state().workers[0]!.sessionId;
  await finish(taskId, 100);
  const ready = () =>
    ctxOf().mutate((d) => {
      const l = d.landings.find((x: any) => x.id === landingId);
      l.state = "ready";
      l.readyAt = 1;
    });
  await ready();
  return { id, landingId, taskId, goalId, workerId, ready };
}

/** Marks a task done and merged into its branch, the way the merge flow leaves it. */
const finish = (taskId: string, at: number) =>
  ctxOf().mutate((d) => {
    const t = d.tasks.find((x: any) => x.id === taskId);
    t.state = "done";
    t.finishedAt = at;
    for (const g of t.goals) g.state = "done";
    t.integration = { base: "feat-pr", state: "merged", mergedSha: "a".repeat(40) };
  });

const toWorkers = () => rig.injected.filter((x) => x.kind === "lead-instruction");

const tap = (landingId: string, client = LOCAL) => rig.svc.request({ kind: "create_pr", landingId } as never, client);

describe("create_pr refusals", () => {
  test("only the user taps it", async () => {
    const { landingId } = await readyLanding();
    const { createPr } = await import("../../src/lead/commands/landings");
    await expect(createPr({} as never, "lead", { landingId })).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
  });

  test("an unknown landing, one not ready, one with no remote, one that moved", async () => {
    const { landingId, ready } = await readyLanding();
    await expect(tap("nope")).rejects.toMatchObject({ code: "UNKNOWN_LANDING" });
    await ctxOf().mutate((d) => { d.landings[0].state = "open"; });
    await expect(tap(landingId)).rejects.toMatchObject({ code: "LANDING_NOT_READY" });
    await ready();
    git(rig.repo, "remote", "remove", "origin");
    await expect(tap(landingId)).rejects.toMatchObject({ code: "NO_REMOTE" });
    git(rig.repo, "remote", "add", "origin", bare);
    const other = git(rig.repo, "rev-parse", "HEAD~0");
    expect(other).toBeDefined();
    await ctxOf().mutate((d) => { d.landings[0].cutSha = "0".repeat(40); });
    await expect(tap(landingId)).rejects.toMatchObject({ code: "LANDING_MOVED" });
  });

  test("a published landing is refused", async () => {
    const { landingId } = await readyLanding();
    await ctxOf().mutate((d) => { d.landings[0].state = "published"; });
    await expect(tap(landingId)).rejects.toMatchObject({ code: "LANDING_PUBLISHED" });
  });
});

const prGoalOf = (taskId: string) => state().tasks.find((x) => x.id === taskId)!.goals.find((g) => g.proof.kind === "pull_request")!;

describe("create_pr", () => {
  test("reopens the finished task with a pull request goal and asks its agent, with no task of its own", async () => {
    const { landingId, taskId, workerId } = await readyLanding();
    const tip = git(rig.repo, "rev-parse", "refs/heads/feat-pr");
    const before = state().tasks.length;
    const r = await tap(landingId, REMOTE);
    expect(r).toMatchObject({ taskId, state: "publishing" });
    expect(state().tasks).toHaveLength(before);
    const t = state().tasks.find((x) => x.id === taskId)!;
    expect(t.state).toBe("working");
    expect(t.finishedAt).toBeUndefined();
    const goal = prGoalOf(taskId);
    expect(goal).toMatchObject({ state: "active", proof: { kind: "pull_request", landingId } });
    expect(t.history.map((h) => h.kind)).toEqual(expect.arrayContaining(["task_reopened", "goal_added"]));
    const l = state().landings[0]!;
    expect(l).toMatchObject({ state: "publishing", publish: { taskId, remote: "origin", tipSha: tip } });
    const m = state().userMessages.find((x) => x.id === l.publish!.messageId)!;
    expect(m).toMatchObject({ via: "create_pr", taskId });
    expect(authorizes(m)).toBe(false);
    expect(t.allowedCommands).toHaveLength(0);
    expect(state().workers.find((w) => w.sessionId === workerId)!.goalIds).toContain(goal.id);
    await until(() => toWorkers().some((x) => x.sessionId === workerId && x.text.includes("git push origin feat-pr")), "the request to the agent");
    const text = toWorkers().find((x) => x.text.includes("git push origin feat-pr"))!.text;
    expect(text).toContain("gh pr create --base development --head feat-pr --fill");
    expect(text).toContain('"Fix login"');
    await until(() => rig.injected.some((x) => x.text.includes("asked that task's agent to push the branch")), "pr_requested event");
  });

  test("the member that finished last takes it and the request names every task on the branch", async () => {
    const { landingId, taskId } = await readyLanding();
    await ctxOf().mutate((d) => {
      const first = d.tasks.find((x: any) => x.id === taskId);
      const goals = first.goals.map((g: any) => ({ ...structuredClone(g), id: `${g.id}-2` }));
      d.tasks.push({ ...structuredClone(first), id: "second", title: "Dark mode", short: "Dark", finishedAt: 200, goals });
    });
    const r = await tap(landingId);
    expect(r.taskId).toBe("second");
    expect(state().landings[0]!.publish!.taskId).toBe("second");
    expect(state().tasks.find((x) => x.id === taskId)!.state).toBe("done");
    await until(() => rig.injected.some((x) => x.text.includes("has no agent")), "the Lead asked to start an agent");
  });

  test("a stopped agent is restarted before it is asked", async () => {
    const { landingId, workerId } = await readyLanding();
    rig.rows.get(workerId)!.running = false;
    const started = rig.started.length;
    await tap(landingId);
    expect(rig.started.slice(started)).toContain(workerId);
    await until(() => toWorkers().some((x) => x.sessionId === workerId && x.text.includes("git push origin feat-pr")), "the request to the agent");
  });

  test("with no agent to ask, the Lead is told to start one and its first message carries the request", async () => {
    const { id, landingId, taskId } = await readyLanding();
    await ctxOf().mutate((d) => { for (const w of d.workers) w.gone = true; });
    await tap(landingId);
    await until(() => rig.injected.some((x) => x.text.includes("has no agent")), "pr_needs_agent event");
    const goal = prGoalOf(taskId);
    const started = await rig.call(id, "start_worker", { taskId, goalIds: [goal.id], tool: "claude-code", name: "Opener", instruction: "Open the pull request." });
    expect(started.ok).toBe(true);
    await until(() => toWorkers().some((x) => x.text.includes("git push origin feat-pr")), "the request in the first message");
  });

  test("a second tap returns the same task and adds no second goal", async () => {
    const { landingId, taskId } = await readyLanding();
    const a = await tap(landingId);
    const b = await tap(landingId);
    expect(b.taskId).toBe(a.taskId);
    expect(state().tasks.find((x) => x.id === taskId)!.goals.filter((g) => g.proof.kind === "pull_request")).toHaveLength(1);
  });

  test("the Lead can neither add nor replace the pull request goal", async () => {
    const { id, landingId, taskId } = await readyLanding();
    await tap(landingId);
    const said = await rig.svc.request({ kind: "say", text: "also fix more" } as never, LOCAL);
    const msg = String(said.messageId);
    const goal = prGoalOf(taskId);
    const added = await rig.call(id, "add_goal", { taskId, title: "x", quote: "fix more", userMessageId: msg, proof: { kind: "pull_request", landingId } });
    expect(added.ok).toBe(false);
    const replaced = await rig.call(id, "replace_goal", { goalId: goal.id, title: "x", quote: "fix more", userMessageId: msg, proof: { kind: "report" } });
    expect(replaced).toMatchObject({ ok: false, error: { code: "INVALID_ARGUMENT" } });
  });

  test("cancelling the task puts the branch back to ready", async () => {
    const { landingId, taskId } = await readyLanding();
    await tap(landingId);
    await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
    const l = state().landings[0]!;
    expect(l.state).toBe("ready");
    expect(l.publish?.failedAt).toBeDefined();
    await expect(tap(landingId)).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
  });

  test("dropping the goal puts the branch back to ready and finishes the task again", async () => {
    const { landingId, taskId } = await readyLanding();
    await tap(landingId);
    await rig.svc.request({ kind: "drop_goal", goalId: prGoalOf(taskId).id } as never, LOCAL);
    expect(state().landings[0]!.state).toBe("ready");
    expect(state().landings[0]!.publish?.failedAt).toBeDefined();
    expect(state().tasks.find((x) => x.id === taskId)!.state).toBe("done");
    expect((await tap(landingId)).taskId).toBe(taskId);
  });

  test("finishing needs a pull request link, and a branch that is on the remote at the tip", async () => {
    const { id, landingId, taskId, workerId } = await readyLanding();
    await tap(landingId);
    const goalId = prGoalOf(taskId).id;
    (rig.svc as unknown as { ctx: { reports: Map<string, string[]> } }).ctx.reports.set(workerId, ["opened https://example.com/o/r/pull/7 for you"]);
    const done = (citation: string) => rig.call(id, "mark_goal_done", { goalId, summary: "Opened the pull request.", citation });
    expect(await done("no link here")).toMatchObject({ ok: false, error: { code: "PR_LINK_MISSING" } });
    expect(await done("opened https://example.com/o/r/pull/7")).toMatchObject({ ok: false, error: { code: "NOT_PUSHED" } });
    git(rig.repo, "push", "-q", "origin", "feat-pr");
    const ok = await done("opened https://example.com/o/r/pull/7");
    expect(ok.ok).toBe(true);
    const l = state().landings[0]!;
    expect(l).toMatchObject({ state: "published", publish: { prUrl: "https://example.com/o/r/pull/7" } });
    expect(state().tasks.find((x) => x.id === taskId)!.state).toBe("done");
    await until(() => rig.injected.some((x) => x.text.includes("pull/7")), "pr_opened event");
    const reopened = await rig.svc.request({ kind: "reopen_goal", goalId } as never, LOCAL).catch((e) => e);
    expect(reopened).toMatchObject({ code: "LANDING_PUBLISHED" });
  });

  test("survives a restart", async () => {
    const { landingId } = await readyLanding();
    await tap(landingId);
    const { restartedService } = await import("./support");
    const again = restartedService(rig);
    expect(again.svc.state().landings[0]).toMatchObject({ state: "publishing" });
    expect(again.svc.state().tasks[0]!.goals.some((g) => g.proof.kind === "pull_request")).toBe(true);
  });
});
