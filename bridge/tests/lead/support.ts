import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LeadService, type LeadCtx, type LeadServiceDeps, type LeadSessionRow, type LeadSessionsPort } from "../../src/lead/service";
import { LeadRefusal, LeadWorkerSchema, type LeadClientInfo, type LeadErrorCode, type LeadStoreState, type LeadToolResult } from "../../src/lead/contracts";
import { profileFor } from "../../src/lead/commands/workers";
import type { QueuedLine } from "../../src/session-bus/delivery-queue";

export const LOCAL: LeadClientInfo = { clientId: "desktop", local: true } as LeadClientInfo;
export const REMOTE: LeadClientInfo = { clientId: "phone", local: false } as LeadClientInfo;

export function git(cwd: string, ...args: string[]): string {
  return execFileSync("git", args, { cwd, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();
}

const templates = new Map<string, string>();

/** A fresh repository copied from one built once per `key`: each git process costs
 *  more than the whole copy, and nearly every test here needs a repository. */
export function copyOfRepo(key: string, prefix: string, build: (dir: string) => void): string {
  let template = templates.get(key);
  if (template === undefined) {
    template = mkdtempSync(join(tmpdir(), "repo-template-"));
    build(template);
    templates.set(key, template);
  }
  const dir = mkdtempSync(join(tmpdir(), prefix));
  cpSync(template, dir, { recursive: true, preserveTimestamps: true });
  return dir;
}

export function makeRepo(branch = "development"): string {
  return copyOfRepo(`svc:${branch}`, "antgrid-lead-svc-", (dir) => {
    git(dir, "init", "-q", "--template=", "-b", branch);
    git(dir, "config", "user.email", "t@example.com");
    git(dir, "config", "user.name", "t");
    writeFileSync(join(dir, "a.txt"), "a\n");
    git(dir, "add", ".");
    git(dir, "commit", "-q", "-m", "init");
  });
}

/** Where a fake hand over or release has got to; a hook at a point may throw, or park there. */
export type HandOverPoint = "stopping" | "stopped" | "recorded" | "marked" | "started" | "unmarked" | "released";

export interface HandOverControls {
  flipping: Set<string>;
  refusals: Map<string, { code: LeadErrorCode; message: string }>;
  /** Sessions whose process outlives every stop. */
  stopTimesOut: Set<string>;
  at?: (point: HandOverPoint, id: string) => void | Promise<void>;
}

export interface Rig {
  svc: LeadService;
  repo: string;
  abDir: string;
  rows: Map<string, LeadSessionRow & { running?: boolean; checkoutPath?: string; forkedFrom?: string; mode?: "chat" | "terminal"; agentSessionId?: string }>;
  /** What was done to sessions and copies, in order, by this service and any restarted over the same files: `stop:<id>`, `worktrees.remove:<checkoutId>`. */
  calls: string[];
  handOver: HandOverControls;
  injected: QueuedLine[];
  started: string[];
  stopped: string[];
  errors: unknown[];
  removed: string[];
  deliverable: Set<string> | "all";
  sessions: LeadSessionsPort;
  /** Runs when a row is started, before the start is recorded. */
  onStart?: (id: string) => void;
  records: Map<string, { path: string; branch: string | null; leadOwnerTaskId?: string }>;
  secretFor(leadId: string): string;
  call(leadId: string, name: string, args?: unknown): Promise<LeadToolResult>;
  cleanup(): void;
}

/** The hand over half of the sessions port, over the same rows as the rest of a rig. */
export function handOverPort(
  r: Pick<Rig, "rows" | "calls" | "handOver">,
  started: string[],
  stopped: string[] = [],
): Pick<LeadSessionsPort, "isFlipping" | "handOverRefusal" | "handOverToLead" | "releaseFromLead"> {
  const { rows, calls, handOver } = r;
  const refusal = (id: string) => {
    const row = rows.get(id);
    if (!row || row.archived) return { code: "HAND_OVER_NO_SESSION" as const, message: "no session" };
    if (row.role === "lead" || row.leadTaskId) return { code: "HAND_OVER_TAKEN" as const, message: "taken" };
    return handOver.refusals.get(id) ?? null;
  };
  const refuse = (code: LeadErrorCode, message: string): never => {
    throw new LeadRefusal(code, message);
  };
  const stop = async (id: string): Promise<boolean> => {
    await handOver.at?.("stopping", id);
    calls.push(`stop:${id}`);
    stopped.push(id);
    if (handOver.stopTimesOut.has(id)) return false;
    rows.get(id)!.running = false;
    await handOver.at?.("stopped", id);
    return true;
  };
  const start = (id: string): void => {
    calls.push(`start:${id}`);
    started.push(id);
    rows.get(id)!.running = true;
  };
  const flipping = async <T>(id: string, work: () => Promise<T>): Promise<T> => {
    handOver.flipping.add(id);
    try {
      return await work();
    } finally {
      handOver.flipping.delete(id);
    }
  };
  return {
    isFlipping: (id) => handOver.flipping.has(id),
    handOverRefusal: refusal,
    handOverToLead: async (id, taskId, _folder, record) => {
      calls.push(`handOver:${id}`);
      if (handOver.flipping.has(id)) refuse("HAND_OVER_SESSION_BUSY", "flipping");
      const check = (): void => {
        const no = refusal(id);
        if (no) refuse(no.code, no.message);
      };
      check();
      await flipping(id, async () => {
        if (!(await stop(id))) refuse("HAND_OVER_FAILED", "the stop never finished");
        check();
        await record();
        await handOver.at?.("recorded", id);
        check();
        const row = rows.get(id)!;
        Object.assign(row, { mode: "chat", leadTaskId: taskId, leadHandedOver: true });
        try {
          await handOver.at?.("marked", id);
          if (row.leadTaskId !== taskId) refuse("HAND_OVER_FAILED", "released meanwhile");
          start(id);
          await handOver.at?.("started", id);
        } catch (err) {
          if (row.leadTaskId === taskId) {
            row.running = false;
            delete row.leadTaskId;
            delete row.leadHandedOver;
          }
          refuse("HAND_OVER_FAILED", String(err));
        }
      });
    },
    releaseFromLead: async (id, { restart }) => {
      calls.push(`release:${id}`);
      const row = rows.get(id);
      if (!row?.leadHandedOver) return { restarted: false };
      return flipping(id, async () => {
        const done = await stop(id);
        delete row.leadTaskId;
        delete row.leadHandedOver;
        await handOver.at?.("unmarked", id);
        const restarted = restart && done && !row.archived;
        if (restarted) start(id);
        await handOver.at?.("released", id);
        return { restarted };
      });
    },
  };
}

export function makeRig(over: Partial<LeadServiceDeps> & { repo?: string } = {}): Rig {
  const repo = over.repo ?? makeRepo();
  const abDir = mkdtempSync(join(tmpdir(), "antgrid-lead-ab-"));
  const rows: Rig["rows"] = new Map();
  const injected: QueuedLine[] = [];
  const started: string[] = [];
  const stopped: string[] = [];
  const errors: unknown[] = [];
  const removed: string[] = [];
  const records: Rig["records"] = new Map();
  let n = 0;
  const calls: string[] = [];
  const handOver: HandOverControls = { flipping: new Set(), refusals: new Map(), stopTimesOut: new Set() };
  const rig = { deliverable: "all" } as Rig;
  const sessions: LeadSessionsPort = {
    get: (id) => rows.get(id),
    list: () => [...rows.values()],
    create: (name, spec) => {
      n += 1;
      const id = `s${n}`;
      const row: Rig["rows"] extends Map<string, infer V> ? V : never = { id, name, tool: spec.tool } as never;
      const lw = (spec as { leadWorker?: { taskId: string; branch?: string; checkoutId?: string } }).leadWorker;
      if ((spec as { leadRole?: string }).leadRole === "lead") row.role = "lead";
      if (lw && lw.branch === undefined) {
        // A worker with no branch runs shared, in the project folder itself.
        row.leadTaskId = lw.taskId;
        row.checkoutId = "main";
      } else if (lw?.branch !== undefined) {
        row.leadTaskId = lw.taskId;
        const checkoutId = lw.checkoutId ?? `c${n}`;
        row.checkoutId = checkoutId;
        if (!records.has(checkoutId)) {
          const path = join(abDir, "wt", checkoutId);
          mkdirSync(path, { recursive: true });
          git(repo, "worktree", "add", "-q", "-b", lw.branch, path, (spec as { baseBranch?: string }).baseBranch ?? "HEAD");
          records.set(checkoutId, { path, branch: lw.branch, leadOwnerTaskId: lw.taskId });
        }
      }
      rows.set(id, row);
      return row;
    },
    forkLead: async (sourceId, tool) => {
      if (rows.get(sourceId)?.role !== "lead") throw new Error("not a lead row");
      n += 1;
      const row = { id: `s${n}`, name: "Orchestrator", tool, role: "lead" as const, forkedFrom: sourceId };
      rows.set(row.id, row);
      return row;
    },
    start: (id) => {
      rig.onStart?.(id);
      calls.push(`start:${id}`);
      started.push(id);
      const r = rows.get(id);
      if (r) r.running = true;
    },
    stop: (id) => {
      calls.push(`stop:${id}`);
      stopped.push(id);
      const r = rows.get(id);
      if (r && !handOver.stopTimesOut.has(id)) r.running = false;
    },
    archive: (id) => {
      calls.push(`archive:${id}`);
      const r = rows.get(id);
      if (r) r.archived = true;
    },
    delete: (id) => {
      calls.push(`delete:${id}`);
      return rows.delete(id);
    },
    isRunning: (id) => rows.get(id)?.running === true,
    isLiveRun: (id) => rows.get(id)?.running === true,
    ...handOverPort({ rows, calls, handOver }, started, stopped),
  };
  const svc = new LeadService({
    projectId: "p",
    projectPath: repo,
    abDir,
    sessions,
    worktrees: {
      recordFor: async (_p, id) => records.get(id),
      remove: async ({ checkoutId }) => {
        calls.push(`worktrees.remove:${checkoutId}`);
        removed.push(checkoutId);
        records.delete(checkoutId);
      },
    },
    delivery: { busDeliverable: (id) => rig.deliverable === "all" || rig.deliverable.has(id) },
    inject: (line) => {
      injected.push(line);
      return "submitted" as never;
    },
    answerPermission: () => {}, answerQuestion: () => {},
    reportError: (err) => errors.push(err),
    leadToolStatus: () => "ok",
    // Delivery settling has its own tests; everywhere else a queued line is handed over at once.
    deliverySettleMs: 0,
    ...over,
  });
  Object.assign(rig, {
    svc, repo, abDir, rows, calls, handOver, sessions, injected, started, stopped, errors, removed, records,
    secretFor: (leadId: string) => svc.toolSecret(leadId)?.secret ?? svc.mintToolSecret(leadId, "run1"),
    call: (leadId: string, name: string, args: unknown = {}) =>
      svc.tool({ terminalId: leadId, secret: svc.toolSecret(leadId)?.secret }, name, args),
    cleanup: () => {
      svc.dispose();
      for (const dir of [abDir, repo]) {
        // A git process still exiting can hold the folder on Windows, which is no fault of the test.
        try { rmSync(dir, { recursive: true, force: true }); } catch { /* the end of the run removes it */ }
      }
    },
  });
  return rig;
}

/** Opens a lead and returns its id, with a tool secret minted. */
export async function openLeadRow(rig: Rig): Promise<string> {
  const r = await rig.svc.request({ kind: "open", tool: "claude-code", concurrency: 2 } as never, LOCAL);
  const id = String(r.sessionId);
  rig.svc.mintToolSecret(id, "run1");
  return id;
}

export async function until(pred: () => boolean, what: string, timeoutMs = 3000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (pred()) return;
    await new Promise((r) => setTimeout(r, 10));
  }
  throw new Error(`timed out waiting for ${what}`);
}

/** A draft task made by the Lead from one fresh user message. */
export async function draftTask(rig: Rig, leadId: string, n = 1): Promise<{ r: LeadToolResult; msgId: string; taskId: string }> {
  const text = `please fix bug number ${n}`;
  const said = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  const msgId = String(said.messageId);
  const r = await rig.call(leadId, "create_task", {
    title: `Fix bug ${n}`, short: `Bug ${n}`, areas: [`area-${n}`], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: `fix bug number ${n}`, userMessageId: msgId, proof: { kind: "report" }, expects: "the commit that fixes it" }],
  });
  const taskId = r.ok ? String((r.result as { taskId?: string }).taskId) : "";
  return { r, msgId, taskId };
}

