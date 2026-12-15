import { afterEach, describe, expect, test } from "bun:test";
import {
  LOCAL, REMOTE, commitIn, draftTask, git, makeRepo, makeRig, openLeadRow, type Rig,
} from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

type Base = { branch: string; quote: string; userMessageId: string };

async function propose(
  r: Rig,
  leadId: string,
  text: string,
  over: { base?: (msgId: string) => Base; proof?: unknown; replaceDraftId?: string; via?: "chat" } = {},
) {
  const said = await r.svc.request({ kind: "say", text } as never, LOCAL);
  const msgId = String(said.messageId);
  const res = await r.call(leadId, "create_task", {
    title: "Fix it", short: "Fix", areas: ["a"], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: text.slice(0, 12), userMessageId: msgId, proof: over.proof ?? { kind: "report" } }],
    allowedCommands: [],
    ...(over.base ? { base: over.base(msgId) } : {}),
    ...(over.replaceDraftId ? { replaceDraftId: over.replaceDraftId } : {}),
  });
  return { res, msgId, taskId: res.ok ? String((res.result as { taskId: string }).taskId) : "" };
}

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error!.code);
const task0 = () => rig.svc.state().tasks[0]!;
const start = (taskId: string) => rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);

function withBranches(repo: string, ...names: string[]) {
  for (const n of names) git(repo, "branch", n);
}

