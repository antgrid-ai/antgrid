import { join } from "node:path";
import { writeFileSync, unlinkSync, readFileSync, mkdirSync } from "node:fs";
import { spawn } from "node:child_process";
import { z } from "zod";
import { memoryBootstrapFrom } from "antgrid-agents/memory-guidance";
import { logger } from "./logger";
import { resolveAbDir } from "./antgrid-dir";
import { memoryFailure } from "./memory";
import { LEAD_ERRORS, LeadRefusal, type LeadToolResult } from "./lead/contracts";
const log = logger.child({ component: "api-server" });
import { agentNotification, createMessage, type AbMessage } from "./protocol";
import { AGENTS, BY_HOOK_NAME } from "./agent-runtime";
import type { TerminalManager } from "./terminal-manager";
import type { FollowUpChannel } from "./agents/open-prompts";
import type { AbConfig } from "./config";
import type { ProjectInfo } from "./file-watcher";
import {
  PublishArtifactBodySchema,
  BusRequestBodySchema,
  SendBodySchema,
  type SendResultView,
  type SessionBusApi,
} from "./session-bus/api";
import { ARTIFACT_CHUNK_BYTES, BUS_RUNG_REPORT_WAIT_MS } from "./session-bus/constants";
import { SESSION_BUS_ERRORS, isRefusal, refuse, type SessionBusRefusal } from "./session-bus/errors";
import {
  SCHEDULER_AGENT_ERRORS,
  SchedulerRefusal,
  type SchedulerAgentMethod,
} from "./scheduler/agent";

/** One `/scheduler/*` call as the route received it. The route proves nothing
 *  about WHO is calling: it forwards the claimed slot and run id, and the core
 *  decides whether they name a live session. */
export interface SchedulerCall {
  terminalId?: string;
  runId?: string;
  method: SchedulerAgentMethod;
  params: Record<string, unknown>;
}

export interface MemoryCall {
  terminalId?: string;
  runId?: string;
  request: unknown;
}

const MemoryBootstrapRequestSchema = z.strictObject({ runId: z.string().optional() });

const SCHEDULER_ROUTES: Record<string, SchedulerAgentMethod> = {
  list: "list",
  runs: "runs",
  create: "create",
  update: "update",
  delete: "delete",
  "run-now": "runNow",
};

/** The tree one caller of this API works in: its own `antgrid.yaml`, and the
 *  filesystem root a command it names must run against. */
export interface CallerCheckout {
  id: string;
  path: string;
  config: AbConfig;
}

