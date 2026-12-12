import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LeadService, type LeadServiceDeps, type LeadSessionRow, type LeadSessionsPort } from "../../src/lead/service";
import type { LeadClientInfo, LeadToolResult } from "../../src/lead/contracts";
import type { QueuedLine } from "../../src/session-bus/delivery-queue";

export const LOCAL: LeadClientInfo = { clientId: "desktop", local: true } as LeadClientInfo;
export const REMOTE: LeadClientInfo = { clientId: "phone", local: false } as LeadClientInfo;

export function git(cwd: string, ...args: string[]): string {
  return execFileSync("git", args, { cwd, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();
}

export function makeRepo(branch = "development"): string {
  const dir = mkdtempSync(join(tmpdir(), "antgrid-lead-svc-"));
  git(dir, "init", "-q", "-b", branch);
  git(dir, "config", "user.email", "t@example.com");
  git(dir, "config", "user.name", "t");
  writeFileSync(join(dir, "a.txt"), "a\n");
  git(dir, "add", ".");
  git(dir, "commit", "-q", "-m", "init");
  return dir;
}

export interface Rig {
  svc: LeadService;
  repo: string;
  abDir: string;
  rows: Map<string, LeadSessionRow & { running?: boolean; checkoutPath?: string }>;
  injected: QueuedLine[];
  started: string[];
  stopped: string[];
  errors: unknown[];
  removed: string[];
  deliverable: Set<string> | "all";
  records: Map<string, { path: string; branch: string | null; leadOwnerTaskId?: string }>;
  secretFor(leadId: string): string;
  call(leadId: string, name: string, args?: unknown): Promise<LeadToolResult>;
  cleanup(): void;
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
  const rig = { deliverable: "all" } as Rig;
  const sessions: LeadSessionsPort = {
    get: (id) => rows.get(id),
    list: () => [...rows.values()],
    create: (name, spec) => {
      n += 1;
      const id = `s${n}`;
      const row: Rig["rows"] extends Map<string, infer V> ? V : never = { id, name, tool: spec.tool } as never;
      const lw = (spec as { leadWorker?: { taskId: string; branch: string; checkoutId?: string } }).leadWorker;
      if ((spec as { leadRole?: string }).leadRole === "lead") row.role = "lead";
      if (lw) {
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
    start: (id) => {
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
    answerPermission: () => {},
    reportError: (err) => errors.push(err),
    leadToolStatus: () => "ok",
    ...over,
  });
  Object.assign(rig, {
    svc, repo, abDir, rows, injected, started, stopped, errors, removed, records,
    secretFor: (leadId: string) => svc.toolSecret(leadId)?.secret ?? svc.mintToolSecret(leadId, "run1"),
    call: (leadId: string, name: string, args: unknown = {}) =>
      svc.tool({ terminalId: leadId, secret: svc.toolSecret(leadId)?.secret }, name, args),
    cleanup: () => {
      svc.dispose();
      rmSync(abDir, { recursive: true, force: true });
      rmSync(repo, { recursive: true, force: true });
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