/** An open Lead with one started task and one running worker. */
export async function working(r: Rig) {
  const id = await openLeadRow(r);
  const { taskId } = await draftTask(r, id);
  await r.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  await r.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
  return { id, taskId, workerId: r.svc.state().workers[0]!.sessionId };
}

export interface Again {
  svc: LeadService;
  started: string[];
  injected: QueuedLine[];
  order: string[];
  errors: unknown[];
}

/** A second service over the same files, as after a bridge restart: no row is running. */
export function restartedService(r: Rig, over: Partial<LeadServiceDeps> = {}, track: LeadService[] = []): Again {
  const out: Again = { svc: undefined as never, started: [], injected: [], order: [], errors: [] };
  out.svc = new LeadService({
    projectId: "p", projectPath: r.repo, abDir: r.abDir,
    sessions: {
      get: (i) => r.rows.get(i), list: () => [...r.rows.values()], create: () => { throw new Error("no"); },
      forkLead: () => { throw new Error("no"); },
      start: (i) => { out.started.push(i); const row = r.rows.get(i); if (row) row.running = true; },
      stop: (i) => { r.calls.push(`stop:${i}`); },
      archive: (i) => { r.calls.push(`archive:${i}`); },
      delete: (i) => { r.calls.push(`delete:${i}`); return true; },
      isRunning: (i) => r.rows.get(i)?.running === true, isLiveRun: (i) => r.rows.get(i)?.running === true,
      ...handOverPort(r, out.started),
    },
    worktrees: {
      recordFor: async (_p, c) => { out.order.push(`recordFor:${c}`); return r.records.get(c); },
      remove: async ({ checkoutId }) => { r.calls.push(`worktrees.remove:${checkoutId}`); },
    },
    delivery: { busDeliverable: () => true },
    inject: (line) => { out.injected.push(line); return "submitted" as never; },
    answerPermission: () => {}, answerQuestion: () => {},
    onStoreLoaded: () => { out.order.push("loaded"); },
    reportError: (err) => out.errors.push(err),
    leadToolStatus: () => "ok",
    // Delivery settling has its own tests; everywhere else a queued line is handed over at once.
    deliverySettleMs: 0,
    ...over,
  });
  track.push(out.svc);
  return out;
}

