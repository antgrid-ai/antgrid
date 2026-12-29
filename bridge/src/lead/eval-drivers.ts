import { appendFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { z } from "zod";
import type { StructuredDriver } from "antgrid-agents/contracts";
import { createMessage, type AbMessage } from "../protocol";
import { runGit } from "../git-spawn";
import { postLeadTool } from "../mcp/lead-profile";
import { pathBelow } from "../worktrees/path-guard";
import { isSingleLineCommandText } from "antgrid-agents/structured/permission-command";

/**
 * These drivers stand in for real agents so the gate eval can exercise every
 * Lead path through the real route, store and gate without a model. They load
 * only under the eval flag, so a shipped bridge never runs one.
 */
export function evalLeadScriptPath(env: Record<string, string | undefined> = process.env): string | undefined {
  return env.ANTGRID_EVAL_TEST === "1" ? env.ANTGRID_TEST_LEAD_SCRIPT : undefined;
}

export const LeadEvalScriptSchema = z.object({
  lead: z.array(z.object({
    /** A regex over the injected text. */
    on: z.string(),
    capture: z.record(z.string(), z.number()).optional(),
    calls: z.array(z.object({
      tool: z.string(),
      args: z.unknown(),
      save: z.record(z.string(), z.string()).optional(),
    })),
    reply: z.string().default("OK."),
    once: z.boolean().default(true),
    /** Ends the turn as a failed one without making any call, as a vendor outage or limit does. */
    fail: z.object({
      category: z.enum(["rate_limited", "server_error", "auth", "context_overflow", "quota_exceeded", "content_filter", "network", "aborted", "unknown"]),
      message: z.string().optional(),
      retryAfterMs: z.number().int().positive().optional(),
    }).strict().optional(),
  }).strict()),
  worker: z.object({
    sinkDir: z.string(),
    onPrompt: z.array(z.object({
      on: z.string(),
      actions: z.array(z.union([
        z.object({ write: z.object({ path: z.string(), content: z.string() }) }).strict(),
        z.object({ git: z.array(z.string()) }).strict(),
        /** Saves a file where the agent was told evidence goes; `${evidenceFile}` in the reply is its full path. */
        z.object({ saveEvidence: z.object({ name: z.string(), content: z.string() }).strict() }).strict(),
        z.object({
          ask: z.object({
            command: z.string(),
            exact: z.boolean().optional(),
            shell: z.enum(["posix", "powershell"]).optional(),
            offerAlways: z.boolean().default(true),
          }),
        }).strict(),
        z.object({
          question: z.object({
            prompt: z.string(),
            kind: z.enum(["text", "single_select", "multi_select"]),
            options: z.array(z.string()).optional(),
          }),
        }).strict(),
        z.object({
          plan: z.array(z.object({ text: z.string(), status: z.enum(["pending", "running", "completed"]) }).strict()),
        }).strict(),
      ])),
      reply: z.string(),
    }).strict()),
  }).strict(),
}).strict();

export type LeadEvalScript = z.infer<typeof LeadEvalScriptSchema>;

export function loadLeadEvalScript(path: string): LeadEvalScript {
  return LeadEvalScriptSchema.parse(JSON.parse(readFileSync(path, "utf8")));
}

/** What agent-core knows about the row that the driver cannot derive from its id. */
export type ScriptedDriverRole =
  | { kind: "lead"; augment: () => { args: string[]; env: Record<string, string> } }
  | { kind: "worker"; checkoutPath: string };

type Send = (m: AbMessage) => void;

/** Turn boundaries and an assistant message, shaped like a real driver's so status tracking and the lead tap see a genuine turn. */
function emitTurn(send: Send, sessionId: string, turnId: string, text: string): void {
  send(createMessage("agent:turn-start", { sessionId, turnId }));
  const itemId = `${turnId}-reply`;
  send(createMessage("agent:item-added", {
    sessionId, turnId, itemId,
    item: { itemId, kind: "message", role: "assistant", text },
  }));
  send(createMessage("agent:turn-end", { sessionId, turnId, stopReason: "end_turn" }));
}

/** Shared no-op surface; a scripted driver has no model, config or transcript. */
abstract class ScriptedBase implements StructuredDriver {
  protected turn = 0;
  private readonly frames: AbMessage[] = [];
  private readonly forward: Send;
  protected constructor(protected readonly sessionId: string, send: Send) {
    this.forward = send;
  }

  /** Every frame goes through here so the transcript a report is read from matches what was sent. */
  protected readonly send: Send = (m) => {
    this.frames.push(m);
    this.forward(m);
  };

  /** Adds to the transcript without forwarding: a vendor replays the user's prompt in its history, but never streams it back. */
  protected record(m: AbMessage): void {
    this.frames.push(m);
  }

  async getTranscriptSnapshot(): Promise<Awaited<ReturnType<NonNullable<StructuredDriver["getTranscriptSnapshot"]>>>> {
    return this.frames.filter((m) => m.type === "agent:item-added") as never;
  }

  async start(): Promise<void> {}
  abstract prompt(text: string): Promise<void>;
  async cancel(): Promise<boolean> { return false; }
  setConfig(): void {}
  resolvePermission(_permissionId: string, _optionId: string): void {}
  resolveQuestion(_questionId: string, _answer: string | string[]): void {}
  dispose(): void {}
  protected nextTurnId(): string { return `scripted-${this.sessionId}-${++this.turn}`; }
}

function substitute(value: unknown, vars: Record<string, string>): unknown {
  if (typeof value === "string") return value.replace(/\$\{(\w+)\}/g, (whole, name: string) => vars[name] ?? whole);
  if (Array.isArray(value)) return value.map((v) => substitute(v, vars));
  if (value && typeof value === "object") {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, substitute(v, vars)]));
  }
  return value;
}

