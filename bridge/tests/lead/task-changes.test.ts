import { afterEach, describe, expect, setDefaultTimeout, test } from "bun:test";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { STREAM_PROJECT_BRIDGE_RECORD_MAX_BYTES } from "antgrid-wire";
import { CHANGES_LIST_MAX, changesPath, changesView, readChanges } from "../../src/lead/changes";
import { LeadActionSchema, LeadChangeDiffReplySchema, LeadChangesReplySchema, type LeadStoreState } from "../../src/lead/contracts";
import { LeadRequestReplay } from "../../src/lead/core-binding";
import type { LeadCtx } from "../../src/lead/service";
import { addProjectWorker, commitIn, git, LOCAL, makeRepo, makeRig, openLeadRow, provenTask, REMOTE, until, type Rig } from "./support";

setDefaultTimeout(60_000);

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;
const mutate = (fn: (d: LeadStoreState) => void) => ctxOf().mutate(fn);
const taskOf = (taskId: string) => rig.svc.state().tasks.find((t) => t.id === taskId)!;
const numbers = (taskId: string) => {
  const c = taskOf(taskId).changes;
  return c && { files: c.files, additions: c.additions, deletions: c.deletions };
};
const ask = (action: Record<string, unknown>, who = LOCAL) => rig.svc.request(action as never, who);
const list = async (taskId: string, who = LOCAL) => LeadChangesReplySchema.parse(await ask({ kind: "get_changes", taskId }, who));
const paths = async (taskId: string) => (await list(taskId)).files.map((f) => f.path);
async function diff(taskId: string, path: string, who = LOCAL) {
  const fileId = (await list(taskId)).files.find((f) => f.path === path)!.id;
  return LeadChangeDiffReplySchema.parse(await ask({ kind: "get_change_diff", taskId, fileId }, who));
}

/** What was kept at the moment each report was queued for the orchestrator. */
function watchReports(taskId: string): { files: number | undefined; saved: number }[] {
  const seen: { files: number | undefined; saved: number }[] = [];
  const ctx = ctxOf();
  const queue = ctx.queueLead.bind(ctx);
  ctx.queueLead = (kind, text, ids, needs) => {
    if (kind === "lead-report") {
      const kept = readChanges(rig.abDir, "p", taskId);
      seen.push({ files: taskOf(taskId).changes?.files, saved: Object.keys(kept?.copies ?? {}).length });
    }
    queue(kind, text, ids, needs);
  };
  return seen;
}

async function turn(workerId: string, info: Record<string, unknown> = {}): Promise<void> {
  const end = { stopReason: "end_turn", reportTail: "bun test passes.", at: Date.now(), ...info } as never;
  rig.svc.onWorkerTurnEnding(workerId, end);
  rig.svc.onWorkerTurnEnd(workerId, end);
  await until(() => !ctxOf().reportsPending.get(workerId), "the turn end", 30_000);
}

async function started(repo?: string) {
  rig = makeRig(repo === undefined ? {} : { repo });
  const p = await provenTask(rig, { merge: false });
  return { ...p, reports: watchReports(p.taskId) };
}

/** A second agent of the task, in a copy of its own. */
async function secondAgent(taskId: string): Promise<string> {
  const copy = join(rig.abDir, "wt", "second");
  git(rig.repo, "worktree", "add", "-q", "-b", "second", copy);
  await mutate((d) => {
    const first = d.workers.find((w) => w.taskId === taskId)!;
    d.workers.push({ ...first, sessionId: "w2", name: "Second", branch: "second", profile: { ...first.profile, checkoutPath: copy } });
  });
  rig.rows.set("w2", { id: "w2", name: "Second", tool: "claude-code", leadTaskId: taskId } as never);
  return copy;
}