export function stopEverything(r: Rig): void {
  for (const row of r.rows.values()) row.running = false;
}

export function commitIn(cwd: string, file: string, content = `${file}\n`, message = `add ${file}`): string {
  writeFileSync(join(cwd, file), content);
  git(cwd, "add", "-A");
  git(cwd, "-c", "user.email=t@e.com", "-c", "user.name=t", "commit", "-q", "-m", message);
  return git(cwd, "rev-parse", "HEAD");
}

/** A worker row in the project folder, the way a started no-branch worker is recorded. */
export async function addProjectWorker(r: Rig, taskId: string, opts: { sessionId?: string; running?: boolean } = {}): Promise<void> {
  const { sessionId = "pw1", running = false } = opts;
  r.rows.set(sessionId, { id: sessionId, name: "Reader", tool: "claude-code", leadTaskId: taskId, checkoutId: "main", running } as never);
  await (r.svc as unknown as { ctx: LeadCtx }).ctx.mutate((d) => {
    d.workers.push({
      sessionId, taskId, tool: "claude-code", name: "Reader", branch: null, checkoutKind: "project",
      startedAt: 1, wantRunning: running, profile: { checkoutPath: r.repo },
    } as never);
  });
}

export const ctxOf = (svc: LeadService): LeadCtx => (svc as unknown as { ctx: LeadCtx }).ctx;