function pickPath(root: unknown, path: string): unknown {
  let cur: unknown = root;
  for (const part of path.split(".")) {
    if (cur === null || typeof cur !== "object") return undefined;
    cur = (cur as Record<string, unknown>)[part];
  }
  return cur;
}

interface ListedTask {
  id: string;
  title: string;
}

interface StateTask {
  goals: { id: string; title: string; state: string }[];
  workers: { lastReport?: { text: string } }[];
}

/** A script cannot know the ids a run mints, so a call may name its task and goal by title instead. The keys are removed before the call, which is strict about its fields. */
async function resolveTitles(env: Record<string, string>, tool: string, args: unknown): Promise<unknown> {
  if (tool !== "start_worker" && tool !== "mark_goal_done") return args;
  if (!args || typeof args !== "object") return args;
  const { taskTitle, goalTitle, quoteLastReport, ...rest } = args as Record<string, unknown>;
  if (typeof taskTitle !== "string") return args;
  const overview = await postLeadTool(env, "get_state", {});
  const listed = overview.ok ? (overview.result as { tasks?: ListedTask[]; finishedTasks?: ListedTask[] }) : {};
  const found = [...(listed.tasks ?? []), ...(listed.finishedTasks ?? [])].find((t) => t.title === taskTitle);
  if (!found) return { ...rest, taskId: `no task titled ${taskTitle}` };
  if (tool === "start_worker") return { taskId: found.id, ...rest };
  // The overview carries no report text, which quoteLastReport needs.
  const read = await postLeadTool(env, "get_state", { taskIds: [found.id] });
  const task = read.ok ? (read.result as { tasks: StateTask[] }).tasks[0] : undefined;
  if (!task) return { ...rest, taskId: `no task titled ${taskTitle}` };
  const goal = task.goals.find((g) => g.title === goalTitle);
  const report = task.workers.map((w) => w.lastReport?.text).filter((t): t is string => t !== undefined).at(-1);
  return {
    ...rest,
    goalId: goal?.id ?? `no goal titled ${String(goalTitle)}`,
    ...(quoteLastReport === true && report ? { citation: report.trim().slice(0, 500) } : {}),
  };
}

export class ScriptedLeadDriver extends ScriptedBase {
  private readonly fired = new Set<number>();
  private env: Record<string, string> | null = null;
  private queue: Promise<void> = Promise.resolve();