export interface AgentContext {
  acceptsHookRun?: (terminalId: string | undefined, runId: string | undefined) => boolean;
  /** Whether the user typed into this terminal after [raisedAt]. */
  answeredSince?: (terminalId: string, raisedAt: number) => boolean;
  manager: () => TerminalManager | null;
  config: () => AbConfig;
  project: () => ProjectInfo;
  sendAb: (msg: AbMessage) => void;
  /** Which checkout a caller's terminal actually runs in. This API is per CORE,
   *  so an isolated session's agent reaches it on the same port main's does and
   *  the slot it was spawned with (`ANTGRID_TERMINAL_ID`, forwarded into the MCP
   *  server's environment) is the only thing that says which tree is its own —
   *  checkout-scoped routing one level below the message plane. Wired in
   *  buildAgentCore; absent, or an id no terminal claims, is the project's own
   *  checkout, which is also what a terminal-less caller gets. */
  checkoutFor?: (terminalId?: string) => CallerCheckout;
  /** Current session name for a slot id, for the notification title. Wired in
   *  buildAgentCore to SessionManager.get(); undefined for service PTYs. */
  sessionName?: (terminalId: string) => string | undefined;
  /** Forwarded a validated /session-title POST from an injected agent hook/
   *  plugin. Wired in buildAgentCore to resolve + feed the SessionNamer. */
  onSessionTitle?: (body: SessionTitleBody) => void;
  /** Forwarded a validated /handler-event POST from an injected agent hook. */
  onHandlerEvent?: (body: HandlerEventBody) => void;
  /** True when a hook's `awaiting_input` for this slot can only be the generic
   *  post-completion idle nudge, because the slot's own turn already ended.
   *  Wired in buildAgentCore to the owner's work-status reduction — the same
   *  fold that already skips the nudge's phone push, so the two rules cannot
   *  drift apart.
   *
   *  ABSENT MEANS FORWARD, and that is the safe direction: a genuine mid-turn
   *  block that never reaches the core leaves a blocked agent unnoticed,
   *  with no further event able to raise it. */
  isStaleIdleNudge?: (terminalId: string) => boolean;
  /** /notify only: when this slot has nothing on record waiting on the user,
   *  close any turn still open on it and answer true — the nudge says the
   *  agent is at its prompt and nothing more, so the route drops it rather than
   *  light the session up as needing the user. Wired in buildAgentCore to the
   *  owner's reduction ({@link isIdleAtPrompt}) AND the open agent prompts: the
   *  nudge names no tool, so the open-prompt drop above it cannot catch a held
   *  AskUserQuestion.
   *
   *  Deliberately not asked by /handler-event: that drop stays on
   *  {@link isStaleIdleNudge}, so a supervisor still hears about the open turn. */
  absorbIdleNudge?: (terminalId: string) => boolean;
  /** True when the AGENT is already displaying [promptTool]'s own prompt on this
   *  slot — an AskUserQuestion, reported by its pre/post tool hooks. Claude
   *  schedules a permission notification seconds after any prompt appears, so
   *  the same block is announced twice: once with the question text, once as a
   *  generic "Permission needed". Wired in buildAgentCore rather than read off
   *  any one consumer, because the second announcement has to be suppressed
   *  for an UNARMED session too.
   *
   *  Asked about a PROMPT, never about the slot: an agent batches
   *  AskUserQuestion alongside a Bash call that needs approving, and a slot-wide
   *  answer silences the approval nobody has been told about. An unnamed tool is
   *  answered NO by the owner for the same reason.
   *
   *  ABSENT MEANS NO PROMPT IS OPEN — the opposite reading from
   *  {@link isStaleIdleNudge}, and safe for the same reason: this predicate can
   *  only ever silence, so an unwired owner must forward everything. */
  hasOpenAgentPrompt?: (terminalId: string, promptTool: string | undefined) => boolean;
  /** The bounded answer {@link hasOpenAgentPrompt} refuses to give: should a
   *  permission notification that names NO tool be read as the follow-up of a
   *  prompt already on screen on this slot? A terminal Claude never names the
   *  tool (issue #258), so without this every AskUserQuestion pushes twice.
   *  A yes is spent: each prompt absorbs at most one such notification per
   *  route, shortly after it opened. See `OpenAgentPrompts.claimUnnamedFollowUp`.
   *  Absent means no, for the reason given on {@link hasOpenAgentPrompt}. */
  claimUnnamedPromptFollowUp?: (terminalId: string, channel: FollowUpChannel) => boolean;
  /** Called when an injected hook pings /hook-alive, the drift probe for any
   *  agent whose `hooks.posts` declares that path. */
  onHookAlive?: (terminalId: string) => void;
  /** Called when a turn-start hook pings /turn-start (a fresh turn began), so
   *  the control-plane work status resets to "working". `terminalId` is the slot
   *  the hook was stamped with, when it posted one — absent when the hook had no
   *  ANTGRID_TERMINAL_ID in its env, which still resets the project-level
   *  status. Bridge-internal: this never emits an app-facing frame — unlike
   *  /notify, a turn-start is not a user-facing notification. */
  onTurnStart?: (terminalId?: string) => void;
  /** Called when a per-tool-call hook pings /turn-activity — a catch-all
   *  "the agent is still here" signal, not a turn boundary. Re-opens the turn
   *  if a Stop hook closed it early, but unlike {@link onTurnStart} it must
   *  never clear a pending request or a call-to-action notification: a
   *  sibling tool completing while the same turn is waiting on a question or
   *  a permission prompt must not make that block disappear. Bridge-internal:
   *  like onTurnStart, this never emits an app-facing frame. */
  onTurnActivity?: (terminalId?: string) => void;
  /** The session bus, when this core built one. Every decision the
   *  `/session-bus/*` routes make is made in here, so the MCP tools above them
   *  stay a transport and cannot answer differently from the routes. Absent
   *  means the core has no bus at all (a test core, or one built before the
   *  session manager was ready), and every route answers 503 rather than
   *  refusing the caller — which would leave an agent unable to publish with
   *  nothing saying why. */
  sessionBus?: SessionBusApi;
  /** Answers a `/scheduler/*` call: binds the claimed slot and run id to a live
   *  session, resolves its identity, and hands it to the host's scheduler. It
   *  resolves to the success body and rejects with a {@link SchedulerRefusal}
   *  (or a ZodError the route flattens). Absent means this core has no scheduler
   *  plumbing at all, and every route answers SCHEDULER_UNAVAILABLE. */
  scheduler?: (call: SchedulerCall) => Promise<Record<string, unknown>>;
  memory?: (call: MemoryCall) => Promise<Record<string, unknown>>;
  /** `LeadService.tool`. Absent while the lead is off or not built in this
   *  process, which `/lead/tool` answers as unavailable rather than as a
   *  refusal the caller could mistake for a wrong secret. */
  lead?: (call: { terminalId?: string; secret?: unknown; name: unknown; args: unknown; callId?: string }) => Promise<LeadToolResult>;
  /** A lead-made worker (its marker counts). */
  leadOwned?: (sessionId: string) => boolean;
  /** Any row with a lead role (its marker counts). */
  leadRow?: (sessionId: string) => boolean;
  /** Side-effect free; see `SessionManager.isLiveRun`. Absent reads as no live run. */
  isLiveRun?: (sessionId: string, runId: string) => boolean;
}

const VERSION = "0.1.0";

/**
 * The hook-name vocabulary a loopback post may identify itself by (`claude`,
 * `cursor`, … — NOT registry keys), derived from the registry rather than
 * listed.
 *
 * Hand-listing it is a silent break: an agent whose `hookName` is missing here
 * has its posts rejected 400, and `runHookInvocation` swallows the failure — so
 * the new agent launches, runs, and simply never names its sessions, with no
 * compile error and no log line to find.
 */
const HOOK_AGENT_NAMES = Object.keys(BY_HOOK_NAME) as [string, ...string[]];

export const NotifyBodySchema = z.object({
  runId: z.string().min(1).optional(),
  // Mirrors the notificationType enum in protocol.ts — validated here so the
  // bridge never emits a schema-invalid message onto the E2E channel. A member
  // present there and missing here is not a compile error: the post is answered
  // 400, `runHookInvocation` ignores every response, and that notification
  // simply never arrives again.
  type: z.enum(["task_complete", "permission_request", "awaiting_input", "question", "idle", "error"]),
  message: z.string().optional(),
  // Slot id (== ANTGRID_TERMINAL_ID) — names the session in the title.
  terminalId: z.string().optional(),
  // Hooks post pointers and the bridge reads.
  transcriptPath: z.string().optional(),
  agent: z.enum(HOOK_AGENT_NAMES).optional(),
  // The AGENT-side tool this notification is about (`Bash`, `AskUserQuestion`),
  // when the poster could name one. It is what the open-prompt suppression
  // matches on, so a second, unrelated block on the same slot still lands.
  // Never on the wire: the app is shown the message, not the tool.
  promptTool: z.string().optional(),
  // The agent's permission mode when it posted (Claude's `permission_mode`).
  // Logged only: in auto mode a prompt the classifier later approves still
  // announces itself, and nothing else tells the two apart after the fact.
  permissionMode: z.string().optional(),
  // When the prompt went up (epoch ms), from an agent that does not wait for its
  // hook. It tells an alert the user has already answered from a live one, and
  // two prompts with the same words from one reported twice.
  raisedAt: z.number().optional(),
});

