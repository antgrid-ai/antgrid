import { afterEach, expect, test } from "bun:test";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { defaultLeadGit, type LeadGit } from "../../src/lead/contracts";
import type { GitRun } from "../../src/git-spawn";
import { LOCAL, PASSING, commitIn, fakeProofRun, git, makeRig, proofSeams, provenTask, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

type Handler = (cwd: string, args: string[]) => Promise<GitRun | undefined> | GitRun | undefined;

function spyGit(handler?: { current: Handler | undefined }) {
  const calls: string[][] = [];
  const run: LeadGit = async (cwd, args) => {
    calls.push(args);
    const out = await handler?.current?.(cwd, args);
    return out ?? defaultLeadGit(cwd, args);
  };
  return { calls, run };
}

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error!.code);
const events = () => rig.injected.map((l) => l.text).join("\n");
const ctxOf = () => (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => unknown, o?: unknown): Promise<unknown> } }).ctx;
const needs = (kind: string) => rig.svc.state().needsYou.filter((n) => n.kind === kind && n.resolvedAt === undefined);

interface Setup {
  runner?: ReturnType<typeof fakeProofRun>;
  handler?: { current: Handler | undefined };
  lock?: (fn: () => Promise<unknown>) => Promise<unknown>;
}

async function ready(setup: Setup = {}) {
  const runner = setup.runner ?? fakeProofRun();
  const spy = spyGit(setup.handler);
  rig = makeRig({
    ...proofSeams(runner),
    git: spy.run,
    worktrees: {
      recordFor: async (_p, id) => rig.records.get(id),
      remove: async ({ checkoutId }) => void rig.records.delete(checkoutId),
      withProjectLock: (_p, fn) => (setup.lock ? (setup.lock(fn) as never) : fn()),
    },
  });
  const t = await provenTask(rig);
  commitIn(t.copy, "work.txt");
  return { runner, spy, ...t };
}

async function proven(setup: Setup = {}) {
  const t = await ready(setup);
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => rig.svc.state().evidence.length >= 1 && t.task().busy === undefined, "the proof run");
  const done = await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" });
  if (!done.ok) throw new Error(`mark_goal_done refused: ${JSON.stringify(done)}`);
  return t;
}

const integrate = (t: { id: string; taskId: string; workerId: string }) =>
  rig.call(t.id, "integrate", { taskId: t.taskId, workerId: t.workerId });

test("integrate refuses GOALS_OPEN while a commands goal is not fresh", async () => {
  const t = await ready();
  const r = await integrate(t);
  expect(code(r as never)).toBe("GOALS_OPEN");
  expect(!r.ok && r.error.detail).toEqual({ goalIds: [t.goalId] });
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => t.task().busy === undefined, "the proof run");
  commitIn(t.copy, "later.txt");
  expect(code((await integrate(t)) as never)).toBe("GOALS_OPEN");
});

test("integrate refuses BRANCH_BEHIND_BASE synchronously", async () => {
  const t = await proven();
  commitIn(rig.repo, "base-only.txt");
  const r = await integrate(t);
  expect(code(r as never)).toBe("BRANCH_BEHIND_BASE");
  expect(t.task().busy).toBeUndefined();
});

test("base moved by another task's merge returns base_moved and raises no needs-you", async () => {
  const t = await proven();
  const tip = commitIn(rig.repo, "other-task.txt");
  await ctxOf().mutate((d) => {
    d.tasks.push({ ...structuredClone(d.tasks[0]), id: "other", title: "Other task", closedAt: undefined, integration: { base: "development", state: "merged", mergedSha: tip } });
  });
  const r = await integrate(t);
  expect(r.ok && (r.result as { status: string }).status).toBe("base_moved");
  expect(rig.svc.state().needsYou.filter((n) => n.kind === "base_blocked")).toHaveLength(0);
  expect(t.task().busy).toBeUndefined();
  expect(events()).toContain('The copy for task "Fix login" must contain the new development again');
});