  constructor(
    sessionId: string,
    send: Send,
    private readonly script: LeadEvalScript,
    private readonly augment: () => { args: string[]; env: Record<string, string> },
  ) {
    super(sessionId, send);
  }

  /** The secret is minted per spawn, so it is read at start the way a real driver reads its augment. */
  override async start(): Promise<void> {
    this.env = this.augment().env;
    // An eval calls the tool route as this run, and as a previous one after a restart, so each start's credentials are kept.
    const sink = join(this.sinkDir(), "lead-env.jsonl");
    mkdirSync(dirname(sink), { recursive: true });
    appendFileSync(sink, `${JSON.stringify({
      terminalId: this.env.ANTGRID_TERMINAL_ID,
      port: this.env.ANTGRID_API_PORT,
      secret: this.env.ANTGRID_LEAD_SECRET,
    })}\n`);
  }

  prompt(text: string): Promise<void> {
    // Prompts run one at a time: a rule's saved variables must be in place before the next prompt reads them.
    const run = this.queue.then(() => this.handle(text));
    this.queue = run.catch(() => {});
    return run;
  }

  private async handle(text: string): Promise<void> {
    // Before anything runs, so a gate can read what the Lead was told even when its script fails.
    const prompts = join(this.sinkDir(), "lead-prompts.log");
    mkdirSync(dirname(prompts), { recursive: true });
    appendFileSync(prompts, `${text}\n---\n`);
    const turnId = this.nextTurnId();
    const index = this.script.lead.findIndex(
      (rule, i) => !(rule.once && this.fired.has(i)) && new RegExp(rule.on).test(text),
    );
    if (index < 0) {
      emitTurn(this.send, this.sessionId, turnId, "OK.");
      return;
    }
    const rule = this.script.lead[index]!;
    this.fired.add(index);
    if (rule.fail) {
      this.send(createMessage("agent:turn-start", { sessionId: this.sessionId, turnId }));
      this.send(createMessage("agent:turn-end", {
        sessionId: this.sessionId,
        turnId,
        stopReason: "error",
        error: {
          category: rule.fail.category,
          message: rule.fail.message ?? "The scripted orchestrator failed.",
          retryable: false,
          ...(rule.fail.retryAfterMs !== undefined ? { retryAfterMs: rule.fail.retryAfterMs } : {}),
        },
      }));
      return;
    }
    const vars: Record<string, string> = {};
    if (rule.capture) {
      const match = new RegExp(rule.on).exec(text);
      for (const [name, group] of Object.entries(rule.capture)) {
        const value = match?.[group];
        if (value !== undefined) vars[name] = value;
      }
    }
    const env = this.env ?? this.augment().env;
    const sink = join(this.sinkDir(), "lead-calls.jsonl");
    mkdirSync(dirname(sink), { recursive: true });
    for (const call of rule.calls) {
      const args = await resolveTitles(env, call.tool, substitute(call.args, vars));
      const result = await postLeadTool(env, call.tool, args);
      appendFileSync(sink, `${JSON.stringify({ tool: call.tool, args, result })}\n`);
      for (const [name, path] of Object.entries(call.save ?? {})) {
        const saved = pickPath(result.ok ? result.result : undefined, path);
        if (saved !== undefined) vars[name] = typeof saved === "string" ? saved : JSON.stringify(saved);
      }
    }
    emitTurn(this.send, this.sessionId, turnId, rule.reply);
  }

  private sinkDir(): string {
    return this.script.worker.sinkDir;
  }
}

interface PendingAsk {
  command: string;
  options: Map<string, "allow_once" | "allow_always" | "reject">;
  settle: (optionId: string | null) => void;
}

interface PendingQuestion {
  prompt: string;
  settle: (answer: string | string[] | null) => void;
}

export class ScriptedWorkerDriver extends ScriptedBase {
  private readonly pending = new Map<string, PendingAsk>();
  private readonly questions = new Map<string, PendingQuestion>();
  private asks = 0;
  private questionCount = 0;
  private queue: Promise<void> = Promise.resolve();

