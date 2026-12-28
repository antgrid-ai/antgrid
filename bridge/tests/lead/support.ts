import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LeadService, type LeadCtx, type LeadServiceDeps, type LeadSessionRow, type LeadSessionsPort } from "../../src/lead/service";
import type { LeadClientInfo, LeadToolResult } from "../../src/lead/contracts";
import type { QueuedLine } from "../../src/session-bus/delivery-queue";

export const LOCAL: LeadClientInfo = { clientId: "desktop", local: true } as LeadClientInfo;
export const REMOTE: LeadClientInfo = { clientId: "phone", local: false } as LeadClientInfo;

export function git(cwd: string, ...args: string[]): string {
  return execFileSync("git", args, { cwd, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();
}

/** Removed as a whole when the run ends, so a folder Windows would not release is not left behind. */
const scratch = () => process.env.ANTGRID_TEST_SUITE_DIR ?? tmpdir();

const templates = new Map<string, string>();

/** A fresh repository copied from one built once per `key`: each git process costs
 *  more than the whole copy, and nearly every test here needs a repository. */
export function copyOfRepo(key: string, prefix: string, build: (dir: string) => void): string {
  let template = templates.get(key);
  if (template === undefined) {
    template = mkdtempSync(join(scratch(), "repo-template-"));
    build(template);
    templates.set(key, template);
  }
  const dir = mkdtempSync(join(scratch(), prefix));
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

export interface Rig {
  svc: LeadService;
  repo: string;
  abDir: string;
  rows: Map<string, LeadSessionRow & { running?: boolean; checkoutPath?: string; forkedFrom?: string }>;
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

export function makeRig(over: Partial<LeadServiceDeps> & { repo?: string } = {}): Rig {
  const repo = over.repo ?? makeRepo();
  const abDir = mkdtempSync(join(scratch(), "antgrid-lead-ab-"));
  const rows: Rig["rows"] = new Map();
  const injected: QueuedLine[] = [];
  const started: string[] = [];
  const stopped: string[] = [];
  const errors: unknown[] = [];
  const removed: string[] = [];
  const records: Rig["records"] = new Map();
  let n = 0;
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
      started.push(id);
      const r = rows.get(id);
      if (r) r.running = true;
    },
    stop: (id) => {
      stopped.push(id);
      const r = rows.get(id);
      if (r) r.running = false;
    },
    archive: (id) => {
      const r = rows.get(id);
      if (r) r.archived = true;
    },
    delete: (id) => rows.delete(id),
    isRunning: (id) => rows.get(id)?.running === true,
    isLiveRun: (id) => rows.get(id)?.running === true,
  };
  const svc = new LeadService({
    projectId: "p",
    projectPath: repo,
    abDir,
    sessions,
    worktrees: {
      recordFor: async (_p, id) => records.get(id),
      remove: async ({ checkoutId }) => {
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
    svc, repo, abDir, rows, sessions, injected, started, stopped, errors, removed, records,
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
      stop: () => {}, archive: () => {}, delete: () => true,
      isRunning: (i) => r.rows.get(i)?.running === true, isLiveRun: (i) => r.rows.get(i)?.running === true,
    },
    worktrees: {
      recordFor: async (_p, c) => { out.order.push(`recordFor:${c}`); return r.records.get(c); },
      remove: async () => {},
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
