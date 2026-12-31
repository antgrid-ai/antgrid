import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { WorktreeError } from "../../src/worktrees/worktree-manager";
import { LOCAL, commitIn, git, handedOver, makeRig, openLeadRow, provenTask, userSession, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

type Mutator = { mutate: (f: (d: any) => unknown) => Promise<unknown> };
const ctxOf = () => (rig.svc as unknown as { ctx: Mutator }).ctx;
const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error!.code);

async function say(text: string): Promise<string> {
  const r = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  return String(r.messageId);
}

const goal = (msg: string, quote: string, proof: unknown = { kind: "report" }) => ({
  title: "Do it", quote, userMessageId: msg, proof, expects: "the commit",
});

async function makeTask(id: string, msg: string, over: Record<string, unknown> = {}, proof: unknown = { kind: "report" }) {
  return rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msg],
    goals: [goal(msg, "fix the login bug", proof)], ...over,
  });
}

const TEXT = "fix the login bug on a branch called fix/login and then build the rest on top of fix/login";

describe("a task's own new branch", () => {
  test("start_worker refuses a name that exists by now, telling the Lead to ask", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say(TEXT);
    const made = await makeTask(id, msg, { newBranch: { name: "fix/login", userMessageId: msg } });
    expect(made.ok).toBe(true);
    const taskId = rig.svc.state().tasks[0]!.id;
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    git(rig.repo, "branch", "fix/login");
    const r = await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Go." });
    expect(r).toMatchObject({ ok: false, error: { code: "BRANCH_EXISTS" } });
    expect(rig.svc.state().workers).toHaveLength(0);
  });

  test("a branch that appears while the copy is being cut is the same refusal", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say(TEXT);
    await makeTask(id, msg, { newBranch: { name: "fix/login", userMessageId: msg } });
    const taskId = rig.svc.state().tasks[0]!.id;
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    rig.sessions.create = (() => { throw new WorktreeError("WORKTREE_CONFLICT", "That branch already exists."); }) as never;
    const r = await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Go." });
    expect(code(r)).toBe("BRANCH_EXISTS");
    expect(rig.svc.state().tasks[0]!.busy).toBeUndefined();
  });

  test("another task may start from it once its agent has made it, and before", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say(TEXT);
    await makeTask(id, msg, { newBranch: { name: "fix/login", userMessageId: msg } });
    const stack = () =>
      rig.call(id, "create_task", {
        title: "Rest", short: "Rest", areas: ["rest"], userMessageIds: [msg],
        goals: [goal(msg, "build the rest")],
        base: { branch: "fix/login", quote: "on top of fix/login", userMessageId: msg },
      });
    expect(code(await stack())).toBe("ok");
    const first = rig.svc.state().tasks[0]!.id;
    await rig.svc.request({ kind: "start_task", taskId: first } as never, LOCAL);
    expect((await rig.call(id, "start_worker", { taskId: first, tool: "claude-code", name: "Fixer", instruction: "Go." })).ok).toBe(true);
    expect(git(rig.repo, "branch", "--list", "fix/login")).toContain("fix/login");
    expect(code(await stack())).toBe("ok");
  });

  test("edit_draft takes a planned branch as the base", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say(TEXT);
    await makeTask(id, msg, { newBranch: { name: "fix/login", userMessageId: msg } });
    const rest = await rig.call(id, "create_task", { title: "Rest", short: "Rest", areas: ["rest"], userMessageIds: [msg], goals: [goal(msg, "build the rest")] });
    expect(rest.ok).toBe(true);
    const restId = String((rest as any).result.taskId);
    await rig.svc.request({ kind: "edit_draft", taskId: restId, base: "fix/login" } as never, LOCAL);
    expect(rig.svc.state().tasks.find((t) => t.id === restId)!.base).toMatchObject({ branch: "fix/login", by: "user" });
  });
});