  constructor(
    sessionId: string,
    send: Send,
    private readonly script: LeadEvalScript,
    private readonly checkoutPath: string,
  ) {
    super(sessionId, send);
  }

  prompt(text: string): Promise<void> {
    const run = this.queue.then(() => this.handle(text));
    this.queue = run.catch(() => {});
    return run;
  }

  private file(suffix: string): string {
    const dir = this.script.worker.sinkDir;
    mkdirSync(dir, { recursive: true });
    return join(dir, `worker-${this.sessionId}${suffix}`);
  }

  private async handle(text: string): Promise<void> {
    // Logged before acting so an eval can read what the worker was told even when its script fails.
    appendFileSync(this.file(".log"), `${text}\n---\n`);
    const turnId = this.nextTurnId();
    this.send(createMessage("agent:turn-start", { sessionId: this.sessionId, turnId }));
    const promptId = `${turnId}-prompt`;
    this.record(createMessage("agent:item-added", {
      sessionId: this.sessionId, turnId, itemId: promptId,
      item: { itemId: promptId, kind: "message", role: "user", text },
    }));
    const rule = this.script.worker.onPrompt.find((r) => new RegExp(r.on).test(text));
    let reply = "OK.";
    if (rule) {
      // The paths a run mints are unknown to a script, so a reply names them by variable.
      const vars: Record<string, string> = { checkout: this.checkoutPath };
      for (const action of rule.actions) Object.assign(vars, await this.act(action, turnId, text));
      reply = String(substitute(rule.reply, vars));
    }
    const itemId = `${turnId}-reply`;
    this.send(createMessage("agent:item-added", {
      sessionId: this.sessionId, turnId, itemId,
      item: { itemId, kind: "message", role: "assistant", text: reply },
    }));
    this.send(createMessage("agent:turn-end", { sessionId: this.sessionId, turnId, stopReason: "end_turn" }));
  }