describe("a turn end", () => {
  test("saves the copy's changes before the report is queued, and a later commit adds to them", async () => {
    const t = await started();
    commitIn(t.copy, "one.txt", "1\n2\n");
    const before = Date.now();
    await turn(t.workerId);
    expect(t.reports).toEqual([{ files: 1, saved: 1 }]);
    expect(numbers(t.taskId)).toEqual({ files: 1, additions: 2, deletions: 0 });
    expect(t.task().changes!.at).toBeGreaterThanOrEqual(before);
    expect(rig.svc.wire().tasks[0]).toMatchObject({ changes: t.task().changes });
    const first = (await list(t.taskId)).files[0]!;

    commitIn(t.copy, "two.txt", "x\n");
    await turn(t.workerId);
    expect(numbers(t.taskId)).toEqual({ files: 2, additions: 3, deletions: 0 });
    expect((await list(t.taskId)).files[0]).toEqual(first);
    expect(await diff(t.taskId, "two.txt")).toMatchObject({ path: "two.txt", diff: expect.stringContaining("+x") });
    expect(rig.errors).toEqual([]);
  });

  test("works nothing out while nothing happened in the copy", async () => {
    const t = await started();
    commitIn(t.copy, "one.txt");
    await turn(t.workerId);
    const at = t.task().changes!.at;
    await Bun.sleep(5);
    await turn(t.workerId);
    expect(t.task().changes!.at).toBe(at);
  });

  test("an agent that committed nothing has no changes", async () => {
    const t = await started();
    await turn(t.workerId);
    expect(numbers(t.taskId)).toEqual({ files: 0, additions: 0, deletions: 0 });
    expect(await list(t.taskId)).toEqual({ files: [], totals: { files: 0, additions: 0, deletions: 0 }, notListed: 0 });
  });

  test("counts commits made on another branch when the agent came back to its own", async () => {
    const t = await started();
    await turn(t.workerId);
    expect(numbers(t.taskId)).toMatchObject({ files: 0 });
    git(t.copy, "checkout", "-q", "-b", "side");
    commitIn(t.copy, "one.txt");
    git(t.copy, "checkout", "-q", "-");
    await turn(t.workerId);
    expect(await paths(t.taskId)).toEqual(["one.txt"]);
    expect(numbers(t.taskId)).toMatchObject({ files: 1 });
  });

  test("\"no files\" ends with a commit that cannot be worked out", async () => {
    const t = await started();
    await turn(t.workerId);
    expect(numbers(t.taskId)).toMatchObject({ files: 0 });
    // Squash-merged and its branch deleted, which looks the same as undone.
    git(rig.repo, "merge", "-q", "--squash", commitIn(t.copy, "one.txt"));
    git(rig.repo, "-c", "user.email=t@e.com", "-c", "user.name=t", "commit", "-q", "-m", "squashed");
    const branch = git(t.copy, "branch", "--show-current");
    git(t.copy, "checkout", "-q", "--detach", "development");
    git(t.copy, "branch", "-q", "-D", branch);
    await turn(t.workerId);
    expect(t.task().changes).toBeUndefined();

    await secondAgent(t.taskId);
    await turn("w2");
    expect(t.task().changes).toBeUndefined();
  });

  test("numbers lost before they were stored are summed again", async () => {
    const t = await started();
    commitIn(t.copy, "one.txt");
    await turn(t.workerId);
    await mutate((d) => { delete d.tasks[0]!.changes; });
    await turn(t.workerId);
    expect(numbers(t.taskId)).toMatchObject({ files: 1 });
  });

  test("leaves out a shared branch the agent merged into its copy", async () => {
    const t = await started();
    git(rig.repo, "checkout", "-q", "-b", "shared");
    commitIn(rig.repo, "theirs.txt");
    git(rig.repo, "checkout", "-q", "development");
    commitIn(t.copy, "mine.txt");
    git(t.copy, "merge", "-q", "--no-edit", "shared");
    await turn(t.workerId);
    expect(await paths(t.taskId)).toEqual(["mine.txt"]);
    expect(numbers(t.taskId)).toMatchObject({ files: 1 });
  });

  test("a failed turn counts what it committed", async () => {
    const t = await started();
    commitIn(t.copy, "mine.txt");
    await turn(t.workerId, { stopReason: "error", error: { category: "unknown", message: "boom" } });
    expect(numbers(t.taskId)).toMatchObject({ files: 1 });
  });

  test("two agents ending turns at once lose neither's changes", async () => {
    const t = await started();
    const other = await secondAgent(t.taskId);
    commitIn(t.copy, "one.txt");
    commitIn(other, "two.txt");
    await Promise.all([turn(t.workerId), turn("w2")]);
    expect(await paths(t.taskId)).toEqual(["one.txt", "two.txt"]);
    expect(numbers(t.taskId)).toMatchObject({ files: 2, additions: 2 });
  });

  test("\"no files\" waits until every copy has been read", async () => {
    const t = await started();
    await secondAgent(t.taskId);
    await turn(t.workerId);
    expect(t.task().changes).toBeUndefined();
    await turn("w2");
    expect(numbers(t.taskId)).toEqual({ files: 0, additions: 0, deletions: 0 });
  });

  test("a replacement agent in the same copy keeps the one set of changes", async () => {
    const t = await started();
    commitIn(t.copy, "one.txt");
    await turn(t.workerId);
    await mutate((d) => {
      const old = d.workers[0]!;
      d.workers.push({ ...old, sessionId: "fresh", name: "Fresh", lastHeadSha: undefined });
      old.wantRunning = false;
      old.gone = true;
    });
    commitIn(t.copy, "two.txt");
    await turn("fresh");
    expect(Object.keys(readChanges(rig.abDir, "p", t.taskId)!.copies)).toEqual([t.copy]);
    expect(numbers(t.taskId)).toMatchObject({ files: 2 });
  });

  test("a copy that is gone costs neither the report nor what was known", async () => {
    const t = await started();
    commitIn(t.copy, "one.txt");
    await turn(t.workerId);
    const known = t.task().changes;
    rmSync(t.copy, { recursive: true, force: true });
    await turn(t.workerId);
    expect(t.reports).toHaveLength(2);
    expect(t.task().changes).toEqual(known);
  });

  test("a file that cannot be written leaves the changes unknown and is tried again", async () => {
    const t = await started();
    const folder = dirname(changesPath(rig.abDir, "p", t.taskId)!);
    mkdirSync(dirname(folder), { recursive: true });
    writeFileSync(folder, "in the way");
    commitIn(t.copy, "one.txt");
    await turn(t.workerId);
    expect(t.reports).toHaveLength(1);
    expect(t.task().changes).toBeUndefined();
    await expect(list(t.taskId)).rejects.toMatchObject({ code: "CHANGES_NOT_FOUND" });
    rmSync(folder);
    await turn(t.workerId);
    expect(numbers(t.taskId)).toMatchObject({ files: 1 });
  });

  test("a project in a subfolder of its repository has that folder's paths", async () => {
    const root = makeRepo();
    mkdirSync(join(root, "app"));
    commitIn(root, "app/seed.txt");
    const t = await started(join(root, "app"));
    mkdirSync(join(t.copy, "app"), { recursive: true });
    commitIn(t.copy, "app/inside.txt", "in\n");
    commitIn(t.copy, "outside.txt");
    await turn(t.workerId);
    expect(await paths(t.taskId)).toEqual(["inside.txt"]);
    expect(await diff(t.taskId, "inside.txt")).toMatchObject({ diff: expect.stringContaining("+++ b/inside.txt") });
    rmSync(root, { recursive: true, force: true });
  });

  test("commits outside a subfolder project's folder are unknown, not \"no files\"", async () => {
    const root = makeRepo();
    mkdirSync(join(root, "app"));
    commitIn(root, "app/seed.txt");
    const t = await started(join(root, "app"));
    await turn(t.workerId);
    expect(numbers(t.taskId)).toMatchObject({ files: 0 });
    commitIn(t.copy, "outside.txt");
    await turn(t.workerId);
    expect(t.task().changes).toBeUndefined();
    commitIn(t.copy, "app/inside.txt");
    await turn(t.workerId);
    expect(await paths(t.taskId)).toEqual(["inside.txt"]);
    git(t.copy, "reset", "-q", "--hard", "HEAD~1");
    await turn(t.workerId);
    expect(t.task().changes).toBeUndefined();
    rmSync(root, { recursive: true, force: true });
  });

  test("a task without a branch has none", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msgId = String((await ask({ kind: "say", text: "look into the flaky login test, change nothing" })).messageId);
    const made = await rig.call(id, "create_task", {
      title: "Flaky login", short: "Flaky", areas: ["auth"], userMessageIds: [msgId], noBranch: true,
      goals: [{ title: "Find the cause", quote: "flaky login test", userMessageId: msgId, proof: { kind: "report" }, expects: "the cause" }],
    });
    if (!made.ok) throw new Error(JSON.stringify(made));
    const taskId = String((made.result as { taskId: string }).taskId);
    await ask({ kind: "start_task", taskId });
    await addProjectWorker(rig, taskId, { running: true });
    commitIn(rig.repo, "users.txt");
    await turn("pw1");
    expect(taskOf(taskId).changes).toBeUndefined();
    expect(readChanges(rig.abDir, "p", taskId)).toBeUndefined();
    await expect(list(taskId)).rejects.toMatchObject({ code: "CHANGES_NOT_FOUND" });
  });
});