describe("a branch another agent is writing, used as a base or a start point", () => {
  const ensureBranch = (name: string) => {
    try { git(rig.repo, "branch", name); } catch { /* already there */ }
  };
  const noteOf = (r: unknown) => String((r as { result?: { note?: string } }).result?.note ?? "");

  test("a session the user handed over on an agent's branch guards it only while the Lead has it", async () => {
    rig = makeRig();
    const mine = userSession(rig, { place: "copy" });
    const branch = "antgrid/old-work";
    git(mine.folder, "switch", "-q", "-c", branch);
    const { lead } = await handedOver(rig, { ...mine, branch });
    const msg = await say(`fix the login bug, then merge it into ${branch}`);
    const merge = () => makeTask(lead, msg, {}, { kind: "merge", into: branch });
    expect(code(await merge())).toBe("INVALID_ARGUMENT");
    await rig.svc.request({ kind: "take_back", sessionId: mine.id } as never, LOCAL);
    expect(code(await merge())).toBe("ok");
  });

  test("create_task accepts it as a base and states the fact; a merge target on it is still refused", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    ensureBranch(t.branch);
    const msg = await say(`build the rest on ${t.branch}, then merge into ${t.branch}`);
    const made = await rig.call(t.id, "create_task", {
      title: "Rest", short: "R", areas: ["r"], userMessageIds: [msg], goals: [goal(msg, "build the rest")],
      base: { branch: t.branch, quote: `on ${t.branch}`, userMessageId: msg },
    });
    expect(code(made)).toBe("ok");
    expect(noteOf(made)).toContain(t.branch);
    expect(noteOf(made)).toContain("live agent");
    expect(noteOf(made)).toContain("committed there now");
    const refused = await rig.call(t.id, "create_task", {
      title: "Merge", short: "M", areas: ["r"], userMessageIds: [msg],
      goals: [goal(msg, "build the rest", { kind: "merge", into: t.branch })],
    });
    expect(code(refused)).toBe("INVALID_ARGUMENT");
  });

  test("create_task accepts it as a new branch's start point and states the fact", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    ensureBranch(t.branch);
    const msg = await say(`start feat/rest from ${t.branch}`);
    const made = await rig.call(t.id, "create_task", {
      title: "Rest", short: "R", areas: ["r"], userMessageIds: [msg], goals: [goal(msg, "start feat/rest")],
      newBranch: { name: "feat/rest", from: t.branch, fromQuote: `from ${t.branch}`, userMessageId: msg },
    });
    expect(code(made)).toBe("ok");
    expect(noteOf(made)).toContain("live agent");
  });

  test("no fact is stated for a branch no agent is writing", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say("fix the login bug on development");
    const made = await makeTask(id, msg);
    expect(code(made)).toBe("ok");
    expect(noteOf(made)).toBe("");
  });

  test("edit_draft takes it as the user's base and says so", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    ensureBranch(t.branch);
    const msg = await say("build the rest");
    const rest = await rig.call(t.id, "create_task", { title: "Rest", short: "R", areas: ["r"], userMessageIds: [msg], goals: [goal(msg, "build the rest")] });
    const restId = String((rest as any).result.taskId);
    const r = await rig.svc.request({ kind: "edit_draft", taskId: restId, base: t.branch } as never, LOCAL);
    expect(String((r as any).note ?? "")).toContain("live agent");
    expect(rig.svc.state().tasks.find((x) => x.id === restId)!.base).toMatchObject({ branch: t.branch, by: "user" });
  });

  test("start_worker starts from the committed base and says another agent is writing it", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    ensureBranch(t.branch);
    const msg = await say(`build the rest on ${t.branch}`);
    const made = await rig.call(t.id, "create_task", {
      title: "Rest", short: "R", areas: ["r"], userMessageIds: [msg], goals: [goal(msg, "build the rest")],
      base: { branch: t.branch, quote: `on ${t.branch}`, userMessageId: msg },
    });
    const restId = String((made as any).result.taskId);
    await rig.svc.request({ kind: "start_task", taskId: restId } as never, LOCAL);
    const r = await rig.call(t.id, "start_worker", { taskId: restId, tool: "claude-code", name: "Rest", instruction: "Go." });
    expect(code(r)).toBe("ok");
    expect(noteOf(r)).toContain(t.branch);
    expect(rig.svc.state().workers.filter((w) => w.taskId === restId)).toHaveLength(1);
  });

  test("a second task cannot claim the same new branch name", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say(TEXT);
    expect(code(await makeTask(id, msg, { newBranch: { name: "fix/login", userMessageId: msg } }))).toBe("ok");
    const again = await rig.call(id, "create_task", {
      title: "Other", short: "O", areas: ["o"], userMessageIds: [msg], goals: [goal(msg, "build the rest")],
      newBranch: { name: "fix/login", userMessageId: msg },
    });
    expect(code(again)).toBe("BRANCH_EXISTS");
  });
});