/** Where a session of the user's runs: the project folder, or an isolated copy they made. */
export type SessionPlace = "folder" | "copy";

export interface UserSession {
  id: string;
  name: string;
  tool: string;
  place: SessionPlace;
  folder: string;
  checkoutId: string;
  branch: string;
  commit: string;
  /** A file the user has not committed. */
  dirty: { path: string; text: string };
}

/** A session the user started, with a commit and an uncommitted file of theirs in its folder. */
export function userSession(r: Rig, o: { place: SessionPlace; running?: boolean; tool?: string }): UserSession {
  const { place, running = true, tool = "claude-code" } = o;
  const n = [...r.rows.keys()].filter((k) => k.startsWith("u")).length + 1;
  const id = `u${n}`;
  const checkoutId = place === "copy" ? `uc${n}` : "main";
  let folder = r.repo;
  if (place === "copy") {
    folder = join(r.abDir, "wt", checkoutId);
    mkdirSync(folder, { recursive: true });
    git(r.repo, "worktree", "add", "-q", "-b", `mine/work-${n}`, folder, "HEAD");
    // Made by the user, so no task owns it.
    r.records.set(checkoutId, { path: folder, branch: `mine/work-${n}` });
  }
  writeFileSync(join(folder, `mine-${n}.txt`), `mine ${n}\n`);
  // Only its own file: another session in this folder may have left one uncommitted.
  git(folder, "add", `mine-${n}.txt`);
  git(folder, "commit", "-q", "-m", `my work ${n}`);
  const commit = git(folder, "rev-parse", "HEAD");
  const dirty = { path: join(folder, `unsaved-${n}.txt`), text: `not committed ${n}\n` };
  writeFileSync(dirty.path, dirty.text);
  const name = `My session ${n}`;
  r.rows.set(id, { id, name, tool, checkoutId, mode: "terminal", agentSessionId: `conversation-${id}`, running });
  return { id, name, tool, place, folder, checkoutId, branch: git(folder, "symbolic-ref", "--short", "HEAD"), commit, dirty };
}