test("integrate refuses TASK_BUSY under another claim", async () => {
  const t = await proven();
  await ctxOf().mutate((d) => (d.tasks[0].busy = { op: "close_task", attemptId: "x", since: 1 }));
  expect(code((await integrate(t)) as never)).toBe("TASK_BUSY");
});

test("the claim is written durably before any git write", async () => {
  const handler: { current: Handler | undefined } = { current: undefined };
  const t = await proven({ handler });
  let seen: any;
  handler.current = (_cwd, args) => {
    if (args[0] === "merge") seen = JSON.parse(readFileSync(join(rig.abDir, "agents", "p", "lead.json"), "utf8")).tasks[0];
    return undefined;
  };
  expect((await integrate(t)).ok).toBe(true);
  await until(() => t.task().integration?.state === "merged", "the merge");
  expect(seen.busy.op).toBe("integrate");
  expect(seen.integration).toMatchObject({ state: "running", expectedBaseSha: expect.any(String), branchSha: expect.any(String) });
  await until(() => t.task().busy === undefined, "the final check");
});

test("dirty project folder raises base_blocked BASE_DIRTY and Retry merges after cleaning", async () => {
  const t = await proven();
  writeFileSync(join(rig.repo, "stray.txt"), "x");
  expect((await integrate(t)).ok).toBe(true);
  await until(() => needs("base_blocked").length === 1, "the card");
  expect(needs("base_blocked")[0]!.detail).toEqual({ reason: "BASE_DIRTY" });
  expect(t.task().integration).toMatchObject({ state: "refused", refusedCode: "BASE_DIRTY" });
  expect(t.task().busy).toBeUndefined();
  expect(events()).toContain("Antgrid could not merge task");

  rmSync(join(rig.repo, "stray.txt"));
  await rig.svc.request({ kind: "answer_needs_you", needsYouId: needs("base_blocked")[0]!.id, choice: "retry" } as never, LOCAL);
  await until(() => t.task().integration?.state === "merged", "the retried merge");
  expect(needs("base_blocked")).toHaveLength(0);
  expect(git(rig.repo, "rev-parse", "HEAD")).toBe(git(t.copy, "rev-parse", "HEAD"));
  // The merge starts a final check in the background; cleanup must not race its copy.
  await until(() => t.task().integration?.finalCheck !== "running", "the final check", 20_000);
});

test("an index.lock that stays raises base_blocked busy", async () => {
  const t = await proven();
  writeFileSync(join(rig.repo, ".git", "index.lock"), "");
  expect((await integrate(t)).ok).toBe(true);
  await until(() => needs("base_blocked").length === 1, "the card");
  expect(needs("base_blocked")[0]!.detail).toEqual({ reason: "busy" });
  rmSync(join(rig.repo, ".git", "index.lock"));
});

test("a partial merge sets detail.partial on the card", async () => {
  const handler: { current: Handler | undefined } = { current: undefined };
  const t = await proven({ handler });
  handler.current = (cwd, args) => {
    if (args[0] !== "merge") return undefined;
    writeFileSync(join(cwd, "half.txt"), "half");
    return { exitCode: 1, stdout: "", stderr: "boom" };
  };
  await integrate(t);
  await until(() => needs("base_blocked").length === 1, "the card");
  expect(needs("base_blocked")[0]!.detail).toEqual({ reason: "INTEGRATE_FAILED", partial: true });
  expect(t.task().integration).toMatchObject({ state: "failed", partial: true });
});