describe("where a merge or pull request lands", () => {
  test("an agent's branch is a fair target until another task's agent is writing on it; an unusable name is always refused", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    const msg = await say("please merge it into somewhere");
    const mk = (into: string) => goal(msg, "merge it into somewhere", { kind: "merge", into });
    const made = await rig.call(t.id, "create_task", {
      title: "Other", short: "O", areas: ["o"], userMessageIds: [msg], goals: [goal(msg, "merge it into somewhere")],
    });
    expect(made.ok).toBe(true);
    const otherId = String((made as any).result.taskId);
    const addOther = (into: string) => rig.call(t.id, "add_goal", { taskId: otherId, ...mk(into) });
    expect(code(await addOther("--upload-pack=x"))).toBe("BRANCH_NAME_INVALID");
    // The branch's own agent is still working: a second writer is a real conflict.
    expect(code(await addOther(t.branch))).toBe("INVALID_ARGUMENT");
    expect(code(await rig.call(t.id, "create_task", {
      title: "Third", short: "T", areas: ["o"], userMessageIds: [msg], goals: [mk(t.branch)],
    }))).toBe("INVALID_ARGUMENT");
    // A branch name that no agent is writing on is fine, agent-style or not.
    expect(code(await addOther("antgrid/lead-x/1"))).toBe("ok");
    expect(code(await addOther("development"))).toBe("ok");
    // Once the owning task is cancelled its branch can be targeted, and a task may hold several merge goals.
    await rig.svc.request({ kind: "cancel_task", taskId: t.taskId, confirmed: true } as never, LOCAL);
    expect(code(await addOther(t.branch))).toBe("ok");
    expect(rig.svc.state().tasks.find((x) => x.id === otherId)!.goals.filter((g) => g.proof.kind === "merge")).toHaveLength(3);
  });

  test("a plan item may land on an agent-style branch no agent is writing on", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    writeFileSync(join(rig.repo, "TODO.md"), "- do thing 1\n");
    const ok = { title: "m", quote: "do thing 1", proof: { kind: "pull_request", into: "orchestrator/x/1" }, expects: "the link" };
    const r = await rig.call(id, "propose_todos", {
      source: { kind: "file", path: "TODO.md" }, intro: "Plan.", leftOut: [],
      items: [{ title: "One", short: "1", orderNote: "", after: [], goals: [ok] }],
    });
    expect(code(r)).toBe("ok");
  });

  test("work that sits only on the agent's own branch does not count as merged", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: true });
    commitIn(t.copy, "work.txt");
    await rig.svc.request({ kind: "cancel_task", taskId: t.taskId, confirmed: true } as never, LOCAL);
    await ctxOf().mutate((d) => {
      const g = d.tasks[0].goals.find((x: any) => x.proof.kind === "merge");
      g.proof.into = t.branch;
      g.state = "done";
    });
    const preview = await rig.svc.closePreview(t.taskId);
    expect(preview).toEqual({ removable: 1, branchesKept: [t.branch], kept: [], asks: [] });
  });
});