describe("task base", () => {
  test("a draft with no base stores development as a default, and Start uses it", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    expect(task0().base).toMatchObject({ branch: "development", by: "default" });
    await start(taskId);
    expect(task0().integration?.base).toBe("development");
    rig.cleanup();

    rig = makeRig({ repo: makeRepo("main") });
    const id2 = await openLeadRow(rig);
    const t2 = await draftTask(rig, id2);
    expect(task0().base).toMatchObject({ branch: "main", by: "default" });
    await start(t2.taskId);
    expect(task0().integration?.base).toBe("main");
  });

  test("a base the owner named is stored, started and branched from", async () => {
    const repo = makeRepo();
    git(repo, "branch", "main");
    git(repo, "checkout", "-q", "main");
    commitIn(repo, "extra.txt");
    git(repo, "checkout", "-q", "development");
    rig = makeRig({ repo });
    const specs: { baseBranch?: string }[] = [];
    const create = rig.sessions.create.bind(rig.sessions);
    rig.sessions.create = ((name: string, spec: { baseBranch?: string }) => { specs.push(spec); return create(name, spec as never); }) as never;
    const id = await openLeadRow(rig);
    const { res, taskId } = await propose(rig, id, "please fix it and merge into main.", {
      base: (m) => ({ branch: "main", quote: "merge into main.", userMessageId: m }),
    });
    expect(res.ok).toBe(true);
    expect(res.ok && res.result).toMatchObject({ base: "main", baseBy: "lead" });
    expect(task0().base).toMatchObject({ branch: "main", by: "lead" });
    expect(typeof task0().base!.sourceMessageId).toBe("string");
    await start(taskId);
    expect(task0().integration?.base).toBe("main");
    const goalId = task0().goals[0]!.id;
    const w = await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Go." });
    expect(w.ok).toBe(true);
    expect(specs.at(-1)!.baseBranch).toBe("main");
    const branch = rig.svc.state().workers[0]!.branch!;
    expect(() => git(repo, "merge-base", "--is-ancestor", "main", branch)).not.toThrow();
  });

  test("create_task refuses a base that is not the owner's words or not a branch", async () => {
    const repo = makeRepo();
    withBranches(repo, "main");
    git(repo, "update-ref", "refs/heads/-x", "HEAD");
    rig = makeRig({ repo });
    const id = await openLeadRow(rig);
    const mk = (branch: string, quote: string) => (m: string): Base => ({ branch, quote, userMessageId: m });

    expect(code((await propose(rig, id, "please fix it and merge into main.", { base: mk("main", "ship it to main") })).res)).toBe("QUOTE_NOT_FOUND");
    expect(code((await propose(rig, id, "please fix the main menu", { base: mk("main", "the main menu") })).res)).toBe("ok");
    expect(code((await propose(rig, id, "please fix the domain list", { base: mk("main", "domain") })).res)).toBe("QUOTE_NOT_FOUND");
    expect(code((await propose(rig, id, "please merge into main-old", { base: mk("main", "main-old") })).res)).toBe("QUOTE_NOT_FOUND");

    expect(code((await propose(rig, id, "please fix the émain list", { base: mk("main", "émain") })).res)).toBe("QUOTE_NOT_FOUND");

    await rig.svc.request({ kind: "say", text: "into main please" } as never, LOCAL);
    const injected = (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => void): Promise<void> } }).ctx;
    await injected.mutate((d) => { d.userMessages[d.userMessages.length - 1].via = "hint"; });
    const hintId = rig.svc.state().userMessages.at(-1)!.id;
    // The goals cite an ordinary message, so only the base's source can refuse.
    const viaHint = await propose(rig, id, "please fix it now", { base: () => mk("main", "into main")(hintId) });
    expect(code(viaHint.res)).toBe("QUOTE_NOT_FOUND");
    expect(viaHint.res.ok ? "" : (viaHint.res.error as { message?: string }).message).toContain("base must quote");

    expect(code((await propose(rig, id, "merge into nope please", { base: mk("nope", "into nope") })).res)).toBe("BASE_NOT_FOUND");
    expect(code((await propose(rig, id, "merge into Main please", { base: mk("Main", "into Main") })).res)).toBe("BASE_NOT_FOUND");
    expect(code((await propose(rig, id, "merge into -x please", { base: mk("-x", "into -x") })).res)).toBe("BASE_NOT_FOUND");
    expect(code((await propose(rig, id, "merge into lead/x/y", { base: mk("lead/x/y", "into lead/x/y") })).res)).toBe("BASE_NOT_FOUND");

    git(repo, "branch", "lead/t/w");
    expect(code((await propose(rig, id, "merge into lead/t/w now", { base: mk("lead/t/w", "into lead/t/w") })).res)).toBe("INVALID_ARGUMENT");
  });

  test("a worker's own branch cannot be a base", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await start(taskId);
    const goalId = task0().goals[0]!.id;
    await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Go." });
    const wb = rig.svc.state().workers[0]!.branch!;
    const r = await propose(rig, id, `merge into ${wb} please`, { base: (m) => ({ branch: wb, quote: `into ${wb}`, userMessageId: m }) });
    expect(code(r.res)).toBe("INVALID_ARGUMENT");
  });

  test("edit_draft sets the owner's base from the desktop or the phone", async () => {
    const repo = makeRepo();
    withBranches(repo, "main");
    rig = makeRig({ repo });
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await rig.svc.request({ kind: "edit_draft", taskId, base: "main" } as never, LOCAL);
    expect(task0().base).toMatchObject({ branch: "main", by: "user" });
    await rig.svc.request({ kind: "edit_draft", taskId, base: "development" } as never, REMOTE);
    expect(task0().base).toMatchObject({ branch: "development", by: "user" });
    await expect(rig.svc.request({ kind: "edit_draft", taskId, base: "nope" } as never, LOCAL)).rejects.toMatchObject({ code: "BASE_NOT_FOUND" });
    await start(taskId);
    await expect(rig.svc.request({ kind: "edit_draft", taskId, base: "main" } as never, LOCAL)).rejects.toMatchObject({ code: "TASK_NOT_DRAFT" });
  });

  test("the owner's pick wins over a Lead replace, and a replace keeps or re-derives the rest", async () => {
    const repo = makeRepo();
    withBranches(repo, "main", "next");
    rig = makeRig({ repo });
    const id = await openLeadRow(rig);
    const first = await propose(rig, id, "please fix it and merge into main.", {
      base: (m) => ({ branch: "main", quote: "merge into main.", userMessageId: m }),
    });
    // A replace without a base keeps the Lead's earlier one.
    const again = await propose(rig, id, "please fix it still", { replaceDraftId: first.taskId });
    expect(again.res.ok && again.res.result).toMatchObject({ base: "main", baseBy: "lead" });

    await rig.svc.request({ kind: "edit_draft", taskId: first.taskId, base: "next" } as never, LOCAL);
    const kept = await propose(rig, id, "also merge into main.", {
      replaceDraftId: first.taskId,
      base: (m) => ({ branch: "main", quote: "merge into main.", userMessageId: m }),
    });
    expect(kept.res.ok && kept.res.result).toMatchObject({ base: "next", baseBy: "user", baseKept: "next" });
    expect(kept.res.ok && (kept.res.result as { note?: string }).note).toContain("The user picked next on the draft card");
    const quiet = await propose(rig, id, "please fix it again", { replaceDraftId: first.taskId });
    expect(quiet.res.ok && quiet.res.result).toMatchObject({ base: "next", baseBy: "user" });
    expect(quiet.res.ok && (quiet.res.result as { baseKept?: string }).baseKept).toBeUndefined();

    const plain = await propose(rig, id, "no base here", {});
    const replaced = await propose(rig, id, "still none", { replaceDraftId: plain.taskId });
    expect(replaced.res.ok && replaced.res.result).toMatchObject({ base: "development", baseBy: "default" });
  });

  test("a base deleted before Start refuses and leaves the draft", async () => {
    const repo = makeRepo();
    withBranches(repo, "main");
    rig = makeRig({ repo });
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await rig.svc.request({ kind: "edit_draft", taskId, base: "main" } as never, LOCAL);
    git(repo, "branch", "-D", "main");
    await expect(start(taskId)).rejects.toMatchObject({ code: "BASE_NOT_FOUND" });
    expect(task0().state).toBe("draft");
  });

  describe("a project folder on a detached HEAD", () => {
    function detached(): string {
      const repo = makeRepo("main");
      git(repo, "checkout", "-q", "--detach");
      return repo;
    }

    test("a report-only task starts with no base and its worker starts at HEAD", async () => {
      rig = makeRig({ repo: detached() });
      const id = await openLeadRow(rig);
      const { taskId } = await draftTask(rig, id);
      expect(task0().base).toBeUndefined();
      await start(taskId);
      expect(task0().state).toBe("working");
      expect(task0().integration).toBeUndefined();
      const goalId = task0().goals[0]!.id;
      const w = await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Go." });
      expect(w.ok).toBe(true);
      const state = (await rig.call(id, "get_state")) as { ok: true; result: { tasks: { base: unknown }[] } };
      expect(state.result.tasks[0]!.base).toBeNull();
    });

    test("a merge goal is refused on a started task and at Start; integrate has no branch", async () => {
      rig = makeRig({ repo: detached() });
      const id = await openLeadRow(rig);
      const { taskId, msgId } = await draftTask(rig, id);
      await start(taskId);
      const added = await rig.call(id, "add_goal", {
        taskId, title: "Merge", quote: "fix bug number 1", userMessageId: msgId, proof: { kind: "merge" },
      });
      expect(code(added as never)).toBe("BASE_REQUIRED");
      const goalId = task0().goals[0]!.id;
      await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Go." });
      const worker = rig.svc.state().workers[0]!;
      const ctx = (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => void): Promise<void> } }).ctx;
      await ctx.mutate((d) => { d.tasks[0].goals[0].state = "done"; });
      const integ = await rig.call(id, "integrate", { taskId, workerId: worker.sessionId });
      expect(integ.ok).toBe(false);
      if (!integ.ok) expect(integ.error.code).toBe("BASE_REQUIRED");
    });

    test("a draft with a merge goal needs a base at Start, and edit_draft supplies one", async () => {
      const repo = detached();
      git(repo, "branch", "trunk");
      rig = makeRig({ repo });
      const id = await openLeadRow(rig);
      const { taskId } = await propose(rig, id, "please fix it and merge", { proof: { kind: "merge" } });
      expect(task0().base).toBeUndefined();
      await expect(start(taskId)).rejects.toMatchObject({ code: "BASE_REQUIRED" });
      await rig.svc.request({ kind: "edit_draft", taskId, base: "trunk" } as never, LOCAL);
      await start(taskId);
      expect(task0().integration?.base).toBe("trunk");
    });

    test("cancel compares against HEAD, and close keeps a copy with commits", async () => {
      rig = makeRig({ repo: detached() });
      const id = await openLeadRow(rig);
      const { taskId } = await draftTask(rig, id);
      await start(taskId);
      const goalId = task0().goals[0]!.id;
      await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Go." });
      const w = rig.svc.state().workers[0]!;
      commitIn(w.profile.checkoutPath, "b.txt");
      const r = await rig.svc.request({ kind: "cancel_task", taskId, confirmed: false } as never, LOCAL);
      expect(r).toMatchObject({ needsConfirm: true, commits: 1 });
      expect((r as { base?: string }).base).toBeUndefined();
      await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
      const preview = await rig.svc.closePreview(taskId);
      expect(preview.removable).toBe(0);
      expect(preview.kept[0]!.reason).toBe("unmerged");
    });

    test("a clean copy with no commits is removed on close", async () => {
      rig = makeRig({ repo: detached() });
      const id = await openLeadRow(rig);
      const { taskId } = await draftTask(rig, id);
      await start(taskId);
      const goalId = task0().goals[0]!.id;
      await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Go." });
      await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
      expect((await rig.svc.closePreview(taskId)).removable).toBe(1);
    });
  });

  test("get_state reports the base for drafts and started tasks", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const a = await draftTask(rig, id, 1);
    const b = await draftTask(rig, id, 2);
    await start(a.taskId);
    const s = (await rig.call(id, "get_state")) as { ok: true; result: { tasks: { id: string; base: unknown; openQuestions: unknown[] }[] } };
    const byId = new Map(s.result.tasks.map((t) => [t.id, t]));
    expect(byId.get(a.taskId)!.base).toEqual({ branch: "development", by: "default" });
    expect(byId.get(b.taskId)!.base).toEqual({ branch: "development", by: "default" });
    expect(byId.get(a.taskId)!.openQuestions).toEqual([]);
  });

  test("start_worker refuses a baseBranch argument", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await start(taskId);
    const goalId = task0().goals[0]!.id;
    const r = await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "F", instruction: "Go.", baseBranch: "main" });
    expect(code(r as never)).toBe("INVALID_ARGUMENT");
  });

  test("list_branches leaves out agent branches, works for the phone, and reports a git failure", async () => {
    const repo = makeRepo();
    withBranches(repo, "main", "lead/old/x");
    rig = makeRig({ repo });
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await start(taskId);
    const goalId = task0().goals[0]!.id;
    await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "F", instruction: "Go." });
    const wb = rig.svc.state().workers[0]!.branch!;
    const r = (await rig.svc.request({ kind: "list_branches" } as never, REMOTE)) as { branches: string[] };
    expect(r.branches).toContain("main");
    expect(r.branches).toContain("development");
    expect(r.branches).not.toContain(wb);
    expect(r.branches.some((b) => b.startsWith("lead/"))).toBe(false);
    rig.cleanup();

    rig = makeRig({ git: async () => ({ exitCode: 128, stdout: "", stderr: "boom" }) as never });
    expect(await rig.svc.request({ kind: "list_branches" } as never, LOCAL)).toEqual({ branches: [], readFailed: true });
  });

  test("the cancel confirmation carries the base", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await start(taskId);
    const goalId = task0().goals[0]!.id;
    await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "F", instruction: "Go." });
    commitIn(rig.svc.state().workers[0]!.profile.checkoutPath, "b.txt");
    const r = await rig.svc.request({ kind: "cancel_task", taskId, confirmed: false } as never, LOCAL);
    expect(r).toMatchObject({ needsConfirm: true, base: "development" });
    const lead = await rig.call(id, "change_task", { taskId, op: "cancel" });
    expect(lead.ok).toBe(false);
    if (lead.ok) return;
    expect(lead.error.detail).toMatchObject({ base: "development" });
    const item = rig.svc.state().needsYou.find((n) => n.kind === "cancel_confirm" && !n.resolvedAt)!;
    expect(item.detail).toMatchObject({ base: "development" });
  });

  test("stopping an agent resolves its open questions and leaves another agent's", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await start(taskId);
    const goalId = task0().goals[0]!.id;
    await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "F", instruction: "Go." });
    const workerId = rig.svc.state().workers[0]!.sessionId;
    const otherId = "22222222-2222-4222-8222-222222222222";
    const ctx = (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => void): Promise<void> } }).ctx;
    await ctx.mutate((d) => {
      d.needsYou.push({ id: "11111111-1111-4111-8111-111111111111", taskId, workerId, kind: "worker_question", since: 1, detail: {} });
      d.needsYou.push({ id: "33333333-3333-4333-8333-333333333333", taskId, workerId: otherId, kind: "worker_question", since: 2, detail: {} });
    });
    const s = (await rig.call(id, "get_state")) as { ok: true; result: { tasks: { openQuestions: { needsYouId: string; workerId: string; since: number; waitsOn: string }[] }[] } };
    expect(s.result.tasks[0]!.openQuestions).toEqual([
      { needsYouId: "11111111-1111-4111-8111-111111111111", workerId, since: 1, waitsOn: "user" },
      { needsYouId: "33333333-3333-4333-8333-333333333333", workerId: otherId, since: 2, waitsOn: "user" },
    ]);
    // stop_worker resolves only the stopped agent's cards; cancel would sweep the whole task.
    const stopped = await rig.call(id, "stop_worker", { workerId });
    expect(stopped.ok).toBe(true);
    const questions = rig.svc.state().needsYou.filter((n) => n.kind === "worker_question");
    expect(questions.find((n) => n.workerId === workerId)!.resolvedAt).toBeDefined();
    expect(questions.find((n) => n.workerId === otherId)!.resolvedAt).toBeUndefined();
  });
});

