import {
  LeadApprovalSchema, LeadEvidenceSchema, LeadNeedsYouSchema, LeadStoreStateSchema, LeadTaskSchema, UserMessageSchema,
  type LeadApproval, type LeadNeedsYou, type LeadStoreState, type LeadTask, type UserMessage,
} from "../../src/lead/contracts";

const quiet = { noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] };
let n = 0;
const uid = () => `00000000-0000-4000-8000-${String(++n).padStart(12, "0")}`;

export function message(over: Partial<UserMessage> = {}): UserMessage {
  return UserMessageSchema.parse({ id: uid(), at: 1, text: "please do the thing", via: "chat", taskId: null, binding: null, ...over });
}

export function goal(over: Record<string, unknown> = {}) {
  return {
    id: uid(), title: "A goal", ref: "g1", quote: "quote", sourceMessageId: "m1", addedAt: 1, addedAfterStart: false,
    dependsOn: [], proof: { kind: "commands", commands: ["bun test"] }, state: "open", evidence: [], ...over,
  };
}

export function task(over: Record<string, unknown> = {}): LeadTask {
  return LeadTaskSchema.parse({
    id: uid(), title: "Dark mode", short: "Dark mode", slug: "dark-mode", areas: [], state: "working", order: 0,
    createdAt: 1, firstMessageId: "m1", goals: [], allowedCommands: [], approvedCommands: [],
    stall: quiet, history: [], safeguards: [], ...over,
  });
}

export function approval(over: Record<string, unknown> = {}): LeadApproval {
  return LeadApprovalSchema.parse({
    id: uid(), taskId: "t", kind: "worker_prompt", command: "make lint", commandExact: true, hard: false,
    createdAt: 1, state: "open", ...over,
  });
}

export function needsYou(over: Record<string, unknown> = {}): LeadNeedsYou {
  return LeadNeedsYouSchema.parse({ id: uid(), taskId: null, kind: "stuck", since: 1, ...over });
}

export function evidence(over: Record<string, unknown> = {}) {
  return LeadEvidenceSchema.parse({
    id: uid(), taskId: "t", kind: "proof", sha: "a".repeat(40), cleanTree: true, command: "bun test", exitCode: 0,
    outputTail: "secret output", shell: "bash", startedAt: 1, finishedAt: 2, ...over,
  });
}

export function store(over: Record<string, unknown> = {}): LeadStoreState {
  return LeadStoreStateSchema.parse({
    version: 1, projectId: "p1",
    lead: { sessionId: "lead1", tool: "claude-code", concurrency: 3, workerMode: "auto", status: "running", openedAt: 1 },
    pastLeadSessionIds: [], tasks: [], userMessages: [], approvals: [], needsYou: [], workers: [], evidence: [],
    decisions: [], landings: [], ...over,
  });
}