describe("a plan's new branches", () => {
  const plan = (landsOn: (n: number) => unknown, count = 2) => {
    writeFileSync(join(rig.repo, "TODO.md"), "- do thing 1\n- do thing 2\n");
    return {
      source: { kind: "file", path: "TODO.md" }, intro: "Plan.", leftOut: [],
      items: Array.from({ length: count }, (_, i) => ({
        title: `Item ${i + 1}`, short: `I${i + 1}`, orderNote: "", after: [], landsOn: landsOn(i + 1),
        goals: [{ title: "Do", quote: `do thing ${i + 1}`, proof: { kind: "report" }, expects: "the report says it is done" }],
      })),
    };
  };

  test("two items cannot name the same new branch", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const r = await rig.call(id, "propose_todos", plan(() => ({ newBranch: { name: "feat/x" } })));
    expect(r).toMatchObject({ ok: false, error: { code: "INVALID_ARGUMENT" } });
    expect(!r.ok && r.error.message).toContain("feat/x");
    const ok = await rig.call(id, "propose_todos", plan((n) => ({ newBranch: { name: `feat/x${n}` } })));
    expect(ok.ok).toBe(true);
  });

  test("confirming refuses a branch that starts from itself or collides by prefix, and may start from an agent's", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    let waiting: string | undefined;
    const tryPlan = async (landsOn: unknown) => {
      const p = await rig.call(id, "propose_todos", { ...plan(() => landsOn, 1), ...(waiting ? { replacesPlanId: waiting } : {}) });
      expect(p.ok).toBe(true);
      const planId = String((p as any).result.planId);
      const res = await rig.svc.request({ kind: "confirm_plan", planId } as never, LOCAL).then(() => "ok", (e: { code: string }) => e.code);
      waiting = planId;
      return res;
    };
    expect(await tryPlan({ newBranch: { name: "feat/a", from: "feat/a" } })).toBe("INVALID_ARGUMENT");
    git(rig.repo, "branch", "release/1.0");
    expect(await tryPlan({ newBranch: { name: "release" } })).toBe("BRANCH_EXISTS");
    git(rig.repo, "branch", "orchestrator/old/1");
    expect(await tryPlan({ newBranch: { name: "feat/b", from: "orchestrator/old/1" } })).toBe("ok");
  });

  describe("confirming a plan whose items land on a branch an agent is writing", () => {
    async function confirmOn(landsOf: (branch: string, msg: string) => unknown, cancelFirst = false) {
      rig = makeRig();
      const t = await provenTask(rig, { merge: false });
      const msg = String((await rig.svc.request({ kind: "say", text: `build the rest on ${t.branch}` } as never, LOCAL)).messageId);
      if (cancelFirst) await rig.svc.request({ kind: "cancel_task", taskId: t.taskId, confirmed: true } as never, LOCAL);
      const p = await rig.call(t.id, "propose_todos", plan(() => landsOf(t.branch, msg), 1));
      expect(JSON.stringify(p)).toContain("\"ok\":true");
      const planId = String((p as any).result.planId);
      const out = (await rig.svc.request({ kind: "confirm_plan", planId } as never, LOCAL)) as { note?: string };
      return { out, branch: t.branch };
    }

    test("a base is accepted and the fact is stated", async () => {
      const { out } = await confirmOn((branch, msg) => ({ base: { branch, quote: `on ${branch}`, userMessageId: msg } }));
      expect(String(out.note)).toContain("live agent");
      expect(String(out.note)).toContain("committed there now");
    });

    test("a start point is accepted and the fact is stated", async () => {
      const { out, branch } = await confirmOn((b) => ({ newBranch: { name: "feat/rest", from: b } }));
      expect(String(out.note)).toContain(branch);
    });

    test("no fact is stated once no agent is writing there", async () => {
      const { out } = await confirmOn((b) => ({ newBranch: { name: "feat/rest", from: b } }), true);
      expect(out.note).toBeUndefined();
    });
  });

  test("a branch an agent has been given is taken while it starts, before its worker row exists", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    await ctxOf().mutate((d) => {
      d.workers = [];
      const task = d.tasks.find((x: any) => x.id === t.taskId);
      task.busy = { op: "start_worker", attemptId: "a", since: 1, branch: t.branch };
    });
    const msg = String((await rig.svc.request({ kind: "say", text: `then merge into ${t.branch}` } as never, LOCAL)).messageId);
    const r = await rig.call(t.id, "create_task", {
      title: "Other", short: "Other", areas: ["o"], userMessageIds: [msg],
      goals: [{ title: "Merge", quote: `merge into ${t.branch}`, userMessageId: msg, proof: { kind: "merge", into: t.branch }, expects: "the merge commit" }],
    });
    expect(code(r)).toBe("INVALID_ARGUMENT");
  });
});