/** A session of the user's that the Lead is running on a started task, written straight into the store and the row. */
export async function handedOver(r: Rig, where: SessionPlace | UserSession): Promise<{ lead: string; taskId: string; s: UserSession }> {
  const s = typeof where === "string" ? userSession(r, { place: where }) : where;
  const ctx = ctxOf(r.svc);
  const lead = r.svc.state().lead?.sessionId ?? (await openLeadRow(r));
  const { taskId, msgId } = await draftTask(r, lead, r.svc.state().tasks.length + 1);
  await r.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  const profile = await profileFor(ctx, s.folder, s.place === "copy" ? s.branch : null, s.checkoutId);
  await ctx.mutate((d: LeadStoreState) => {
    const at = ctx.now();
    d.userMessages.find((m) => m.id === msgId)!.handOver = { sessionId: s.id, name: s.name };
    const t = d.tasks.find((x) => x.id === taskId)!;
    t.handOver = { sessionId: s.id, name: s.name, tool: s.tool, step: "running", since: at };
    delete t.base;
    for (const g of t.goals) g.state = "active";
    d.workers.push(LeadWorkerSchema.parse({
      sessionId: s.id, taskId, tool: s.tool, name: s.name, branch: s.branch, handedOver: true,
      checkoutKind: s.place === "copy" ? "managed-worktree" : "project", startedAt: at, wantRunning: true, profile,
    }));
  });
  Object.assign(r.rows.get(s.id)!, { mode: "chat", leadTaskId: taskId, leadHandedOver: true, running: true });
  return { lead, taskId, s };
}

/** An open Lead with one started task: a report goal, a merge goal, and one worker. */
export async function provenTask(r: Rig, opts: { merge?: boolean } = {}) {
  const id = await openLeadRow(r);
  const said = await r.svc.request({ kind: "say", text: "please fix the login bug and run bun test" } as never, LOCAL);
  const msgId = String(said.messageId);
  const goals: unknown[] = [
    { title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" }, expects: "bun test passing at the latest commit" },
  ];
  if (opts.merge !== false) {
    goals.push({ title: "Merge it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "merge", into: "main" }, expects: "the merge commit on main" });
  }
  const made = await r.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId], goals,
  });
  if (!made.ok) throw new Error(`create_task refused: ${JSON.stringify(made)}`);
  const taskId = String((made.result as { taskId?: string }).taskId);
  await r.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  const task = () => r.svc.state().tasks.find((t) => t.id === taskId)!;
  const goalId = task().goals[0]!.id;
  const mergeGoalId = task().goals.find((g) => g.proof.kind === "merge")?.id;
  const started = await r.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
  if (!started.ok) throw new Error(`start_worker refused: ${JSON.stringify(started)}`);
  const worker = r.svc.state().workers[0]!;
  return { id, taskId, goalId, mergeGoalId, workerId: worker.sessionId, copy: worker.profile.checkoutPath, branch: worker.branch!, task };
}
