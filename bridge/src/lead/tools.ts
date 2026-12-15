// The Lead's tool table: a name, its strict schema from LEAD_TOOL_SPECS, and the
// command that runs it. Dispatch is a lookup, so a tool that exists in the specs
// but not here fails the typecheck below rather than at the Lead's first call.

import type { z } from "zod";
import { listLeadFiles, readLeadFile, searchLead } from "./read-tools";
import { LEAD_TOOL_SPECS, LeadRefusal, type LeadToolName } from "./contracts";
import type { LeadCtx } from "./service";
import { describeApproval, requestApproval, suggestHint } from "./commands/approvals";
import { readAgentHistory, readProofOutput } from "./commands/agent-reads";
import { askUser, withdrawLeadQuestion } from "./commands/ask-user";
import { proposeBacklog, startItems, updateBacklog } from "./commands/backlog";
import { dropDecisionTool, recordDecision } from "./commands/decisions";
import { integrate, runProof } from "./commands/proof";
import { answerAgentQuestionTool, forwardAgentQuestionTool } from "./commands/questions";
import {
  addGoalTool,
  changeCourse,
  changeTask,
  createTask,
  getState,
  markGoalDone,
  replaceGoal,
  type Result,
} from "./commands/tasks";
import { triageMessage } from "./commands/triage";
import { wakeMe } from "./commands/wake";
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
  read_agent_history: (ctx, i) => readAgentHistory(ctx, i),
  create_task: (ctx, i) => createTask(ctx, "lead", i as never),
  triage_message: (ctx, i) => triageMessage(ctx, "lead", i),
  add_goal: (ctx, i) => addGoalTool(ctx, "lead", i as never),
  replace_goal: (ctx, i) => replaceGoal(ctx, "lead", i),
  change_task: (ctx, i) => changeTask(ctx, "lead", i),
  change_course: (ctx, i) => changeCourse(ctx, "lead", i),
  record_decision: (ctx, i) => recordDecision(ctx, "lead", i),
  drop_decision: (ctx, i) => dropDecisionTool(ctx, "lead", i),
  ask_user: (ctx, i) => askUser(ctx, "lead", i),
  withdraw_question: (ctx, i) => withdrawLeadQuestion(ctx, "lead", i),
  propose_backlog: (ctx, i) => proposeBacklog(ctx, roots(ctx), "lead", i),
  update_backlog: (ctx, i) => updateBacklog(ctx, "lead", i),
  start_items: (ctx, i) => startItems(ctx, "lead", i),
  wake_me: (ctx, i) => wakeMe(ctx, "lead", i),
  start_worker: (ctx, i) => startWorker(ctx, "lead", i),
  send_to_worker: (ctx, i) => sendToWorker(ctx, "lead", i),
  stop_worker: (ctx, i) => stopWorker(ctx, "lead", i),
  restart_worker: (ctx, i) => restartWorker(ctx, "lead", i),
  answer_agent_question: (ctx, i) => answerAgentQuestionTool(ctx, "lead", i),
  forward_agent_question: (ctx, i) => forwardAgentQuestionTool(ctx, "lead", i),
  run_proof: (ctx, i) => runProof(ctx, "lead", i),
  mark_goal_done: (ctx, i) => markGoalDone(ctx, "lead", i),
  read_proof_output: (ctx, i) => readProofOutput(ctx, i),
  integrate: (ctx, i) => integrate(ctx, "lead", i),
  request_approval: (ctx, i) => requestApproval(ctx, "lead", i),
  describe_approval: (ctx, i) => describeApproval(ctx, "lead", i),
  suggest_hint: (ctx, i) => suggestHint(ctx, "lead", i),
};

export interface LeadTool {
  name: LeadToolName;
  area: (typeof LEAD_TOOL_SPECS)[number]["area"];
  schema: z.ZodType;
  run(ctx: LeadCtx, input: unknown): Promise<Result>;
}

export const LEAD_TOOLS: ReadonlyMap<string, LeadTool> = new Map(
  LEAD_TOOL_SPECS.map((spec) => {
    const tool: LeadTool = {
      name: spec.name,
      area: spec.area,
      schema: spec.input,
      run: (ctx, input) => (HANDLERS[spec.name] as (c: LeadCtx, i: unknown) => Promise<Result>)(ctx, input),
    };
    return [spec.name, tool] as const;
  }),
);

export function unknownTool(name: unknown): LeadRefusal {
  return new LeadRefusal("INVALID_ARGUMENT", `There is no tool ${typeof name === "string" ? name.slice(0, 40) : "like that"}.`);
}
