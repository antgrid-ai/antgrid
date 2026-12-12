// The Lead's tool table: a name, its strict schema from LEAD_TOOL_SPECS, and the
// command that runs it. Dispatch is a lookup, so a tool that exists in the specs
// but not here fails the typecheck below rather than at the Lead's first call.

import type { z } from "zod";
import { listLeadFiles, readLeadFile, searchLead } from "./read-tools";
import { LEAD_TOOL_SPECS, LeadRefusal, type LeadToolName } from "./contracts";
import type { LeadCtx } from "./service";
import { describeApproval, requestApproval, suggestHint } from "./commands/approvals";
import { integrate, runProof } from "./commands/proof";
import {
  addGoalTool,
  bindMessage,
  changeTask,
  createTask,
  getState,
  markGoalDone,
  setNow,
  updatePlan,
  type Result,
} from "./commands/tasks";
import { restartWorker, sendToWorker, startWorker, stopWorker } from "./commands/workers";

type Spec<N extends LeadToolName> = Extract<(typeof LEAD_TOOL_SPECS)[number], { name: N }>;
type Input<N extends LeadToolName> = z.infer<Spec<N>["input"]>;

type Handlers = { [N in LeadToolName]: (ctx: LeadCtx, input: Input<N>) => Promise<Result> };

function roots(ctx: LeadCtx) {
  return {
    projectPath: ctx.projectPath,
    workerPath: (id: string) => {
      const w = ctx.read().workers.find((x) => x.sessionId === id && !x.gone);
      return w?.profile.checkoutPath;
    },
  };
}

const HANDLERS: Handlers = {
  get_state: (ctx) => getState(ctx),
  read_file: async (ctx, i) => ({ ...(await readLeadFile(roots(ctx), i)) }),
  list_files: async (ctx, i) => ({ ...(await listLeadFiles(roots(ctx), i)) }),
  search: async (ctx, i) => ({ ...(await searchLead(roots(ctx), i)) }),
  create_task: (ctx, i) => createTask(ctx, "lead", i as never),
  bind_message: (ctx, i) => bindMessage(ctx, "lead", i),
  add_goal: (ctx, i) => addGoalTool(ctx, "lead", i as never),
  update_plan: (ctx, i) => updatePlan(ctx, "lead", i),
  set_now: (ctx, i) => setNow(ctx, "lead", i),
  change_task: (ctx, i) => changeTask(ctx, "lead", i),
  start_worker: (ctx, i) => startWorker(ctx, "lead", i),
  send_to_worker: (ctx, i) => sendToWorker(ctx, "lead", i),
  stop_worker: (ctx, i) => stopWorker(ctx, "lead", i),
  restart_worker: (ctx, i) => restartWorker(ctx, "lead", i),
  run_proof: (ctx, i) => runProof(ctx, "lead", i),
  mark_goal_done: (ctx, i) => markGoalDone(ctx, "lead", i),
  integrate: (ctx, i) => integrate(ctx, "lead", i),
  request_approval: (ctx, i) => requestApproval(ctx, "lead", i),
  describe_approval: (ctx, i) => describeApproval(ctx, "lead", i),
  suggest_hint: (ctx, i) => suggestHint(ctx, "lead", i),
};

export interface LeadTool {
  name: LeadToolName;
  schema: z.ZodType;
  run(ctx: LeadCtx, input: unknown): Promise<Result>;
}

export const LEAD_TOOLS: ReadonlyMap<string, LeadTool> = new Map(
  LEAD_TOOL_SPECS.map((spec) => {
    const tool: LeadTool = {
      name: spec.name,
      schema: spec.input,
      run: (ctx, input) => (HANDLERS[spec.name] as (c: LeadCtx, i: unknown) => Promise<Result>)(ctx, input),
    };
    return [spec.name, tool] as const;
  }),
);

export function unknownTool(name: unknown): LeadRefusal {
  return new LeadRefusal("INVALID_ARGUMENT", `There is no tool ${typeof name === "string" ? name.slice(0, 40) : "like that"}.`);
}