export const SessionTitleSchema = z.object({
  runId: z.string().min(1).optional(),
  terminalId: z.string().min(1),
  sessionId: z.string().min(1),
  /** The message the user just submitted, from an agent with a PRE-turn hook
   *  (only Claude has one). Its presence is what makes this post a request to
   *  name the session now rather than a report that a turn ended, so it must
   *  never be set on a turn-end post. */
  prompt: z.string().optional(),
  transcriptPath: z.string().optional(),
  agent: z.enum(HOOK_AGENT_NAMES).optional(),
  titleOnly: z.boolean().optional(),
});
export type SessionTitleBody = z.infer<typeof SessionTitleSchema>;

const HandlerEventSchema = z.object({
  runId: z.string().min(1).optional(),
  terminalId: z.string().min(1),
  agent: z.string().optional(),
  // `turn_interrupted`: the turn ended without a Stop (Esc, Ctrl+C, a denied
  // permission dialog), so every prompt it was showing is gone with it.
  event: z.enum([
    "turn_end", "awaiting_input", "question", "prompt_answered",
    "limit_hit", "limit_cleared", "turn_failed", "turn_interrupted",
  ]),
  transcriptPath: z.string().optional(),
  sessionId: z.string().optional(),
  // `question` only: what the agent asked, so the escalation body can say it
  // rather than "Agent asks a question". Deliberately unbounded — a body
  // rejected here is a 400 nobody reads and a blocked agent nobody hears
  // about, so the poster clips instead.
  detail: z.string().optional(),
  // The agent's own id for the prompt. A `question` carries it so the
  // `prompt_answered` reporting the same id retires exactly that row. Absent
  // means the agent named none — never "", which the engine reads as "every
  // prompt on this session is gone".
  promptId: z.string().optional(),
  // Which agent-side tool the prompt belongs to: declared by `question`, parsed
  // out of the CLI's sentence by `awaiting_input`. Mirrors NotifyBodySchema's
  // field of the same name, because the paired posts of one hook invocation ask
  // the host the same question and must not be answered differently.
  promptTool: z.string().optional(),
  // Lifecycle detail: when the provider's limit window ends (epoch ms; absent →
  // the engine's fallback wait) and what the driver called the failure.
  resetsAt: z.number().optional(),
  errorClass: z.string().optional(),
  // `awaiting_input` only: the poster's own reading of the message it saw — true
  // when it looks like the agent's generic idle nudge, false when the same hook
  // classified it as a live block. Nothing else can tell them apart, and the
  // paired /notify from the SAME invocation is decided on it, so the drop below
  // has to read it or the two answers disagree. Absent = the poster did not say.
  idleNudge: z.boolean().optional(),
  // `turn_end` only: nothing the agent asked in this turn is still open. Sent by
  // an agent that has no other way to report a prompt as answered.
  closesPrompts: z.boolean().optional(),
});
export type HandlerEventBody = z.infer<typeof HandlerEventSchema>;

export interface ApiServerHandle {
  readonly port: number;
  stop(): void;
}

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/** A lead refusal in the body the MCP profile relays to the agent. `status`
 *  overrides the code's own for the two answers that are about the route
 *  rather than the call (wrong method, no lead service). */
function leadJson(
  code: keyof typeof LEAD_ERRORS,
  message: string,
  status: number = LEAD_ERRORS[code],
  detail?: Record<string, unknown>,
): Response {
  return json({ ok: false, error: { code, message, ...(detail ? { detail } : {}) } }, status);
}

function textResponse(data: string, status = 200) {
  return new Response(data, { status, headers: { "Content-Type": "text/plain" } });
}

/** One rendering for every session-bus answer: a refusal becomes its own status
 *  and code, a result becomes 200. The status comes from `SESSION_BUS_ERRORS`, so
 *  a route and the tool calling it can never disagree about what a code means. */
function sessionBusJson(result: unknown): Response {
  if (isRefusal(result)) {
    return json({
      error: result.error,
      code: result.code,
      ...(result.remoteCode ? { remoteCode: result.remoteCode } : {}),
      ...(result.held ? { held: result.held } : {}),
    }, SESSION_BUS_ERRORS[result.code]);
  }
  return json(result);
}

function sessionBusPost<T>(schema: z.ZodType<T>, body: unknown, run: (b: T) => unknown): Response {
  const parsed = schema.safeParse(body);
  if (!parsed.success) return json({ error: "Invalid body" }, 400);
  return sessionBusJson(run(parsed.data));
}

/** Report a receipt after the asynchronous send; later receipts remain visible on the thread. */
async function sessionBusSend<T>(
  bus: SessionBusApi,
  schema: z.ZodType<T>,
  body: unknown,
  run: (b: T) => Promise<SendResultView | SessionBusRefusal>,
): Promise<Response> {
  const parsed = schema.safeParse(body);
  if (!parsed.success) return json({ error: "Invalid body" }, 400);
  const result = await run(parsed.data);
  if (isRefusal(result)) return sessionBusJson(result);
  const reached = await bus.awaitRung(result.messageId, BUS_RUNG_REPORT_WAIT_MS);
  const { heldReason: _held, refusedCode: _refused, retryUntil, ...rest } = result;
  return json({
    ...rest,
    rung: reached.rung,
    ...(reached.rung === "held" && retryUntil !== undefined ? { retryUntil } : {}),
    ...(reached.heldReason === undefined ? {} : { heldReason: reached.heldReason }),
    ...(reached.refusedCode === undefined ? {} : { refusedCode: reached.refusedCode }),
    sent: reached.rung !== "held",
    held: reached.rung === "held",
  });
}

function schedulerRefusal(code: keyof typeof SCHEDULER_AGENT_ERRORS, message: string): Response {
  return json({ error: message, code }, SCHEDULER_AGENT_ERRORS[code]);
}

/** One sentence per offending field, so the agent that sent the call can fix it
 *  without reading a schema dump. */
function flattenZodError(error: z.ZodError): string {
  const sentences = error.issues.map((issue) => {
    const field = issue.path.join(".");
    return field ? `${field}: ${issue.message}` : issue.message;
  });
  return sentences.join("; ");
}