test("success records the merge, emits integrated and starts the final check", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  const runner = fakeProofRun();
  const t = await proven({ runner });
  const base = git(rig.repo, "rev-parse", "HEAD");
  const notices: unknown[] = [];
  rig.svc.onNotice((n) => notices.push(n));
  runner.answer.current = async () => (await gate, PASSING);
  expect((await integrate(t)).ok).toBe(true);
  await until(() => t.task().busy?.op === "final_check", "the final check to start");
  const rec = t.task().integration!;
  expect(rec).toMatchObject({ state: "merged", mode: "ff_in_folder", preMergeBaseSha: base, mergedSha: git(t.copy, "rev-parse", "HEAD"), finalCheck: "running" });
  expect(notices).toEqual([{ kind: "integrated", taskId: t.taskId, sha: rec.mergedSha }]);
  expect(t.task().history.some((h) => h.kind === "integrated")).toBe(true);
  expect(events()).toContain("is merged into development at");
  release();
  await until(() => t.task().busy === undefined, "the final check");
});

test("final-check pass marks the merge goal and task done", async () => {
  const t = await proven();
  await integrate(t);
  await until(() => t.task().state === "done", "the task to finish");
  const sha = git(t.copy, "rev-parse", "HEAD");
  const merge = t.task().goals.find((g) => g.proof.kind === "merge")!;
  expect(merge).toMatchObject({ state: "done", proofLine: `merge commit ${sha.slice(0, 7)} on development` });
  expect(t.task().integration!.finalCheck).toBe("passed");
  expect(t.task().busy).toBeUndefined();
  const row = rig.svc.state().evidence.find((e) => e.kind === "final_check")!;
  expect(row).toMatchObject({ command: "bun test", exitCode: 0, sha, branch: "development" });
  expect(t.task().finalCheck).toEqual([{ evidenceId: row.id }]);
  expect(events()).toContain('Task "Fix login" is done.');
  expect(existsSync(join(rig.abDir, "lead-verify", "p", `${t.taskId}-${sha.slice(0, 8)}`))).toBe(false);
});

test("final-check failure leaves the merge and raises base_blocked; Retry on it is INVALID_ARGUMENT", async () => {
  const runner = fakeProofRun();
  const t = await proven({ runner });
  runner.answer.current = { exitCode: 1, tail: "1 fail" };
  await integrate(t);
  await until(() => needs("base_blocked").length === 1, "the card");
  expect(needs("base_blocked")[0]!.detail).toEqual({ reason: "final_check_failed" });
  expect(t.task().integration).toMatchObject({ state: "merged", finalCheck: "failed" });
  expect(t.task().state).toBe("working");
  expect(t.task().goals.find((g) => g.proof.kind === "merge")!.state).not.toBe("done");
  await expect(
    rig.svc.request({ kind: "answer_needs_you", needsYouId: needs("base_blocked")[0]!.id, choice: "retry" } as never, LOCAL),
  ).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
});

test("a final-check copy that cannot be created raises final_check_blocked and Retry runs it again", async () => {
  const handler: { current: Handler | undefined } = { current: undefined };
  const t = await proven({ handler });
  handler.current = (_cwd, args) =>
    args[0] === "worktree" && args[1] === "add" && args.includes("--detach") ? { exitCode: 128, stdout: "", stderr: "fatal: nope" } : undefined;
  await integrate(t);
  await until(() => needs("final_check_blocked").length === 1, "the card");
  expect(t.task().integration!.finalCheck).toBe("blocked");
  expect(t.task().busy).toBeUndefined();
  expect(events()).toContain("could not set up the final check");

  handler.current = undefined;
  await rig.svc.request({ kind: "answer_needs_you", needsYouId: needs("final_check_blocked")[0]!.id, choice: "retry" } as never, LOCAL);
  await until(() => t.task().state === "done", "the retried check");
  expect(needs("final_check_blocked")).toHaveLength(0);
});

test("a task cancelled during the merge is not marked merged", async () => {
  const handler: { current: Handler | undefined } = { current: undefined };
  const t = await proven({ handler });
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  let reached!: () => void;
  const at = new Promise<void>((r) => (reached = r));
  handler.current = async (_cwd, args) => {
    if (args[0] === "merge") {
      reached();
      await gate;
    }
    return undefined;
  };
  await integrate(t);
  await at;
  await ctxOf().mutate((d) => {
    d.tasks[0].state = "cancelled";
    delete d.tasks[0].busy;
  });
  release();
  await until(() => t.task().history.some((h) => h.kind === "integrated"), "the after-change history line");
  expect(t.task().integration!.state).not.toBe("merged");
  expect(t.task().history.find((h) => h.kind === "integrated")!.text).toContain("after the task changed");
  expect(needs("base_blocked")).toHaveLength(0);
});