describe("restarting a worker", () => {
  const pad = (n: number) =>
    ctxOf().mutate((d) => {
      for (let i = 0; i < n; i++) d.workers.push({ ...d.workers[0], sessionId: `pad-${i}`, wantRunning: true, stoppedAt: undefined });
    });

  test("the Lead cannot restart past the number of agents allowed", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    await rig.call(t.id, "stop_worker", { workerId: t.workerId });
    await pad(8);
    expect(code(await rig.call(t.id, "restart_worker", { workerId: t.workerId }))).toBe("WORKER_LIMIT");
  });

  test("fresh: true hands the task to a new agent in the same copy, and only once the old one is stopped", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    expect(code(await rig.call(t.id, "restart_worker", { workerId: t.workerId, fresh: true }))).toBe("WORKER_RUNNING");
    await rig.call(t.id, "stop_worker", { workerId: t.workerId });
    const r = await rig.call(t.id, "restart_worker", { workerId: t.workerId, fresh: true });
    expect(r.ok).toBe(true);
    const rows = rig.svc.state().workers;
    expect(rows).toHaveLength(2);
    expect(rows[1]!.sessionId).not.toBe(t.workerId);
    expect(rows[1]!.branch).toBe(t.branch);
    expect(rows[1]!.wantRunning).toBe(true);
  });

  test("start_worker's refusal for a second agent names the way to start over", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    const r = await rig.call(t.id, "start_worker", { taskId: t.taskId, tool: "claude-code", name: "Again", instruction: "Go." });
    expect(!r.ok && r.error.message).toContain("restart_worker");
    expect(!r.ok && r.error.message).toContain("fresh: true");
  });
});

describe("the pull request a goal proved", () => {
  const prTask = async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    const m = await say("open a pull request into development when it is done");
    const added = await rig.call(t.id, "add_goal", {
      taskId: t.taskId, title: "Open it", quote: "open a pull request into development", userMessageId: m,
      proof: { kind: "pull_request", into: "development" }, expects: "the https link",
    });
    const goalId = String((added as any).result.goalId);
    rig.svc.onWorkerTurnEnd(t.workerId, { stopReason: "end_turn", reportTail: "Opened https://github.com/acme/app/pull/7", at: Date.now() });
    await new Promise((r) => setTimeout(r, 150));
    const done = await rig.call(t.id, "mark_goal_done", { goalId, summary: "opened", citation: "https://github.com/acme/app/pull/7" });
    expect(done.ok).toBe(true);
    expect(rig.svc.state().tasks[0]!.pr?.goalId).toBe(goalId);
    return { goalId, task: () => rig.svc.state().tasks[0]! };
  };

  test("reopening the goal takes the link away", async () => {
    const { goalId, task } = await prTask();
    await rig.svc.request({ kind: "reopen_goal", goalId } as never, LOCAL);
    expect(task().pr).toBeUndefined();
  });

  test("reopening and then dropping the goal leaves no link behind", async () => {
    const { goalId, task } = await prTask();
    await rig.svc.request({ kind: "reopen_goal", goalId } as never, LOCAL);
    await rig.svc.request({ kind: "change_task", taskId: task().id, op: "drop_goal", goalId } as never, LOCAL).catch(() => undefined);
    expect(task().pr).toBeUndefined();
  });
});