describe("reading the changes", () => {
  async function committed() {
    const t = await started();
    commitIn(t.copy, "mine.txt", "a\n");
    await turn(t.workerId);
    return t;
  }

  test("after the task is closed and its copy removed, from here or from a phone", async () => {
    const t = await committed();
    const done = await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "fixed", citation: "bun test passes." });
    expect(done.ok).toBe(true);
    await ask({ kind: "close_task", taskId: t.taskId });
    rmSync(t.copy, { recursive: true, force: true });
    git(rig.repo, "worktree", "prune");
    const page = (await ask({ kind: "list_done" })) as unknown as { rows: Record<string, unknown>[] };
    expect(page.rows[0]).toMatchObject({ id: t.taskId, changes: { files: 1, additions: 1, deletions: 0 } });
    await mutate((d) => { d.tasks = []; d.workers = []; });
    expect((await list(t.taskId, REMOTE)).totals).toEqual({ files: 1, additions: 1, deletions: 0 });
    expect(await diff(t.taskId, "mine.txt", REMOTE)).toMatchObject({ path: "mine.txt", diff: expect.stringContaining("+a") });
  });

  test("refuses unknown ids, and a commit git no longer has", async () => {
    const t = await committed();
    const fileId = (await list(t.taskId)).files[0]!.id;
    const open = (taskId: string, id: string) => ask({ kind: "get_change_diff", taskId, fileId: id });
    await expect(list("nope")).rejects.toMatchObject({ code: "CHANGES_NOT_FOUND" });
    await expect(list("../x")).rejects.toMatchObject({ code: "CHANGES_NOT_FOUND" });
    await expect(open("nope", fileId)).rejects.toMatchObject({ code: "CHANGES_NOT_FOUND" });
    await expect(open(t.taskId, "mine.txt")).rejects.toMatchObject({ code: "CHANGES_NOT_FOUND" });
    const kept = readChanges(rig.abDir, "p", t.taskId)!;
    Object.values(kept.copies)[0]!.ranges[0]!.to = "1".repeat(40);
    writeFileSync(changesPath(rig.abDir, "p", t.taskId)!, JSON.stringify(kept));
    await expect(open(t.taskId, fileId)).rejects.toMatchObject({ code: "CHANGES_GONE" });
    rmSync(join(rig.repo, ".git"), { recursive: true, force: true });
    await expect(open(t.taskId, fileId)).rejects.toMatchObject({ code: "CHANGES_FAILED" });
  });

  test("takes a task and a file id, never a path or a commit", () => {
    const open = { kind: "get_change_diff", taskId: "t", fileId: "f" };
    expect(LeadActionSchema.safeParse(open).success).toBe(true);
    expect(LeadActionSchema.safeParse({ ...open, path: "a.txt" }).success).toBe(false);
    expect(LeadActionSchema.safeParse({ kind: "get_changes", taskId: "t", sha: "abcd" }).success).toBe(false);
  });

  test("a full list of long paths fits one record", () => {
    const long = `${"folder-name-é/".repeat(70)}`;
    const files = Array.from({ length: CHANGES_LIST_MAX }, (_, i) => ({
      path: `${long}new${i}`, oldPath: `${long}old${i}`, status: "R" as const, additions: 1_000_000, deletions: 1_000_000,
    }));
    const listed = changesView({ copies: { c: { ranges: [{ from: null, to: "a".repeat(40), files }] } } });
    expect(listed.files).toHaveLength(CHANGES_LIST_MAX);
    expect(Buffer.byteLength(JSON.stringify(listed))).toBeLessThan(STREAM_PROJECT_BRIDGE_RECORD_MAX_BYTES / 4);
  });

  test("is not held for replay", async () => {
    const replay = new LeadRequestReplay();
    let runs = 0;
    const run = (kind: string) => replay.run("c", "r", async () => ({ ok: true, result: { n: ++runs } }), kind);
    for (const kind of ["get_changes", "get_change_diff"]) {
      await run(kind);
      await run(kind);
    }
    expect(runs).toBe(4);
  });

  test("tells the orchestrator nothing new", async () => {
    const t = await committed();
    expect(t.task().changes).toBeDefined();
    const reads = [
      await rig.call(t.id, "get_state", {}),
      await rig.call(t.id, "get_state", { taskIds: [t.taskId] }),
      await rig.call(t.id, "get_state", { search: "login" }),
    ];
    expect(reads.every((r) => r.ok)).toBe(true);
    const told = JSON.stringify(reads) + rig.injected.map((l) => l.text).join("\n");
    expect(told).not.toContain("additions");
    expect(told).not.toContain("mine.txt");
  });
});
