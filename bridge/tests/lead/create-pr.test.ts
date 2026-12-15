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

/** A started task on a new branch, with the landing forced to ready, and an optional bare remote. */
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
  const ready = () =>
    ctxOf().mutate((d) => {
      const l = d.landings.find((x: any) => x.id === landingId);
      l.state = "ready";
      l.readyAt = 1;
    });
  await ready();
  return { id, landingId, taskId, ready };
}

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

describe("create_pr", () => {
  test("records a tap that authorizes nothing and starts the publish task outside the slots", async () => {
    const { landingId } = await readyLanding();
    const tip = git(rig.repo, "rev-parse", "refs/heads/feat-pr");
    const r = await tap(landingId, REMOTE);
    const t = state().tasks.find((x) => x.publishes === landingId)!;
    expect(r).toMatchObject({ taskId: t.id, state: "publishing" });
    expect(t.state).toBe("working");
    expect(t.title).toContain("feat-pr");
    const l = state().landings[0]!;
    expect(l).toMatchObject({ state: "publishing", publish: { taskId: t.id, remote: "origin", tipSha: tip } });
    const m = state().userMessages.find((x) => x.id === l.publish!.messageId)!;
    expect(m.via).toBe("create_pr");
    expect(authorizes(m)).toBe(false);
    expect(t.allowedCommands).toHaveLength(0);
    await until(() => rig.injected.some((x) => x.text.includes("pull request")), "pr_requested event");
  });

  test("a second tap returns the same task", async () => {
    const { landingId } = await readyLanding();
    const a = await tap(landingId);
    const b = await tap(landingId);
    expect(b.taskId).toBe(a.taskId);
    expect(state().tasks.filter((x) => x.publishes !== undefined)).toHaveLength(1);
  });

  test("the publish task cannot be changed by the Lead", async () => {
    const { id, landingId } = await readyLanding();
    await tap(landingId);
    const pub = state().tasks.find((x) => x.publishes === landingId)!;
    const said = await rig.svc.request({ kind: "say", text: "also fix more" } as never, LOCAL);
    const calls = await Promise.all([
      rig.call(id, "add_goal", { taskId: pub.id, title: "x", quote: "fix more", userMessageId: String(said.messageId), proof: { kind: "report" } }),
      rig.call(id, "change_task", { taskId: pub.id, op: "pause" }),
      rig.call(id, "integrate", { taskId: pub.id, workerId: "w" }),
    ]);
    for (const c of calls) expect(c).toMatchObject({ ok: false, error: { code: "PUBLISH_TASK" } });
  });

  test("cancelling the publish task puts the branch back to ready", async () => {
    const { landingId } = await readyLanding();
    await tap(landingId);
    const pub = state().tasks.find((x) => x.publishes === landingId)!;
    await rig.svc.request({ kind: "cancel_task", taskId: pub.id, confirmed: true } as never, LOCAL);
    const l = state().landings[0]!;
    expect(l.state).toBe("ready");
    expect(l.publish?.failedAt).toBeDefined();
    const again = await tap(landingId);
    expect(again.taskId).not.toBe(pub.id);
  });

  test("finishing needs a pull request link, and a branch that is on the remote at the tip", async () => {
    const { id, landingId } = await readyLanding();
    await tap(landingId);
    const pub = state().tasks.find((x) => x.publishes === landingId)!;
    const goalId = pub.goals[0]!.id;
    const started = await rig.call(id, "start_worker", { taskId: pub.id, goalIds: [goalId], tool: "claude-code", name: "Opener", instruction: "Open the pull request." });
    expect(started.ok).toBe(true);
    const again = await rig.call(id, "start_worker", { taskId: pub.id, goalIds: [goalId], tool: "claude-code", name: "Second", instruction: "x" });
    expect(again).toMatchObject({ ok: false, error: { code: "WORKER_LIMIT" } });
    const sessionId = state().workers[0]!.sessionId;
    (rig.svc as unknown as { ctx: { reports: Map<string, string[]> } }).ctx.reports.set(sessionId, ["opened https://example.com/o/r/pull/7 for you"]);
    const done = (citation: string) => rig.call(id, "mark_goal_done", { goalId, summary: "Opened the pull request.", citation });
    expect(await done("no link here")).toMatchObject({ ok: false, error: { code: "PR_LINK_MISSING" } });
    expect(await done("opened https://example.com/o/r/pull/7")).toMatchObject({ ok: false, error: { code: "NOT_PUSHED" } });
    git(rig.repo, "push", "-q", "origin", "feat-pr");
    const ok = await done("opened https://example.com/o/r/pull/7");
    expect(ok.ok).toBe(true);
    const l = state().landings[0]!;
    expect(l).toMatchObject({ state: "published", publish: { prUrl: "https://example.com/o/r/pull/7" } });
    await until(() => rig.injected.some((x) => x.text.includes("pull/7")), "pr_opened event");
  });

  test("survives a restart", async () => {
    const { landingId } = await readyLanding();
    await tap(landingId);
    const { restartedService } = await import("./support");
    const again = restartedService(rig);
    expect(again.svc.state().landings[0]).toMatchObject({ state: "publishing" });
  });
});