test("a hook added during a proof blocks integrate with GIT_SETTINGS_CHANGED until Retry", async () => {
  const runner = fakeProofRun();
  const t = await ready({ runner });
  runner.answer.current = async () => {
    mkdirSync(join(rig.repo, ".git", "hooks"), { recursive: true });
    writeFileSync(join(rig.repo, ".git", "hooks", "pre-push"), "#!/bin/sh\n");
    return PASSING;
  };
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => needs("base_blocked").length === 1 && t.task().busy === undefined, "the settings card");
  expect(needs("base_blocked")[0]!.detail).toEqual({ reason: "git_settings_changed" });
  expect(rig.svc.state().evidence[0]!.cleanTree).toBe(false);
  expect(events()).toContain("tree not clean");

  expect(code((await integrate(t)) as never)).toBe("GIT_SETTINGS_CHANGED");
  await rig.svc.request({ kind: "answer_needs_you", needsYouId: needs("base_blocked")[0]!.id, choice: "retry" } as never, LOCAL);
  expect(needs("base_blocked")).toHaveLength(0);
  expect(code((await integrate(t)) as never)).toBe("GOALS_OPEN");
});

test("integrate holds the worktree lock and not the store lock", async () => {
  const log: string[] = [];
  const handler: { current: Handler | undefined } = { current: undefined };
  const t = await proven({
    handler,
    lock: async (fn) => {
      log.push("lock");
      try {
        return await fn();
      } finally {
        log.push("unlock");
      }
    },
  });
  let storeFree = false;
  handler.current = async (_cwd, args) => {
    if (args[0] === "merge") {
      log.push("merge");
      storeFree = await Promise.race([ctxOf().mutate(() => undefined).then(() => true), new Promise<boolean>((r) => setTimeout(() => r(false), 500))]);
    }
    return undefined;
  };
  await integrate(t);
  await until(() => t.task().integration?.state === "merged", "the merge");
  expect(storeFree).toBe(true);
  const at = log.indexOf("merge");
  expect(log.slice(0, at).filter((x) => x === "lock").length).toBeGreaterThan(log.slice(0, at).filter((x) => x === "unlock").length);
  await until(() => t.task().busy === undefined, "the final check");
});

const raiseSettingsCard = () =>
  ctxOf().mutate((d) => {
    d.needsYou.push({ id: "ny-settings", taskId: d.tasks[0].id, kind: "base_blocked", since: 1, detail: { reason: "git_settings_changed" } });
  });

test("a refusal or a later merge leaves the git-settings card for the user", async () => {
  const handler: { current: Handler | undefined } = { current: undefined };
  const t = await proven({ handler });
  writeFileSync(join(rig.repo, "stray.txt"), "x");
  let raised = false;
  handler.current = async () => {
    if (!raised && t.task().busy?.op === "integrate") {
      raised = true;
      await raiseSettingsCard();
    }
    return undefined;
  };
  expect((await integrate(t)).ok).toBe(true);
  await until(() => t.task().integration?.state === "refused", "the refusal");
  expect(needs("base_blocked").map((n) => n.detail?.reason).sort()).toEqual(["BASE_DIRTY", "git_settings_changed"]);
});

test("a git-settings card raised while the claim was being prepared stops the claim", async () => {
  const handler: { current: Handler | undefined } = { current: undefined };
  const t = await proven({ handler });
  let raised = false;
  handler.current = async (_cwd, args) => {
    if (!raised && args[0] === "merge-base") {
      raised = true;
      await raiseSettingsCard();
    }
    return undefined;
  };
  expect(code((await integrate(t)) as never)).toBe("GIT_SETTINGS_CHANGED");
  expect(t.task().integration?.state).not.toBe("running");
  expect(t.task().busy).toBeUndefined();
});