/** A non-negative integer query param, or [fallback] for anything else. A caller
 *  that spelled a range badly reads from the start rather than being refused:
 *  the artifact read is clamped to one chunk on the bridge side anyway. */
function intParam(url: URL, name: string, fallback: number): number {
  const raw = url.searchParams.get(name);
  if (raw === null) return fallback;
  const n = Number.parseInt(raw, 10);
  return Number.isFinite(n) && n >= 0 ? n : fallback;
}

// Cursor merges hook tiers, so a machine with both the project-tier entries
// (integration installer) and the user-tier entries (spawn augmenter) runs two
// identical hook processes per event, and both POST /notify. Collapse exact
// duplicates inside a short window so the phone gets one notification.
const NOTIFY_DEDUP_WINDOW_MS = 5_000;

export function startApiServer(ctx: AgentContext): ApiServerHandle {
  const recentNotifies = new Map<string, number>();

  /** The checkout the caller of this request works in. A caller names itself
   *  with `?terminalId=`; anything else is answered out of the project's own
   *  checkout, which is what every pre-checkout caller already got. */
  function callerCheckout(url: URL): CallerCheckout {
    const terminalId = url.searchParams.get("terminalId") ?? undefined;
    return ctx.checkoutFor?.(terminalId)
      ?? { id: "main", path: ctx.project().path, config: ctx.config() };
  }

  /** Whether `?terminalId=&runId=` name a live run. The slot alone proves
   *  nothing: `GET /terminals?all=true` lists agent slot ids, and the run id is
   *  what only the session's own process tree was handed. */
  function callerRun(url: URL): boolean {
    const terminalId = url.searchParams.get("terminalId");
    const runId = url.searchParams.get("runId");
    return !!terminalId && !!runId && ctx.isLiveRun?.(terminalId, runId) === true;
  }

  const LEAD_OWNED_CALLER_MESSAGE = "This session cannot use this tool.";

  /** Whether the query names a lead row as the caller. */
  function leadRowCaller(url: URL): boolean {
    const terminalId = url.searchParams.get("terminalId");
    return !!terminalId && ctx.leadRow?.(terminalId) === true;
  }

  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(req) {
      const url = new URL(req.url);
      const path = url.pathname;

      // The lead's tool surface. The route passes raw input through: the
      // service's choke point is what decides who is calling and what is valid.
      if (path === "/lead/tool") {
        if (req.method !== "POST") return leadJson("INVALID_ARGUMENT", "The orchestrator's tool route takes POST.", 405);
        if (req.headers.get("host") !== `127.0.0.1:${server.port}`
          || !(req.headers.get("content-type") ?? "").toLowerCase().startsWith("application/json")) {
          return leadJson("NOT_THE_LEAD", "This tool is only for this project's orchestrator.");
        }
        if (!ctx.lead) return leadJson("INTERNAL", "The orchestrator is not available in this process.", 503);
        // Hex and dashes only, so a header cannot put anything else into the log.
        const rawCallId = req.headers.get("x-antgrid-lead-call") ?? "";
        const callId = /^[0-9a-f-]{1,64}$/.test(rawCallId) ? rawCallId : undefined;
        // Logged before the body is read, so a stall reading it is told apart from a call that never arrived.
        log.info({ component: "lead", callId }, "lead_tool_arrived");
        let raw: unknown;
        try { raw = await req.json(); } catch { raw = undefined; }
        const body = (typeof raw === "object" && raw !== null && !Array.isArray(raw) ? raw : {}) as Record<string, unknown>;
        log.info({ component: "lead", callId, tool: typeof body.name === "string" ? body.name : "?" }, "lead_tool_received");
        try {
          const result = await ctx.lead({
            terminalId: url.searchParams.get("terminalId") ?? undefined,
            secret: body.secret,
            name: body.name,
            args: body.args,
            ...(callId ? { callId } : {}),
          });
          return json(result);
        } catch (err) {
          if (err instanceof LeadRefusal) return leadJson(err.code, err.message, undefined, err.detail);
          log.warn({ component: "lead", errorName: err instanceof Error ? err.name : typeof err }, "lead tool failed");
          return leadJson("INTERNAL", "The orchestrator's tool failed.");
        }
      }

      if (req.method === "GET" && path === "/health") {
        return json({ ok: true, version: VERSION });
      }

      if (req.method === "GET" && path === "/config") {
        if (leadRowCaller(url)) return json({ error: "LEAD_OWNED_CALLER" }, 403);
        const config = callerCheckout(url).config;
        return json({
          commands: config.commands ?? [],
          services: config.services ?? [],
          ports: config.ports ?? [],
        });
      }

      if (req.method === "GET" && path === "/terminals") {
        if (leadRowCaller(url)) return json({ error: "LEAD_OWNED_CALLER" }, 403);
        const mgr = ctx.manager();
        if (!mgr) return json({ error: "Agent not ready" }, 503);

        const all = url.searchParams.get("all") === "true";
        const caller = callerCheckout(url);
        let terminals = mgr.getStatus();
        if (!all) {
          terminals = terminals.filter((t) => t.type !== "agent");
        }
        // A core runs the terminals of every checkout under it, so a caller
        // inside an isolated session must see its own and no one else's — the
        // scrollback of another session's agent is not context, it is someone
        // else's conversation.
        if (ctx.checkoutFor) {
          terminals = terminals.filter((t) => ctx.checkoutFor!(t.terminalId).id === caller.id);
        }
        return json(terminals);
      }

      if (req.method === "GET" && path.startsWith("/terminals/") && path.endsWith("/scrollback")) {
        if (leadRowCaller(url)) return json({ error: "LEAD_OWNED_CALLER" }, 403);
        const scrollbackMatch = path.match(/^\/terminals\/([^/]+)\/scrollback$/);
        if (!scrollbackMatch) return json({ error: "Not found" }, 404);
        const mgr = ctx.manager();
        if (!mgr) return json({ error: "Agent not ready" }, 503);

        const terminalId = decodeURIComponent(scrollbackMatch[1]);
        // Same answer as a terminal that does not exist, deliberately: a caller
        // in another checkout must not learn this one is there.
        if (ctx.checkoutFor && ctx.checkoutFor(terminalId).id !== callerCheckout(url).id) {
          return json({ error: "Terminal not found" }, 404);
        }
        const snap = mgr.getScrollback(terminalId);
        if (snap === null) {
          return json({ error: "Terminal not found" }, 404);
        }
        return textResponse(snap.text);
      }

      if (req.method === "POST" && path.startsWith("/commands/") && path.endsWith("/run")) {
        const cmdMatch = path.match(/^\/commands\/([^/]+)\/run$/);
        if (!cmdMatch) return json({ error: "Not found" }, 404);
        const commandName = decodeURIComponent(cmdMatch[1]);
        const commandCaller = url.searchParams.get("terminalId");
        if (commandCaller && (ctx.leadRow?.(commandCaller) || ctx.leadOwned?.(commandCaller))) {
          return json({ error: "LEAD_OWNED_CALLER" }, 403);
        }
        // The slot is only a claim; without a live run behind it any process
        // that read the slot list could run the project's commands.
        if (!callerRun(url)) return json({ error: "NOT_A_SESSION" }, 403);
        // Both the definition and the tree it runs in come from the CALLER's
        // checkout: an isolated session's agent running `build` against main's
        // working tree builds another session's uncommitted work and reads the
        // result as its own.
        const caller = callerCheckout(url);
        const project = ctx.project();

        const cmdConfig = caller.config.commands?.find((c) => c.name === commandName);
        if (!cmdConfig) {
          return json({ error: `Unknown command: ${commandName}` }, 404);
        }

        // Enforce confirm gate — same security boundary as the WebSocket handler
        if (cmdConfig.confirm) {
          let confirmed = false;
          try {
            const body = await req.json() as { confirmed?: boolean };
            confirmed = body.confirmed === true;
          } catch { /* no body or invalid JSON → not confirmed */ }
          if (!confirmed) {
            return json({ error: `Command '${commandName}' requires confirmation. Pass { "confirmed": true } in request body.` }, 403);
          }
        }

        const args = cmdConfig.args ?? [];
        const cwd = cmdConfig.workingDir ?? caller.path;
        const env = cmdConfig.env ? { ...process.env, ...cmdConfig.env } : undefined;

        try {
          const proc = spawn(cmdConfig.command, args, {
            cwd,
            env,
            shell: true,
            stdio: ["ignore", "pipe", "pipe"],
          });

          const MAX_OUTPUT = 1024 * 1024;
          const chunks: string[] = [];
          let outputLen = 0;

          const collectStream = (stream: NodeJS.ReadableStream) => {
            stream.on("data", (chunk: Buffer) => {
              const text = chunk.toString();
              if (outputLen < MAX_OUTPUT) {
                chunks.push(text);
                outputLen += text.length;
              }
              ctx.sendAb(createMessage("command:output", {
                projectId: project.id,
                checkoutId: caller.id,
                commandName,
                data: text,
              }));
            });
          };

          if (proc.stdout) collectStream(proc.stdout);
          if (proc.stderr) collectStream(proc.stderr);

          const exitCode = await new Promise<number | null>((resolve) => {
            proc.on("close", resolve);
            proc.on("error", (err) => {
              chunks.push(`Error: ${err.message}\n`);
              resolve(1);
            });
          });

          ctx.sendAb(createMessage("command:done", {
            projectId: project.id,
            checkoutId: caller.id,
            commandName,
            exitCode,
          }));

          return json({ exitCode, output: chunks.join("") });
        } catch (err) {
          return json({ error: String(err) }, 500);
        }
      }

      if (req.method === "POST" && path === "/notify") {
        let raw: unknown;
        try {
          raw = await req.json();
        } catch {
          return json({ error: "Invalid JSON body" }, 400);
        }
        const parsed = NotifyBodySchema.safeParse(raw);
        if (!parsed.success) return json({ error: "Invalid body" }, 400);
        if (ctx.acceptsHookRun?.(parsed.data.terminalId, parsed.data.runId) === false) return json({ ok: true, stale: true });
        // Logged before any drop below so a status the user disputes can be
        // traced to the notification that set it, and the mode it arrived in.
        log.info("notify %s for %s (tool %s, permission mode %s): %s", parsed.data.type,
          parsed.data.terminalId ?? "unattributed", parsed.data.promptTool ?? "none",
          parsed.data.permissionMode ?? "unknown", parsed.data.message ?? "");
        // `awaiting_input` IS the notification hook's verdict that this is the
        // post-completion idle nudge — a live block classifies as
        // `permission_request` — so the type already carries the reading
        // /handler-event has to be told separately in its own field. Refused for
        // the reason it is refused there: the work reduction calls a nudge on a
        // resolved turn stale and leaves the dot on "done", so forwarding it
        // buzzes "Needs your input" at a session that has finished. Still 200 —
        // the hook must not see a failure.
        if (parsed.data.type === "awaiting_input"
          && parsed.data.terminalId
          && ctx.isStaleIdleNudge?.(parsed.data.terminalId)) {
          log.debug("Dropped a post-completion idle nudge for %s", parsed.data.terminalId);
          return json({ ok: true, stale: true });
        }
        // The agent is already displaying THIS tool's prompt on this slot, and
        // the `question` notification that reported it carried the question
        // text. The permission notification the CLI schedules seconds later
        // describes the SAME block and can only say "Permission needed" — one
        // block, one push. Scoped to the two ambiguous kinds: a turn end or an
        // error is a different fact and must always land.
        if ((parsed.data.type === "permission_request" || parsed.data.type === "awaiting_input")
          && parsed.data.terminalId
          && ctx.hasOpenAgentPrompt?.(parsed.data.terminalId, parsed.data.promptTool)) {
          log.debug("Dropped a re-announcing %s for %s", parsed.data.type, parsed.data.terminalId);
          return json({ ok: true, suppressed: true });
        }
        if (parsed.data.type === "permission_request"
          && parsed.data.promptTool === undefined
          && parsed.data.terminalId
          && ctx.claimUnnamedPromptFollowUp?.(parsed.data.terminalId, "notify")) {
          log.info("Dropped an unnamed permission_request for %s as the open prompt's follow-up", parsed.data.terminalId);
          return json({ ok: true, suppressed: true });
        }
        // A prompt on screen is a block whether or not its own notification has
        // folded yet, and must keep its turn open.
        if (parsed.data.type === "awaiting_input"
          && parsed.data.terminalId
          && ctx.absorbIdleNudge?.(parsed.data.terminalId)) {
          log.info("Absorbed an idle nudge for %s: nothing on record waits on the user", parsed.data.terminalId);
          return json({ ok: true, stale: true });
        }
        // The keystroke that answered it found nothing to clear, so recording it
        // now would leave the session waiting on a prompt that is gone.
        if (parsed.data.raisedAt !== undefined
          && parsed.data.terminalId
          && ctx.answeredSince?.(parsed.data.terminalId, parsed.data.raisedAt)) {
          log.info("Dropped a %s for %s that was answered before it arrived", parsed.data.type, parsed.data.terminalId);
          return json({ ok: true, stale: true });
        }
        const dedupKey = JSON.stringify(parsed.data);
        const now = Date.now();
        for (const [key, at] of recentNotifies) {
          if (now - at > NOTIFY_DEDUP_WINDOW_MS) recentNotifies.delete(key);
        }
        if (recentNotifies.has(dedupKey)) return json({ ok: true, deduped: true });
        recentNotifies.set(dedupKey, now);
        const project = ctx.project();
        const { type, terminalId, transcriptPath, agent } = parsed.data;
        // An agent that carries its final message inline wins; only an agent
        // whose spec declares a transcript reader pays for a read. Any miss
        // leaves this undefined and compose.ts falls back to the type label, so
        // detail is strictly additive to today's behavior. `agent` is a hook
        // name, hence the BY_HOOK_NAME hop.
        let message = parsed.data.message;
        if (!message && transcriptPath) {
          const key = agent ? BY_HOOK_NAME[agent] : undefined;
          const read = key ? AGENTS[key].notifyBodyFromTranscript : undefined;
          if (read) message = (await read(transcriptPath)) ?? undefined;
        }
        if (ctx.acceptsHookRun?.(parsed.data.terminalId, parsed.data.runId) === false) return json({ ok: true, stale: true });
        // Read, don't resolve: the namer pipeline already owns this title, and it
        // comes from the transcript's HEAD while the body comes from its TAIL.
        // Stale on turn 1 only — /session-title races this post and resolves
        // async, but the title is conversation-level and stable from turn 2 on.
        const sessionTitle = terminalId ? ctx.sessionName?.(terminalId) : undefined;
        ctx.sendAb(agentNotification({
          notificationType: type,
          message,
          sessionTitle,
          // Unresolved on purpose: this is whatever slot the hook was stamped
          // with, and only the SessionManager knows which ids are sessions.
          sessionId: terminalId,
          projectId: project.id,
        }));
        return json({ ok: true });
      }

      if (req.method === "POST" && path === "/turn-start") {
        // terminalId is accepted but not required — the api-server is per-core,
        // so the owning project is unambiguous without one. The id, when the
        // hook had one, scopes the open turn to that session so a sibling's
        // turn-end can't close it. Drained either way so the hook's POST doesn't
        // block on an unread body.
        let terminalId: string | undefined;
        let runId: string | undefined;
        try {
          const body = await req.json() as { terminalId?: unknown; runId?: unknown } | null;
          if (typeof body?.terminalId === "string") terminalId = body.terminalId;
          if (typeof body?.runId === "string") runId = body.runId;
        } catch { /* empty/invalid body is fine */ }
        if (ctx.acceptsHookRun?.(terminalId, runId) === false) return json({ ok: true, stale: true });
        ctx.onTurnStart?.(terminalId);
        return json({ ok: true });
      }

      if (req.method === "POST" && path === "/turn-activity") {
        // Same shape as /turn-start: terminalId is accepted but not required,
        // and the body is drained either way so the hook's POST doesn't block
        // on an unread body.
        let terminalId: string | undefined;
        let runId: string | undefined;
        try {
          const body = await req.json() as { terminalId?: unknown; runId?: unknown } | null;
          if (typeof body?.terminalId === "string") terminalId = body.terminalId;
          if (typeof body?.runId === "string") runId = body.runId;
        } catch { /* empty/invalid body is fine */ }
        if (ctx.acceptsHookRun?.(terminalId, runId) === false) return json({ ok: true, stale: true });
        ctx.onTurnActivity?.(terminalId);
        return json({ ok: true });
      }

      if (req.method === "POST" && path === "/hook-alive") {
        try {
          const body = await req.json() as { terminalId?: string; runId?: string };
          if (ctx.acceptsHookRun?.(body.terminalId, body.runId) === false) return json({ ok: true, stale: true });
          if (body.terminalId) ctx.onHookAlive?.(body.terminalId);
          return json({ ok: true });
        } catch {
          return json({ error: "Invalid JSON body" }, 400);
        }
      }

      if (req.method === "POST" && path === "/session-title") {
        let body: unknown;
        try {
          body = await req.json();
        } catch {
          return json({ error: "Invalid JSON body" }, 400);
        }
        const parsed = SessionTitleSchema.safeParse(body);
        if (!parsed.success) return json({ error: "Invalid body" }, 400);
        if (ctx.acceptsHookRun?.(parsed.data.terminalId, parsed.data.runId) === false) return json({ ok: true, stale: true });
        ctx.onSessionTitle?.(parsed.data);
        return json({ ok: true });
      }

      if (req.method === "POST" && path === "/handler-event") {
        let body: unknown;
        try { body = await req.json(); } catch { return json({ error: "Invalid JSON body" }, 400); }
        const parsed = HandlerEventSchema.safeParse(body);
        if (!parsed.success) return json({ error: "Invalid body" }, 400);
        if (ctx.acceptsHookRun?.(parsed.data.terminalId, parsed.data.runId) === false) return json({ ok: true, stale: true });
        // The agent's notification hook is stateless: it fires the identical
        // "waiting for your input" signal for a real mid-turn block and for its
        // idle nudge after the turn already ended. Only the host knows which,
        // and forwarding the second costs the core a wasted pass on a turn
        // nothing can change any more. Asked for this ONE
        // event kind — the turn/limit kinds are unambiguous and must never be
        // gated on turn state. Still 200: the hook must not see a failure.
        //
        // BOTH halves are required. The reduction is read before the paired
        // /notify of the same hook invocation has folded into it (that POST is
        // issued alongside this one and lands after), so turn state alone would
        // classify a genuine mid-turn block as an idle nudge whenever the slot's
        // last notification was a turn-end — reachable from a lost /turn-start, or
        // from a push of the bridge's own, which writes task_complete for the slot.
        // The core would then never hear the block while the same invocation's
        // /notify dotted the session "needs you", and nothing re-raises it.
        // `idleNudge` is the poster's own reading of the message, which is exactly
        // what /notify branches on: unless it says this is the nudge shape, forward.
        //
        // The second predicate answers the OTHER way this one event kind
        // arrives spuriously: the agent is displaying this tool's own prompt,
        // already reported as a `question` carrying its text, and the CLI's
        // permission notification re-announces that block seconds later saying
        // nothing new. Forwarding it costs the core a wasted pass. It is asked about the TOOL the
        // post names, so a parallel batch's Bash approval still reaches the
        // core, and it fails toward forwarding on every unknown — an unnamed
        // tool and an unwired owner both answer no.
        if (parsed.data.event === "awaiting_input" && parsed.data.idleNudge === true
          && ctx.isStaleIdleNudge?.(parsed.data.terminalId)) {
          log.debug("Dropped a post-completion idle nudge for %s", parsed.data.terminalId);
          return json({ ok: true, stale: true });
        }
        if (parsed.data.event === "awaiting_input"
          && ctx.hasOpenAgentPrompt?.(parsed.data.terminalId, parsed.data.promptTool)) {
          log.debug("Dropped a re-announced block for %s", parsed.data.terminalId);
          return json({ ok: true, stale: true });
        }
        // The same invocation's /notify asks the same question on its own
        // channel. `idleNudge === false` is the hook's word that this is a live
        // block, which is what /notify reads as `permission_request`.
        if (parsed.data.event === "awaiting_input" && parsed.data.idleNudge === false
          && parsed.data.promptTool === undefined
          && ctx.claimUnnamedPromptFollowUp?.(parsed.data.terminalId, "handler-event")) {
          log.debug("Dropped an unnamed re-announced block for %s", parsed.data.terminalId);
          return json({ ok: true, stale: true });
        }
        ctx.onHandlerEvent?.(parsed.data);
        return json({ ok: true });
      }

      if (path.startsWith("/memory/")) {
        const op = path.slice("/memory/".length);
        if (req.method !== "POST") return json({ error: { code: "INVALID_ARGUMENT", message: "Memory requires POST." } }, 405);
        if (req.headers.get("host") !== `127.0.0.1:${server.port}`
          || !(req.headers.get("content-type") ?? "").toLowerCase().startsWith("application/json")) {
          return json({ error: { code: "NOT_A_SESSION", message: "Memory requires a live Antgrid session." } }, 403);
        }
        // No lead-row refusal here: the Lead uses Memory like any session, and the caller
        // binding (resolveMemoryCaller) refuses only a lead row whose role is damaged.
        if (!ctx.memory) return json({ error: { code: "UNAVAILABLE", message: "Memory is unavailable in this process." } }, 503);
        let raw: unknown;
        try { raw = await req.json(); } catch { raw = undefined; }
        const { runId, ...params } = (typeof raw === "object" && raw !== null && !Array.isArray(raw) ? raw : {}) as Record<string, unknown>;
        try {
          if (op === "bootstrap") MemoryBootstrapRequestSchema.parse(raw);
          const result = await ctx.memory({
            terminalId: url.searchParams.get("terminalId") ?? undefined,
            runId: typeof runId === "string" ? runId : undefined,
            request: op === "bootstrap" ? { op: "status" } : { ...params, op },
          });
          if (op === "bootstrap") {
            // Hook output may enter provider instructions. Only local settings,
            // never stored content or service error details, cross this boundary.
            const bootstrap = memoryBootstrapFrom(result);
            if (!bootstrap) return json({ error: { code: "UNAVAILABLE", message: "Memory guidance is unavailable." } }, 503);
            return json(bootstrap);
          }
          return json(result);
        } catch (error) {
          const failure = memoryFailure(error);
          const status = failure.code === "BUSY" || failure.code === "UNAVAILABLE" ? 503
            : failure.code === "NOT_A_SESSION" || failure.code === "FORBIDDEN" ? 403 : 400;
          return json({ error: failure }, status);
        }
      }

      // The scheduler tools. Every route is a POST with a JSON body, so a page in
      // the user's browser cannot reach it with a simple cross-origin request, and
      // the Host check refuses a DNS-rebound name pointing at this loopback port.
      // `?terminalId=` is only a claim; the core binds it to a run id before it
      // believes it.
      if (path.startsWith("/scheduler/")) {
        const route = path.slice("/scheduler/".length);
        const method = req.method === "POST" && Object.hasOwn(SCHEDULER_ROUTES, route) ? SCHEDULER_ROUTES[route] : undefined;
        if (!method) return json({ error: "Not found" }, 404);
        if (req.headers.get("host") !== `127.0.0.1:${server.port}`) {
          return schedulerRefusal("NOT_A_SESSION", "This request did not come from a session's Antgrid MCP server.");
        }
        if (!(req.headers.get("content-type") ?? "").toLowerCase().startsWith("application/json")) {
          return schedulerRefusal("NOT_A_SESSION", "This request did not come from a session's Antgrid MCP server.");
        }
        if (!ctx.scheduler) return schedulerRefusal("SCHEDULER_UNAVAILABLE", "The scheduler is not available in this process.");
        let raw: unknown;
        try { raw = await req.json(); } catch { raw = undefined; }
        // An unreadable body is an absent one: it carries no run id, which is
        // refused as NOT_A_SESSION before any argument is looked at.
        const { runId, ...params } = (typeof raw === "object" && raw !== null && !Array.isArray(raw)
          ? raw : {}) as Record<string, unknown>;
        try {
          return json(await ctx.scheduler({
            terminalId: url.searchParams.get("terminalId") ?? undefined,
            runId: typeof runId === "string" ? runId : undefined,
            method,
            params,
          }));
        } catch (err) {
          if (err instanceof SchedulerRefusal) return schedulerRefusal(err.code, err.message);
          if (err instanceof z.ZodError) return schedulerRefusal("INVALID_ARGUMENT", flattenZodError(err));
          log.warn("scheduler %s failed: %s", method, err);
          return schedulerRefusal("SCHEDULER_ERROR", err instanceof Error ? err.message : String(err));
        }
      }

      // The session bus. Every route resolves the CALLER from `?terminalId=` —
      // the slot `ANTGRID_TERMINAL_ID` stamped into the agent's environment,
      // which the MCP server puts on every request. The terminal id IS the
      // session id for an agent session, which is what says whose artifacts are
      // being asked for; a service PTY names none and resolves to no session.
      if (path.startsWith("/session-bus/")) {
        const bus = ctx.sessionBus;
        if (!bus) return json({ error: "Session bus not available", code: "AGENT_NOT_READY" }, 503);
        const terminalId = url.searchParams.get("terminalId") ?? undefined;
        const rest = path.slice("/session-bus/".length);

        if (leadRowCaller(url)) {
          return json({ error: LEAD_OWNED_CALLER_MESSAGE, code: "LEAD_OWNED_CALLER" }, LEAD_ERRORS.LEAD_OWNED_CALLER);
        }
        // Same reason as /commands: the slot alone is a claim any local process can make.
        if (!callerRun(url)) {
          return sessionBusJson(refuse("NOT_MEMBER", "This request did not come from a live session."));
        }
        const leadMade = terminalId !== undefined && ctx.leadOwned?.(terminalId) === true;

        if (req.method === "GET") {
          if (rest === "artifacts") return sessionBusJson(bus.listArtifacts(terminalId));
          if (rest === "sessions") return sessionBusJson(await bus.listSessions(terminalId));
          if (rest === "self") return sessionBusJson(bus.self(terminalId));
          if (rest === "thread") {
            // An absent id is passed through as "" rather than answered here:
            // the api's own thread lookup is what owns "unknown thread", so a
            // caller that names no id gets that same refusal, not a route-level
            // shortcut a client could learn to distinguish from a bad id.
            return sessionBusJson(bus.thread(terminalId, url.searchParams.get("threadId") ?? ""));
          }
          const artifact = rest.match(/^artifacts\/([^/]+)$/);
          if (artifact) {
            return sessionBusJson(bus.getArtifact(
              terminalId,
              decodeURIComponent(artifact[1]),
              intParam(url, "offset", 0),
              intParam(url, "length", ARTIFACT_CHUNK_BYTES),
            ));
          }
          return json({ error: "Not found" }, 404);
        }

        if (req.method !== "POST") return json({ error: "Not found" }, 404);

        // An unreadable body is treated as an absent one rather than answered
        // 400 here: the POST below validates with its own schema, so the refusal
        // is identical.
        let body: unknown;
        try { body = await req.json(); } catch { body = undefined; }

        if (rest === "artifacts") {
          return sessionBusPost(PublishArtifactBodySchema, body, (b) => bus.publishArtifact(terminalId, b));
        }
        if (leadMade && (rest === "notify" || rest === "request")) {
          return sessionBusJson(refuse("SESSION_NOT_BUS_ELIGIBLE", "A session started by the orchestrator sends nothing on the bus."));
        }
        if (rest === "notify") {
          return sessionBusSend(bus, SendBodySchema, body, (b) => bus.notify(terminalId, b));
        }
        if (rest === "request") {
          const parsed = BusRequestBodySchema.safeParse(body);
          if (!parsed.success) return json({ error: "Invalid body" }, 400);
          return sessionBusJson(await bus.request(terminalId, parsed.data));
        }
        return json({ error: "Not found" }, 404);
      }

      return json({ error: "Not found" }, 404);
    },
  });

  const port = server.port!;

  // Best-effort port file for MCP server / hook discovery. This is a single
  // shared path, so with the singleton host running N cores it only ever holds
  // the most-recently-started core's port (last writer wins). The per-core
  // ANTGRID_API_PORT env var stamped into each terminal is the real source of
  // truth; this file is a fallback for processes that lack that env (legacy /
  // single-core). See stop() for why removal is guarded.
  // Resolved per server, never at module load: ANTGRID_DIR is the process-wide
  // override every other reader honours live (`resolveAbDir`, and hook-runner's
  // own fallback), so a path frozen at import time answers for whatever the env
  // held when the first module in the graph loaded. The directory may not exist
  // yet on a first launch, and losing the file costs hook discovery silently.
  const portFile = join(resolveAbDir(), "api.port");
  try {
    mkdirSync(join(portFile, ".."), { recursive: true });
    writeFileSync(portFile, String(port), { mode: 0o600 });
  } catch (err) {
    log.warn("Failed to write API port file: %s", err);
  }

  log.info("API server listening on http://127.0.0.1:%d", port);

  let stopped = false;
  return {
    port,
    stop() {
      if (stopped) return;
      stopped = true;
      server.stop();
      // Only remove the shared port file if it still points at THIS core. Under
      // the singleton host a later core may have overwritten it; an
      // unconditional unlink would delete a sibling core's live pointer.
      try {
        if (readFileSync(portFile, "utf8").trim() === String(port)) unlinkSync(portFile);
      } catch {
        // Port file may not exist or be unreadable — nothing to clean up.
      }
    },
  };
}