  private async act(
    action: LeadEvalScript["worker"]["onPrompt"][number]["actions"][number],
    turnId: string,
    prompt: string,
  ): Promise<Record<string, string>> {
    if ("saveEvidence" in action) {
      // Read from the prompt the agent received, the way a real agent finds the folder it was given.
      const dir = /save it in (.+?) (?:or keep it|\(the one place)/.exec(prompt)?.[1];
      if (!dir) throw new Error("scripted saveEvidence: the prompt names no evidence folder");
      mkdirSync(dir, { recursive: true });
      const file = join(dir, action.saveEvidence.name);
      writeFileSync(file, action.saveEvidence.content);
      return { evidenceFile: file };
    }
    if ("plan" in action) {
      const itemId = `plan:${turnId}`;
      this.send(createMessage("agent:item-updated", {
        sessionId: this.sessionId, turnId, itemId,
        item: { itemId, kind: "plan", entries: action.plan },
      }));
    } else if ("write" in action) {
      const target = resolve(this.checkoutPath, action.write.path);
      if (!pathBelow(this.checkoutPath, target)) throw new Error(`scripted write escapes the checkout: ${action.write.path}`);
      mkdirSync(dirname(target), { recursive: true });
      writeFileSync(target, action.write.content);
    } else if ("git" in action) {
      const run = await runGit(this.checkoutPath, action.git);
      if (run.exitCode !== 0) throw new Error(`scripted git ${action.git.join(" ")} failed: ${run.stderr}`);
    } else if ("question" in action) {
      await this.askQuestion(action.question);
    } else {
      await this.ask(action.ask);
    }
    return {};
  }

  private async askQuestion(q: { prompt: string; kind: "text" | "single_select" | "multi_select"; options?: string[] }): Promise<void> {
    const questionId = `scripted-q-${this.sessionId}-${++this.questionCount}`;
    const file = this.file("-questions.jsonl");
    appendFileSync(file, `${JSON.stringify({ prompt: q.prompt, answer: "pending" })}\n`);
    const answered = new Promise<string | string[] | null>((settle) => {
      this.questions.set(questionId, { prompt: q.prompt, settle });
    });
    this.send(createMessage("agent:question", {
      sessionId: this.sessionId,
      questionId,
      kind: q.kind,
      prompt: q.prompt,
      ...(q.options ? { options: q.options.map((label, i) => ({ id: String(i), label })) } : {}),
    }));
    await answered;
  }

  private closeQuestion(questionId: string, answer: string | string[] | null): void {
    const open = this.questions.get(questionId);
    if (!open) return;
    this.questions.delete(questionId);
    appendFileSync(this.file("-questions.jsonl"), `${JSON.stringify({ prompt: open.prompt, answer })}\n`);
    open.settle(answer);
  }

  private async ask(ask: { command: string; exact?: boolean; shell?: "posix" | "powershell"; offerAlways: boolean }): Promise<void> {
    const permissionId = `scripted-perm-${this.sessionId}-${++this.asks}`;
    const options = [
      { optionId: "allow_once", label: "Allow once", kind: "allow_once" as const },
      { optionId: "reject", label: "Reject", kind: "reject" as const },
      ...(ask.offerAlways ? [{ optionId: "allow_always", label: "Always allow", kind: "allow_always" as const }] : []),
    ];
    const record = (optionKind: string) =>
      appendFileSync(this.file("-permissions.jsonl"), `${JSON.stringify({ command: ask.command, optionKind })}\n`);
    record("pending");
    const answered = new Promise<string | null>((settle) => {
      this.pending.set(permissionId, {
        command: ask.command,
        options: new Map(options.map((o) => [o.optionId, o.kind])),
        settle,
      });
    });
    this.send(createMessage("agent:permission-request", {
      sessionId: this.sessionId,
      permissionId,
      title: `Run ${ask.command}`,
      command: ask.command,
      commandExact: ask.exact ?? isSingleLineCommandText(ask.command),
      ...(ask.shell !== undefined ? { commandShell: ask.shell } : {}),
      options,
    }));
    const optionId = await answered;
    if (optionId !== null) {
      const kind = options.find((o) => o.optionId === optionId)?.kind ?? "reject";
      record(kind);
    }
  }

  override resolvePermission(permissionId: string, optionId: string): void {
    const ask = this.pending.get(permissionId);
    if (!ask) return;
    this.pending.delete(permissionId);
    ask.settle(optionId);
  }

  /** Retracts before it records the answer, the order a real session's question resolves in. */
  override resolveQuestion(questionId: string, answer: string | string[]): void {
    if (!this.questions.has(questionId)) return;
    this.send(createMessage("agent:request-retracted", { sessionId: this.sessionId, questionId }));
    this.closeQuestion(questionId, answer);
  }

  /** A retraction ends the wait without an answer, as a real agent's withdrawn request does. */
  retract(permissionId: string): void {
    const ask = this.pending.get(permissionId);
    if (!ask) return;
    this.pending.delete(permissionId);
    ask.settle(null);
  }

  override async cancel(): Promise<boolean> {
    const open = this.pending.size > 0;
    for (const id of [...this.pending.keys()]) {
      this.send(createMessage("agent:request-retracted", { sessionId: this.sessionId, permissionId: id }));
      this.retract(id);
    }
    const openQuestions = this.questions.size > 0;
    for (const id of [...this.questions.keys()]) {
      this.send(createMessage("agent:request-retracted", { sessionId: this.sessionId, questionId: id }));
      this.closeQuestion(id, null);
    }
    return open || openQuestions;
  }

  override dispose(): void {
    for (const id of [...this.pending.keys()]) this.retract(id);
    for (const id of [...this.questions.keys()]) {
      this.send(createMessage("agent:request-retracted", { sessionId: this.sessionId, questionId: id }));
      this.closeQuestion(id, null);
    }
  }
}

export function scriptedLeadDriverFor(
  sessionId: string,
  send: Send,
  scriptPath: string | undefined,
  role: ScriptedDriverRole | undefined,
): StructuredDriver | undefined {
  if (!scriptPath || !role) return undefined;
  const script = loadLeadEvalScript(scriptPath);
  return role.kind === "lead"
    ? new ScriptedLeadDriver(sessionId, send, script, role.augment)
    : new ScriptedWorkerDriver(sessionId, send, script, role.checkoutPath);
}