test("a goal reopened while the claim was being prepared stops the claim", async () => {
  const handler: { current: Handler | undefined } = { current: undefined };
  const t = await proven({ handler });
  let reopened = false;
  handler.current = async (_cwd, args) => {
    if (!reopened && args[0] === "merge-base") {
      reopened = true;
      await rig.svc.request({ kind: "reopen_goal", goalId: t.goalId } as never, LOCAL);
    }
    return undefined;
  };
  expect(code((await integrate(t)) as never)).toBe("GOALS_OPEN");
  expect(t.task().integration?.state).not.toBe("running");
  expect(t.task().busy).toBeUndefined();
});

test("a commit landing between the freshness check and the tip read is refused", async () => {
  const handler: { current: Handler | undefined } = { current: undefined };
  const t = await proven({ handler });
  let moved = false;
  handler.current = (_cwd, args) => {
    if (!moved && args[0] === "merge-base") {
      moved = true;
      commitIn(t.copy, "sneaky.txt");
    }
    return undefined;
  };
  expect(code((await integrate(t)) as never)).toBe("PROOF_STALE");
  expect(t.task().integration?.state).not.toBe("running");
  expect(t.task().busy).toBeUndefined();
});

test("a merge by the lead clears the blocked-merge card it never answered", async () => {
  const t = await proven();
  writeFileSync(join(rig.repo, "stray.txt"), "x");
  expect((await integrate(t)).ok).toBe(true);
  await until(() => needs("base_blocked").length === 1, "the card");
  rmSync(join(rig.repo, "stray.txt"));
  expect((await integrate(t)).ok).toBe(true);
  await until(() => t.task().state === "done", "the final check");
  expect(needs("base_blocked")).toHaveLength(0);
  expect(needs("final_check_blocked")).toHaveLength(0);
});

test("a failing proof that lands while the claim is being prepared stops the claim", async () => {
  const runner = fakeProofRun();
  let hook: ((args: string[]) => Promise<void>) | undefined;
  const run: LeadGit = async (cwd, args) => {
    if (hook) await hook(args);
    return defaultLeadGit(cwd, args);
  };
  rig = makeRig({
    ...proofSeams(runner),
    git: run,
    worktrees: {
      recordFor: async (_p, id) => rig.records.get(id),
      remove: async ({ checkoutId }) => void rig.records.delete(checkoutId),
      withProjectLock: (_p, fn) => fn(),
    },
  });
  const t = await provenTask(rig);
  commitIn(t.copy, "work.txt");
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => rig.svc.state().evidence.length >= 1 && t.task().busy === undefined, "the proof run");
  expect((await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" })).ok).toBe(true);

  // The third read of the worker branch after merge-base is the last freshness
  // read before the claim; a failing run lands right after it.
  let afterMergeBase = false;
  let branchReads = 0;
  let fired = false;
  hook = async (args) => {
    if (fired) return;
    if (args[0] === "merge-base") afterMergeBase = true;
    if (!afterMergeBase || args.includes("refs/heads/" + t.task().integration?.base)) return;
    if (args[0] === "rev-parse" && args.some((a) => a.startsWith("refs/heads/")) && ++branchReads === 3) {
      fired = true;
      runner.answer.current = { exitCode: 1, tail: "1 fail" };
      await rig.call(t.id, "run_proof", { goalId: t.goalId });
      await until(() => rig.svc.state().evidence.length === 2 && t.task().busy === undefined, "the failing run");
    }
  };
  const r = await rig.call(t.id, "integrate", { taskId: t.taskId, workerId: t.workerId });
  expect(fired).toBe(true);
  expect(r.ok).toBe(false);
  expect(t.task().integration?.state).not.toBe("running");
});
