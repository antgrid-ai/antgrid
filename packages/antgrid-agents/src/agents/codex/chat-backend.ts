import { type AbMessage } from "../../protocol";
import {
  mapThreadItem,
  codexCommandScript,
  mapCodexError,
  mapTurnStatusToStopReason,
  mapPlanStepStatus,
  mapTokenBreakdown,
} from "./mapping";
import { codexResumeReplay } from "./resume-replay";
import {
  confirmOptions, confirmReply, planElicitation, VERIFY_OPTIONS, verificationFailureReason,
  verificationRefusal, type ElicitationPlan, type FlatQuestion,
} from "../../structured/mcp-elicitation";
import { agentError } from "../../structured/agent-error";
import { firstLine } from "../../structured/tool-display";
import {
  ChatSession,
  type ChatSessionProfile,
  type PromptGroup,
  type QuestionRequest,
} from "../../structured/chat-session";
import { shellCommandText, codexCommandText, PERMISSION_CWD_MAX } from "../../structured/permission-command";
import { isAbsolute, join, resolve as resolvePath } from "node:path";
import { LEAD_MCP_SERVER, leadViolation } from "../lead-profile";
import { BUS_MCP_SERVER } from "../mcp-commands";

/** Servers a Codex Lead must never run: the session bus, and the ones Codex starts for its own apps
 *  and computer-use features, which the Lead's thread config turns off. */
const LEAD_FORBIDDEN_MCP_SERVERS: ReadonlySet<string> = new Set([BUS_MCP_SERVER, "codex_apps", "cua_repl"]);
/** Thread items that mean the Lead is running a subagent, which its thread config turns off. */
const LEAD_FORBIDDEN_ITEM_TYPES: ReadonlySet<unknown> = new Set(["collabAgentToolCall", "subAgentActivity"]);
import type { WorkerPermissionMode } from "../types";
import { logger } from "../../host";
const log = logger.child({ component: "codex-driver" });

// Newer Codex builds may default to an automatic reviewer. Default-mode workers pin "user" so the
// bridge sees every prompt; the Lead and auto-mode workers ask Codex's own reviewer, and escalations that
// reviewer cannot settle still reach the bridge.
const APPROVALS_REVIEWER = "user" as const;
const AUTO_APPROVALS_REVIEWER = "auto_review" as const;

// Config keys whose warning means the Lead may still hold a browser or desktop-control tool. The shell is on
// by design, so a shell key warning is not one.
const LEAD_FAIL_CLOSED_WARNING = /browser_use|in_app_browser|computer_use/;

// `agents.enabled` arrived in 0.145. Before it no config key takes the subagent tools away from a model
// the catalog marks multi-agent v2, and `[agents]` reads an unknown key as the name of a custom role.
const LEAD_MIN_CODEX = "0.145.0";

/** The app-server's initialize userAgent is `<clientInfo.name>/<codex version> (<os>) ...`. The prerelease
 *  tag is dropped: a semver range would otherwise refuse every alpha, however new. A source build reports
 *  0.0.0, the codex-rs workspace version only release builds overwrite, so it says nothing either. */
function codexVersion(userAgent: unknown): string | undefined {
  const m = typeof userAgent === "string" ? /^[^/\s]+\/(\d+\.\d+\.\d+)/.exec(userAgent) : null;
  return m && m[1] !== "0.0.0" ? m[1] : undefined;
}

class WorkerSandboxMismatch extends Error {
  constructor(detail: string) {
    super(`The worker could not start confined: ${detail}`);
  }
}

// The slice of JsonRpcEndpoint the driver needs (injectable for tests).
export interface CodexEndpoint {
  request(method: string, params?: unknown): Promise<unknown>;
  notify(method: string, params?: unknown): void;
  onNotification(method: string, handler: (params: any) => void): void;
  onRequest(
    method: string,
    handler: (params: any, rpcId: number | string) => Promise<unknown> | unknown,
  ): void;
  // Fires once on an unexpected peer close (codex crashed/exited), not on dispose.
  onClose(handler: () => void): void;
  dispose(): void;
}

export interface CodexDriverOpts {
  onAgentSession?: (id: string) => void;
  onExited?: (exit: { exitCode: number | null }) => void;
  sessionId: string;
  endpoint: CodexEndpoint;
  sendMessage: (msg: AbMessage) => void;
  cwd: string;
  model?: string;
  // Consulted when start() fails: a non-null result replaces the (generic)
  // RPC failure — e.g. "endpoint disposed" after codex died at spawn — with a
  // user-facing explanation from the process's captured stderr. The callback
  // must settle promptly (the caller bounds it; see agent-core's factory).
  diagnoseStartFailure?: () => Promise<string | null>;
  // Memory guidance for this thread, or undefined when Memory is off, paused or
  // unavailable. Lazy because the augmentation that decides it is computed only
  // when the driver starts, after this object is constructed.
  memoryGuidance?: () => Promise<string | undefined>;
  lead?: { instructions: string; onReadOnlyViolation(detail: string): void };
  /** `gitCommonDir` is what the sandbox must never be able to write, hooks and config included. Absent for a worker in the project folder, which is given no extra roots to check. */
  worker?: { writableRoots: readonly string[]; gitCommonDir?: string; mode: WorkerPermissionMode };
  /** Test seam; production reads process.platform. */
  platform?: NodeJS.Platform;
}

// The only trace of the reviewer ending a turn: the turn itself completes as a plain interrupt.
const REVIEW_STOP = /rejected too many approval requests/i;

export class CodexDriver extends ChatSession {
  // codex names its own turns (turn/started) and its mappers build whole items,
  // so neither is the session's to invent. thread/read filters the in-flight
  // turn out by status, so a mid-turn snapshot is safe.
  protected readonly profile: ChatSessionProfile = {
    turnSource: "backend",
    mergeItems: false,
    snapshotDuringTurn: true,
    interruptScope: "turn",
  };

  private readonly ep: CodexEndpoint;
  private readonly cwd: string;

  private skillPaths = new Map<string, string>(); // command id -> skill path (UserInput::Skill needs it)

  private threadId = "";
  private turnOrder: string[] = [];
  // itemId -> changed file paths, cached from the fileChange item/started
  // notification so the approval prompt can name the touched files. codex
  // currently requests approval BEFORE starting the item (approval → run), so
  // this is empty at approval time and the title falls back — kept because the
  // approval params carry no paths and the ordering is codex's to change.
  private fileChangePaths = new Map<string, string[]>();
  // Turns for which the structured turn/plan/updated stream has arrived; once
  // set, the text-blob plan item for that turn is ignored (structured wins).
  private structuredPlanTurns = new Set<string>();
  // String(inbound rpc id) -> the prompt group that request opened. Every
  // pending server->client request registers one so serverRequest/resolved can
  // answer codex locally AND tell the app the prompt is gone. A synthetic key
  // is used when the endpoint supplied no id (tests, defensive).
  private retractors = new Map<string, PromptGroup>();
  private retractorSeq = 0;
  // Per reasoning item, the first channel to stream claims it for the rest of the
  // turn; deltas from the other channel are dropped so the raw-CoT and summary
  // text never interleave (codex normally emits only ONE channel per item, but
  // the order isn't guaranteed either way). The completed-item snapshot
  // reconciles the final text. reasoningSummaryIndex tracks the last summary
  // paragraph forwarded per item so paragraph breaks come from summaryIndex, not
  // from a summaryPartAdded event that codex may not emit.
  private reasoningChannel = new Map<string, "content" | "summary">();
  private reasoningSummaryIndex = new Map<string, number>();
  // itemId -> why Codex's own reviewer refused it. The refused item itself carries no reason.
  private reviewRefusals = new Map<string, string>();
  // Codex's warning that it is ending the turn after repeated refusals.
  private reviewStopWarning: string | undefined;

  // ── Background terminals ──────────────────────────────────────────────────
  // Live commandExecution items by itemId. Entries outlive turn end (codex
  // defers item/completed to real process exit); removed on item/completed.
  private liveExecs = new Map<string, { processId: string; title: string; startedAt: number }>();
  // processIds promoted at a turn boundary while still running — the set
  // advertised as agent:background-tasks. Foreground commands that finish
  // within their turn never enter it, matching claude's semantics.
  private backgroundLive = new Set<string>();
  // itemIds whose process WE terminated. codex reports a process it killed as
  // status "failed" exitCode -1 — identical on the wire to a genuine crash — so
  // without remembering the intent here every user stop renders as a red error.
  // Keyed by itemId, not processId: an OS pid can be reused, a codex itemId can't.
  private stoppedExecs = new Set<string>();

  private readonly diagnoseStartFailure?: () => Promise<string | null>;
  private readonly memoryGuidance?: () => Promise<string | undefined>;
  private readonly lead?: CodexDriverOpts["lead"];
  private readonly worker?: CodexDriverOpts["worker"];
  private workerMode: WorkerPermissionMode = "default";
  private readonly platform: NodeJS.Platform;
  // Set when a config warning names a browser or computer-use key that stayed on,
  // before the thread exists to be torn down.
  private leadIgnoredKey: string | undefined;
  private leadFailed = false;

  constructor(opts: CodexDriverOpts) {
    super({ sessionId: opts.sessionId, sendMessage: opts.sendMessage, onAgentSession: opts.onAgentSession, onExited: opts.onExited });
    this.ep = opts.endpoint;
    this.cwd = opts.cwd;
    this.selModel = opts.model;
    this.diagnoseStartFailure = opts.diagnoseStartFailure;
    this.memoryGuidance = opts.memoryGuidance;
    this.lead = opts.lead;
    this.worker = opts.worker;
    if (opts.worker) this.workerMode = opts.worker.mode;
    this.platform = opts.platform ?? process.platform;
    this.registerHandlers();
  }

  private retractorKey(rpcId: number | string | undefined): string {
    return rpcId === undefined ? `synth-${this.retractorSeq++}` : String(rpcId);
  }

  // Returns true if `channel` may stream for `itemId`: the first channel seen
  // claims the item; the loser is muted until the maps clear at turn end.
  private claimReasoning(itemId: string, channel: "content" | "summary"): boolean {
    const owner = this.reasoningChannel.get(itemId);
    if (owner === undefined) { this.reasoningChannel.set(itemId, channel); return true; }
    return owner === channel;
  }

  protected async startBackend(resumeId?: string): Promise<string> {
    try {
      return await this.startInner(resumeId);
    } catch (err) {
      const diag = await this.diagnoseStartFailure?.().catch(() => null);
      if (diag) throw new Error(diag, { cause: err });
      throw err;
    }
  }

  private async startInner(resumeId?: string): Promise<string> {
    const init = (await this.ep.request("initialize", {
      clientInfo: { name: "antgrid-bridge", version: "0.1.0" },
      capabilities: { experimentalApi: true },
    })) as any;
    if (this.lead) return this.startLead(resumeId, codexVersion(init?.userAgent));
    const guidance = await this.memoryGuidance?.();
    const developerInstructions = guidance ? await this.developerInstructionsWith(guidance) : undefined;
    const instructions = developerInstructions ? { developerInstructions } : {};
    const workerParams = this.worker ? this.workerThreadParams() : {};
    if (resumeId) {
      try {
        // Without excludeTurns codex hydrates the full history into the
        // response, which it deprecates for paginated threads (each such resume
        // draws a deprecationNotice); the history is paged afterwards instead.
        const res = (await this.ep.request("thread/resume", {
          threadId: resumeId, excludeTurns: true, ...instructions, ...workerParams, ...this.reviewerParams(),
        })) as any;
        this.verifyWorkerEcho(res);
        this.threadId = res?.thread?.id ?? resumeId;
        const thread = { ...res?.thread, turns: await this.resumedTurns(res?.thread) };
        this.seedFromThreadResponse({ ...res, thread });
        this.emitTranscriptReplay(codexResumeReplay(this.sessionId, thread, this.cwd));
        if (guidance) await this.injectGuidance(guidance);
        void this.discoverCapabilities();
        return this.threadId;
      } catch (err) {
        if (err instanceof WorkerSandboxMismatch) throw err;
        throw new Error(`Could not resume Codex thread ${resumeId}: ${err instanceof Error ? err.message : String(err)}`, { cause: err });
      }
    }
    const res = (await this.ep.request("thread/start", {
      cwd: this.cwd,
      ...(this.selModel ? { model: this.selModel } : {}),
      ...instructions,
      ...workerParams,
      ...this.reviewerParams(),
    })) as any;
    this.verifyWorkerEcho(res);
    this.threadId = res?.thread?.id ?? "";
    this.seedFromThreadResponse(res);
    void this.discoverCapabilities();
    return this.threadId;
  }

  // A user config layer that outranks the params we sent would leave a worker less
  // confined than the bridge assumes; the echo is the only place that shows it.
  private verifyWorkerEcho(res: any): void {
    if (!this.worker) return;
    const sandbox = res?.sandbox;
    const common = this.worker.gitCommonDir;
    const forbidden = new Set(common === undefined ? [] : [common, join(common, "hooks"), join(common, "config")].map((d) => this.pathKey(d)));
    const roots: unknown[] = Array.isArray(sandbox?.writableRoots) ? sandbox.writableRoots : [];
    const reviewerOk = this.workerMode === "auto"
      // A user echo is the safe direction: an account without the automatic reviewer asks the bridge.
      ? res?.approvalsReviewer === AUTO_APPROVALS_REVIEWER || res?.approvalsReviewer === APPROVALS_REVIEWER
      : res?.approvalsReviewer === APPROVALS_REVIEWER;
    const problem = this.workerMode === "full"
      ? (sandbox?.type !== "dangerFullAccess" ? `sandbox ${JSON.stringify(sandbox?.type ?? null)}`
        : res?.approvalPolicy !== "never" ? `approval policy ${JSON.stringify(res?.approvalPolicy ?? null)}`
        : undefined)
      : (sandbox?.type !== "workspaceWrite" ? `sandbox ${JSON.stringify(sandbox?.type ?? null)}`
        : res?.approvalPolicy !== "on-request" ? `approval policy ${JSON.stringify(res?.approvalPolicy ?? null)}`
        : !reviewerOk ? `approvals reviewer ${JSON.stringify(res?.approvalsReviewer ?? null)}`
        : roots.some((r) => typeof r === "string" && isAbsolute(r) && forbidden.has(this.pathKey(r))) ? "writable roots include the git admin directory"
        : undefined);
    if (!problem) return;
    this.emitError(agentError({
      category: "unknown",
      message: "The worker stopped because Codex did not apply its sandbox settings.",
      retryable: false,
    }));
    throw new WorkerSandboxMismatch(problem);
  }

  private pathKey(path: string): string {
    const abs = resolvePath(path);
    return this.platform === "win32" ? abs.toLowerCase() : abs;
  }

  private workerReviewer() {
    return this.workerMode === "auto" ? AUTO_APPROVALS_REVIEWER : APPROVALS_REVIEWER;
  }

  private reviewerParams() {
    if (this.worker) return { approvalsReviewer: this.workerReviewer() };
    return this.lead ? { approvalsReviewer: AUTO_APPROVALS_REVIEWER } : {};
  }

  /** The Lead changed how freely workers run; takes effect on the next turn/start, which carries the overrides. */
  setWorkerMode(mode: WorkerPermissionMode): void {
    if (this.worker) this.workerMode = mode;
  }

  // Sent on every worker turn rather than only on a change: turn/start overrides apply "for this turn and
  // subsequent turns", are idempotent, and a steering turn/start may ignore them.
  private workerTurnParams() {
    if (!this.worker) return {};
    return {
      approvalPolicy: this.workerMode === "full" ? "never" : "on-request",
      approvalsReviewer: this.workerReviewer(),
      sandboxPolicy: this.workerMode === "full"
        ? { type: "dangerFullAccess" }
        : {
          type: "workspaceWrite",
          writableRoots: [...this.worker.writableRoots],
          networkAccess: false,
          excludeTmpdirEnvVar: false,
          excludeSlashTmp: false,
        },
    };
  }

  private workerThreadParams() {
    // Thread-level config is fixed at thread/start, so a full worker carries it too: a later live
    // switch to default or auto then runs under the same confinement settings as one that started there.
    const config = {
      // A user's `[windows] sandbox="elevated"` hangs every shell command under workspace-write.
      ...(this.platform === "win32" ? { "windows.sandbox": "unelevated" } : {}),
      "sandbox_workspace_write.writable_roots": [...(this.worker?.writableRoots ?? [])],
    };
    if (this.workerMode === "full") {
      return { sandbox: "danger-full-access", approvalPolicy: "never", approvalsReviewer: APPROVALS_REVIEWER, config };
    }
    return { sandbox: "workspace-write", approvalPolicy: "on-request", approvalsReviewer: this.workerReviewer(), config };
  }

  private async startLead(resumeId?: string, version?: string): Promise<string> {
    const lead = this.lead!;
    // Shares failLeadClosed's latch: a watch that fires before thread/start answers disposes
    // the endpoint, and the start it rejects must not report a second, different violation.
    const violate = (kind: Parameters<typeof leadViolation>[0], extra?: string, message = "The orchestrator could not start read-only."): never => {
      if (!this.leadFailed) {
        this.leadFailed = true;
        try { lead.onReadOnlyViolation(leadViolation(kind, extra)); } catch (err) { log.warn({ err }, "lead violation callback threw"); }
      }
      throw new Error(message);
    };

    // An unreadable version is taken as a newer Codex, so a changed userAgent format cannot lock every
    // Lead out; the subagent watch in registerHandlers still stops a Lead that spawns one.
    if (version && !Bun.semver.satisfies(version, `>=${LEAD_MIN_CODEX}`)) {
      return violate("toolsMismatch", `codex ${version} cannot turn subagents off`,
        `The orchestrator needs Codex ${LEAD_MIN_CODEX} or later.`);
    }

    let res: any;
    try {
      res = await this.ep.request("config/read", { cwd: this.cwd, includeLayers: true });
    } catch (err) {
      return violate("configUnreadable", String(err));
    }
    if (!res || typeof res.config !== "object" || !Array.isArray(res.layers)) {
      return violate("configUnreadable", "no config layers");
    }

    // Layers, not the effective config: our own -c argv shows up as the sessionFlags
    // layer, so the effective servers always contain antgrid_lead.
    for (const layer of res.layers) {
      if (layer?.name?.type === "sessionFlags" || layer?.disabledReason != null) continue;
      if (Object.hasOwn(layer?.config?.mcp_servers ?? {}, LEAD_MCP_SERVER)) {
        return violate("configConflict", `mcp_servers.${LEAD_MCP_SERVER} is configured`);
      }
    }

    // Disabling a server that is not configured fails thread/start, so the session bus is switched off only
    // when the user's config has it. Every other server the user configured stays on.
    const disableBus = Object.hasOwn(res.config.mcp_servers ?? {}, BUS_MCP_SERVER);

    const leadParams = {
      sandbox: "read-only",
      approvalPolicy: "on-request",
      approvalsReviewer: AUTO_APPROVALS_REVIEWER,
      developerInstructions: lead.instructions,
      config: {
        ...(this.platform === "win32" ? { "windows.sandbox": "unelevated" } : {}),
        "features.apps": false,
        "features.plugins": false,
        "features.shell_tool": true,
        "features.unified_exec": true,
        // features.multi_agent decides only for models the catalog gives no multi-agent version.
        // A v2 model keeps its subagent tools unless agents are off, and the multi_agent_v2
        // feature turns them back on over that, so it is pinned off against the user's config.
        "features.multi_agent": false,
        "agents.enabled": false,
        "features.multi_agent_v2": false,
        "features.browser_use": false,
        "features.in_app_browser": false,
        "features.computer_use": false,
        "features.image_generation": false,
        // Leaves out the repository's AGENTS.md. Codex has no off switch for ~/.codex/AGENTS.md.
        "project_doc_max_bytes": 0,
        ...(disableBus ? { [`mcp_servers.${BUS_MCP_SERVER}.enabled`]: false } : {}),
      },
    };

    let started: any;
    try {
      started = resumeId
        ? await this.ep.request("thread/resume", { threadId: resumeId, ...leadParams })
        : await this.ep.request("thread/start", {
            cwd: this.cwd,
            ...(this.selModel ? { model: this.selModel } : {}),
            ...leadParams,
          });
    } catch (err) {
      return violate("sandboxNotReadOnly", String(err));
    }
    if (started?.sandbox?.type !== "readOnly") {
      return violate("sandboxNotReadOnly", JSON.stringify(started?.sandbox ?? null));
    }
    // The legacy `sandbox` echo alone does not show network access, the approval policy or a permission profile.
    if (started.sandbox.networkAccess === true) return violate("sandboxNotReadOnly", "network access is on");
    if (started.approvalPolicy !== "on-request") return violate("sandboxNotReadOnly", `approval policy ${JSON.stringify(started.approvalPolicy ?? null)}`);
    // A user echo is the safe direction: an account without the automatic reviewer asks the bridge.
    if (started.approvalsReviewer !== AUTO_APPROVALS_REVIEWER && started.approvalsReviewer !== APPROVALS_REVIEWER) {
      return violate("sandboxNotReadOnly", `approvals reviewer ${JSON.stringify(started.approvalsReviewer ?? null)}`);
    }
    const profileId = started.activePermissionProfile?.id;
    if (started.activePermissionProfile != null && !(typeof profileId === "string" && /read-?only/i.test(profileId))) {
      return violate("sandboxNotReadOnly", `permission profile ${JSON.stringify(profileId ?? null)}`);
    }
    if (this.leadIgnoredKey) return violate("sandboxNotReadOnly", this.leadIgnoredKey);

    this.threadId = started?.thread?.id ?? resumeId ?? "";
    this.seedFromThreadResponse(started);
    if (resumeId) this.emitTranscriptReplay(codexResumeReplay(this.sessionId, started?.thread));
    void this.discoverCapabilities();
    return this.threadId;
  }

  // Idempotent: a Lead that cannot prove it is read-only is torn down, not left running.
  private failLeadClosed(detail: string): void {
    if (this.leadFailed) return;
    this.leadFailed = true;
    try { this.lead?.onReadOnlyViolation(detail); } catch (err) { log.warn({ err }, "lead violation callback threw"); }
    const error = agentError({
      category: "unknown",
      message: "The orchestrator stopped because its read-only setup could not be confirmed.",
      retryable: false,
    });
    this.emitError(error);
    if (this.activeTurnId) this.closeTurn({ stopReason: "error", error });
    this.ep.dispose();
  }

  // developerInstructions REPLACES the configured value, so the user's own are
  // read back and kept. When they cannot be read, sending nothing is safer than
  // silently overwriting them.
  private async developerInstructionsWith(guidance: string): Promise<string | undefined> {
    try {
      const res = (await this.ep.request("config/read", { cwd: this.cwd })) as any;
      const user = res?.config?.developer_instructions;
      return typeof user === "string" && user.trim() ? `${user}\n\n${guidance}` : guidance;
    } catch (err) {
      log.warn({ err }, "codex config/read failed; starting without memory guidance");
      return undefined;
    }
  }

  // A resumed thread restores its reference context, so the override above
  // reaches the model only after the next compaction. One developer item makes
  // the guidance visible to the first resumed turn.
  private async injectGuidance(guidance: string): Promise<void> {
    try {
      await this.ep.request("thread/inject_items", {
        threadId: this.threadId,
        items: [{ type: "message", role: "developer", content: [{ type: "input_text", text: guidance }] }],
      });
    } catch (err) {
      log.warn({ err }, "codex thread/inject_items failed; resumed thread keeps config guidance only");
    }
  }

  // On-demand re-derivation of this thread's completed-turn transcript, for a
  // client attaching to an already-running session (see session.transcriptSnapshot
  // in agent-core.ts). Listing turns only reads history, so it is safe against
  // a live thread. The in-progress turn (if any) is excluded by status, not by
  // comparing to activeTurnId, so it stays correct even if the turn completes
  // in the gap between the request and the response.
  protected async transcriptSnapshot(): Promise<AbMessage[]> {
    if (!this.threadId) return [];
    const turns = await this.hydratedTurns();
    const completed = turns.filter((t) => t?.status === "completed");
    return codexResumeReplay(this.sessionId, { turns: completed }, this.cwd);
  }

  // A codex build that predates excludeTurns ignores it and still returns the
  // history inline.
  private async resumedTurns(thread: any): Promise<any[]> {
    if (Array.isArray(thread?.turns) && thread.turns.length > 0) return thread.turns;
    return this.hydratedTurns();
  }

  // thread/read with includeTurns is deprecated for paginated threads, so it
  // serves only a codex build that lacks thread/turns/list.
  private async hydratedTurns(): Promise<any[]> {
    try {
      return await this.listTurns();
    } catch (err) {
      if (!isUnknownMethod(err, "thread/turns/list")) throw err;
    }
    const res = (await this.ep.request("thread/read", { threadId: this.threadId, includeTurns: true })) as any;
    return Array.isArray(res?.thread?.turns) ? res.thread.turns : [];
  }

  protected async sendPrompt(text: string, commandId?: string): Promise<void> {
    if (!this.lead && commandId === "builtin:review") {
      const instructions = text.trim();
      await this.ep.request("review/start", {
        threadId: this.threadId,
        target: instructions ? { type: "custom", instructions } : { type: "uncommittedChanges" },
        delivery: "inline",
      });
      return;
    }
    const input: unknown[] = [];
    if (!this.lead && commandId?.startsWith("skill:")) {
      const name = commandId.slice("skill:".length);
      const path = this.skillPaths.get(commandId);
      if (path) {
        input.push({ type: "skill", name, path });
        if (text.trim()) input.push({ type: "text", text });
      } else {
        // Path unknown (discovery raced/failed): degrade to the literal slash
        // form rather than dropping the invocation.
        input.push({ type: "text", text: text.trim() ? `/${name} ${text}` : `/${name}` });
      }
    } else {
      // Reachable when the app holds capabilities from another driver/session
      // (stale replay); the prompt still goes out, just without command routing.
      if (commandId && !this.lead) log.warn("codex: unrecognized commandId %s; sending as plain prompt", commandId);
      input.push({ type: "text", text });
    }
    await this.ep.request("turn/start", {
      threadId: this.threadId,
      input,
      ...(this.selModel ? { model: this.selModel } : {}),
      ...(this.selEffort ? { effort: this.selEffort } : {}),
      ...(this.selMode && !this.lead && !this.worker ? { permissions: this.selMode } : {}),
      ...(this.worker ? this.workerTurnParams() : this.reviewerParams()),
    });
  }

  private seedFromThreadResponse(res: any): void {
    if (!this.selModel && typeof res?.model === "string") this.selModel = res.model;
    if (!this.selEffort && typeof res?.reasoningEffort === "string") this.selEffort = res.reasoningEffort;
    const profile = res?.activePermissionProfile?.id;
    if (!this.lead && !this.worker && !this.selMode && typeof profile === "string") this.selMode = profile;
    this.seedTurnsFromThread(res?.thread);
  }

  private seedTurnsFromThread(thread: any): void {
    const turns: any[] = Array.isArray(thread?.turns) ? thread.turns : [];
    this.turnOrder = turns.map((t) => String(t?.id ?? "")).filter(Boolean);
  }

  // Every caller fire-and-forgets this, so a rejection would escape into the void
  // and reach the host's process-level unhandledRejection hook, which tears down
  // every project on the machine (see index.ts) — not just this session. The
  // inner allSettled covers the RPCs; this covers the post-processing, and keeps
  // each call site safe by construction.
  private async discoverCapabilities(): Promise<void> {
    try {
      await this.discoverCapabilitiesInner();
    } catch (err) {
      log.warn("codex capability discovery failed for session %s: %s", this.sessionId, err);
    }
  }

  // Fail-soft: each query settles independently, so a codex build lacking one
  // RPC omits that section instead of suppressing the whole advertisement.
  private async discoverCapabilitiesInner(): Promise<void> {
    const [models, profiles, skills] = await Promise.allSettled([
      this.ep.request("model/list", {}),
      this.lead || this.worker ? Promise.resolve({ data: [] }) : this.ep.request("permissionProfile/list", {}),
      this.lead ? Promise.resolve({ data: [] }) : this.ep.request("skills/list", { cwds: [this.cwd] }),
    ]);
    if (models.status === "fulfilled") {
      const data: any[] = Array.isArray((models.value as any)?.data) ? (models.value as any).data : [];
      this.capModels = data
        .filter((m) => !m?.hidden && m?.id)
        .map((m) => {
          const efforts = Array.isArray(m?.supportedReasoningEfforts)
            ? m.supportedReasoningEfforts.map((e: any) => String(e?.reasoningEffort ?? "")).filter(Boolean)
            : [];
          return {
            id: String(m.id),
            name: String(m?.displayName ?? m?.model ?? m.id),
            ...(efforts.length ? { efforts } : {}),
            ...(typeof m?.defaultReasoningEffort === "string" ? { defaultEffort: m.defaultReasoningEffort } : {}),
          };
        });
      if (!this.selModel) {
        const def = data.find((m) => m?.isDefault && m?.id);
        if (def) this.selModel = String(def.id);
      }
    }
    if (profiles.status === "fulfilled") {
      const data: any[] = Array.isArray((profiles.value as any)?.data) ? (profiles.value as any).data : [];
      this.capModes = data
        .filter((p) => p?.allowed !== false && p?.id)
        .map((p) => ({
          id: String(p.id),
          name: PROFILE_NAMES[String(p.id)] ?? String(p.id),
          ...(p?.description ? { description: String(p.description) } : {}),
        }));
    }
    const commands: typeof this.capCommands = [];
    if (skills.status === "fulfilled") {
      const entries: any[] = Array.isArray((skills.value as any)?.data) ? (skills.value as any).data : [];
      for (const entry of entries) {
        for (const s of Array.isArray(entry?.skills) ? entry.skills : []) {
          if (s?.enabled === false || !s?.name) continue;
          const id = `skill:${s.name}`;
          commands.push({ id, name: String(s.name), ...(s?.description ? { description: String(s.description) } : {}) });
          if (typeof s?.path === "string") this.skillPaths.set(id, s.path);
        }
      }
    }
    commands.push(
      { id: "builtin:compact", name: "compact", description: "Summarize the conversation to free context" },
      { id: "builtin:review", name: "review", description: "Review changes", argHint: "[instructions]" },
    );
    this.capCommands = commands;
    this.capabilitiesReady();
  }

  protected async interrupt(turnId: string): Promise<void> {
    await this.ep.request("turn/interrupt", { threadId: this.threadId, turnId });
  }

  private publishBackgroundTasks(): void {
    this.emitBackgroundTasks(
      [...this.liveExecs.entries()]
        .filter(([, e]) => this.backgroundLive.has(e.processId))
        .map(([itemId, e]) => ({
          taskId: e.processId, kind: "shell", title: e.title, status: "running",
          itemId, startedAt: e.startedAt,
        })),
    );
  }

  async stopTask(taskId: string): Promise<void> {
    // codex emits the deferred ExecCommandEnd (→ item/completed) once the
    // process actually dies; that path removes the entry and re-emits the list.
    const itemId = [...this.liveExecs].find(([, e]) => e.processId === taskId)?.[0];
    if (itemId) this.stoppedExecs.add(itemId);
    try {
      await this.ep.request("thread/backgroundTerminals/terminate", {
        threadId: this.threadId,
        processId: taskId,
      });
    } catch (e) {
      if (itemId) this.stoppedExecs.delete(itemId); // nothing was killed; a later failure is genuine
      throw e;
    }
  }

  // codex is gone — advertised terminals with it. Clears without emitting when
  // nothing was advertised (a dispose of an idle session stays frame-silent).
  private clearBackgroundTasks(): void {
    const hadAdvertised = this.backgroundLive.size > 0;
    this.backgroundLive.clear();
    this.liveExecs.clear();
    this.stoppedExecs.clear();
    if (hadAdvertised) this.publishBackgroundTasks();
  }

  async compact(): Promise<void> {
    await this.ep.request("thread/compact/start", { threadId: this.threadId });
  }

  protected get canRevert() { return true; }

  // Drops the target turn and every later one from codex's stored history;
  // files the agent changed stay as they are.
  async revert(target: { turnId?: string }): Promise<void> {
    if (!target.turnId) throw new Error("revert requires a turn id");
    const turns = await this.revertedTurns(target.turnId);
    this.seedTurnsFromThread({ turns });
    this.emitSessionReset();
    this.emitTranscriptReplay(codexResumeReplay(this.sessionId, { turns }, this.cwd));
  }

  private async revertedTurns(turnId: string): Promise<any[]> {
    try {
      await this.ep.request("thread/revert", { threadId: this.threadId, beforeTurnId: turnId });
    } catch (err) {
      if (!rollbackMayServe(err)) throw err;
      return this.rolledBackTurns(turnId, err);
    }
    // thread/revert's response carries no turns (thread.turns is always empty).
    return this.listTurns();
  }

  // codex's supported way to hydrate history: thread/read or thread/resume
  // would return the same turns, but both are deprecated for paginated threads
  // and answer every such call with a deprecationNotice. Legacy threads list
  // too. itemsView defaults to "summary", which keeps only the user and final
  // agent messages of each turn.
  private async listTurns(): Promise<any[]> {
    const turns: any[] = [];
    let cursor: string | null = null;
    for (;;) {
      const page = (await this.ep.request("thread/turns/list", {
        threadId: this.threadId,
        sortDirection: "asc",
        itemsView: "full",
        limit: CODEX_TURNS_PAGE_MAX,
        ...(cursor ? { cursor } : {}),
      })) as any;
      if (Array.isArray(page?.data)) turns.push(...page.data);
      const next = typeof page?.nextCursor === "string" ? page.nextCursor : null;
      if (!next) return turns;
      if (next === cursor) throw new Error("codex thread/turns/list repeated a cursor");
      cursor = next;
    }
  }

  // thread/rollback is the only revert codex offers before 0.148 (no
  // thread/revert) and, through 0.154, for non-paginated threads; 0.155 removed
  // it. If this build lacks it too, the thread/revert refusal is the
  // explanation worth surfacing.
  private async rolledBackTurns(turnId: string, revertErr: unknown): Promise<any[]> {
    const idx = this.turnOrder.indexOf(turnId);
    if (idx < 0) throw new Error("revert target turn not found");
    let res: any;
    try {
      res = await this.ep.request("thread/rollback", {
        threadId: this.threadId,
        numTurns: this.turnOrder.length - idx,
      });
    } catch (err) {
      throw isUnknownMethod(err, "thread/rollback") ? revertErr : err;
    }
    return Array.isArray(res?.thread?.turns) ? res.thread.turns : [];
  }

  // Widened to `void | Promise<void>` because agent-core wraps dispose() to also
  // await the codex process's exit (see the factory in agent-core.ts).
  protected disposeBackend(): void | Promise<void> {
    this.clearBackgroundTasks();
    this.ep.dispose();
  }

  protected clearTurnState(): void {
    this.fileChangePaths.clear();
    this.reasoningChannel.clear();
    this.reasoningSummaryIndex.clear();
    this.structuredPlanTurns.clear();
    this.reviewRefusals.clear();
    this.reviewStopWarning = undefined;
    // The prompts these groups covered are withdrawn by the session's own
    // retraction pass; only the rpcId index is ours to drop.
    this.retractors.clear();
  }

  /** The codex process ended. Intentional teardown is silent because dispose()
   *  raises the disposed flag before the process is killed. */
  processExited(code: number | null): void {
    if (this.leadFailed) return;
    this.clearBackgroundTasks();
    this.endSession({
      exitCode: code,
      error: agentError({ category: "unknown", message: this.exitMessage("codex", code), retryable: false }),
    });
  }

  private registerHandlers(): void {
    if (this.lead) this.registerLeadWatches();
    // codex died mid-turn (stdout closed before turn/completed): emit a terminal
    // turn-end so the app's active turn resolves instead of spinning. No-op when
    // idle. Runs only on an UNEXPECTED close — dispose() suppresses the
    // endpoint's onClose (see jsonrpc-stdio.ts).
    this.ep.onClose(() => {
      // Unconditional, ahead of the idle bail: codex dying takes its background
      // terminals with it whether or not a turn was open to end.
      this.clearBackgroundTasks();
      if (!this.activeTurnId) return;
      this.closeTurn({
        stopReason: "error",
        error: agentError({ category: "unknown", message: "codex session ended unexpectedly", retryable: false }),
      });
    });

    this.ep.onNotification("turn/started", (p) => {
      this.openTurn(p?.turn?.id ?? null);
      if (this.activeTurnId && !this.turnOrder.includes(this.activeTurnId)) {
        this.turnOrder.push(this.activeTurnId);
      }
    });

    this.ep.onNotification("turn/completed", (p) => {
      const turn = p?.turn ?? {};
      const turnId: string = turn.id ?? this.activeTurnId ?? "";
      if (turnId && !this.turnOrder.includes(turnId)) this.turnOrder.push(turnId);
      // Codex reports its reviewer ending a turn as a plain interrupt, which reads as the user's own stop.
      const reviewStop = turn.status === "interrupted" && !this.cancelRequested ? this.reviewStopWarning : undefined;
      const stopReason = reviewStop ? "error" : mapTurnStatusToStopReason(turn.status ?? "completed");
      const error = reviewStop
        ? agentError({ category: "unknown", message: reviewStop, retryable: false, provider: "codex" })
        : turn.error
          ? mapCodexError(turn.error.codexErrorInfo ?? turn.error, turn.error.message ?? "turn failed")
          : undefined;
      this.closeTurn({ stopReason, turnId, ...(error ? { error } : {}) });
      // codex defers a commandExecution's item/completed to REAL process exit,
      // so anything still open at turn close is by definition running in the
      // background. Promote it into the advertised list.
      let promoted = false;
      for (const e of this.liveExecs.values()) {
        if (!this.backgroundLive.has(e.processId)) {
          this.backgroundLive.add(e.processId);
          promoted = true;
        }
      }
      if (promoted) this.publishBackgroundTasks();
    });

    this.ep.onNotification("item/started", (p) => {
      // Registered here, not in registerLeadWatches: the endpoint keeps one handler per method.
      if (this.lead && LEAD_FORBIDDEN_ITEM_TYPES.has(p?.item?.type)) {
        return this.failLeadClosed(leadViolation("toolsMismatch", `subagent ${String(p.item.tool ?? p.item.kind ?? p.item.type)}`));
      }
      if (p?.item?.type === "fileChange") {
        const changes: any[] = Array.isArray(p.item.changes) ? p.item.changes : [];
        this.fileChangePaths.set(String(p.item.id ?? ""), changes.map((c) => String(c?.path ?? "")));
      }
      if (p?.item?.type === "commandExecution"
        && typeof p.item.processId === "string" && p.item.processId.length > 0) {
        this.liveExecs.set(String(p.item.id ?? ""), {
          processId: p.item.processId,
          title: firstLine(codexCommandScript(p.item)) || "shell",
          startedAt: Date.now(),
        });
      }
      if (p?.item?.type === "plan") return this.handleTextPlan(p);
      const item = mapThreadItem(p?.item, { cwd: this.cwd });
      if (!item) return;
      this.emitItem(item.itemId, item as unknown as Record<string, unknown>, {
        turnId: p?.turnId ?? this.activeTurnId ?? "",
        added: true,
        ...(item.parentItemId ? { parentItemId: item.parentItemId } : {}),
      });
    });

    this.ep.onNotification("item/completed", (p) => {
      if (p?.item?.type === "fileChange") this.fileChangePaths.delete(String(p.item.id ?? ""));
      let stopped = false;
      if (p?.item?.type === "commandExecution") {
        const key = String(p.item.id ?? "");
        const entry = this.liveExecs.get(key);
        this.liveExecs.delete(key);
        if (entry && this.backgroundLive.delete(entry.processId)) this.publishBackgroundTasks();
        stopped = this.stoppedExecs.delete(key);
      }
      if (p?.item?.type === "plan") return this.handleTextPlan(p);
      const item = mapThreadItem(p?.item, { cwd: this.cwd });
      if (!item) return;
      if (stopped) item.status = "cancelled"; // we killed it — codex's "failed" is our stop
      const refusal = this.reviewRefusals.get(item.itemId);
      // A review that timed out, or refused an MCP call, leaves the item "failed" rather than "declined".
      // An exit code means the command ran and only later input to it was refused.
      const refused = p?.item?.status === "declined" || (p?.item?.status === "failed" && p.item.exitCode == null);
      if (refusal !== undefined && refused && !stopped) {
        item.error = agentError({ category: "unknown", message: refusal, retryable: false, provider: "codex" });
      }
      this.emitItem(item.itemId, item as unknown as Record<string, unknown>, {
        turnId: p?.turnId ?? this.activeTurnId ?? "",
        added: false,
      });
    });

    this.ep.onNotification("item/autoApprovalReview/completed", (p) => {
      const status = p?.review?.status;
      if (typeof p?.targetItemId !== "string") return;
      if (status === "timedOut") {
        this.reviewRefusals.set(p.targetItemId, "Codex's automatic review timed out.");
      } else if (status === "denied") {
        const rationale = typeof p.review.rationale === "string" ? p.review.rationale.trim() : "";
        const outcome = "Codex's automatic review rejected this";
        this.reviewRefusals.set(p.targetItemId, rationale ? `${outcome}: ${rationale}` : `${outcome}.`);
      }
    });
    this.ep.onNotification("guardianWarning", (p) => {
      // Every review warns, approvals included, and subagent threads share this connection.
      if (p?.threadId !== undefined && p.threadId !== this.threadId) return;
      if (typeof p?.message === "string" && REVIEW_STOP.test(p.message)) this.reviewStopWarning = p.message;
    });

    // Structured plan: replaces any text-blob plan for the turn (codex's own
    // doc favors the step list). Both feed one synthetic plan:<turnId> item.
    this.ep.onNotification("turn/plan/updated", (p) => {
      const turnId: string = p?.turnId ?? this.activeTurnId ?? "";
      this.structuredPlanTurns.add(turnId);
      const steps: any[] = Array.isArray(p?.plan) ? p.plan : [];
      this.emitPlan(turnId, steps.map((s) => ({
        text: String(s?.step ?? ""),
        status: mapPlanStepStatus(s?.status),
      })));
    });

    this.ep.onNotification("thread/tokenUsage/updated", (p) => {
      const u = p?.tokenUsage ?? {};
      this.emitUsage({
        turnId: p?.turnId ?? this.activeTurnId ?? undefined,
        total: mapTokenBreakdown(u.total),
        last: mapTokenBreakdown(u.last),
        contextWindow: typeof u.modelContextWindow === "number" ? u.modelContextWindow : null,
      });
    });

    // One wire frame (agent:item-delta) for every streamable chunk; the app
    // routes each by the target item's kind (message/reasoning → text,
    // tool_call → terminal output). agentMessage + commandExecution output are
    // both plain text on the codex side (the base64 command/exec/outputDelta is
    // a different, unused connection-scoped API).
    const onTextDelta = (p: any): void => {
      this.emitDelta(
        String(p?.itemId ?? ""),
        String(p?.delta ?? ""),
        p?.turnId ?? this.activeTurnId ?? "",
      );
    };
    this.ep.onNotification("item/agentMessage/delta", onTextDelta);
    this.ep.onNotification("item/commandExecution/outputDelta", onTextDelta);
    this.ep.onNotification("item/reasoning/textDelta", (p) => {
      if (!this.claimReasoning(String(p?.itemId ?? ""), "content")) return;
      onTextDelta(p);
    });
    // codex commonly emits ONLY the summary channel; forwarding it is what makes
    // thinking stream at all for most turns. mapThreadItem's snapshot joins
    // summary parts with "\n\n"; inject that break when summaryIndex advances so
    // the streamed text matches the snapshot even if summaryPartAdded is skipped.
    this.ep.onNotification("item/reasoning/summaryTextDelta", (p) => {
      const itemId = String(p?.itemId ?? "");
      if (!this.claimReasoning(itemId, "summary")) return;
      const idx = Number(p?.summaryIndex ?? 0);
      const prev = this.reasoningSummaryIndex.get(itemId);
      if (prev !== undefined && idx > prev) {
        this.emitDelta(itemId, "\n\n", p?.turnId ?? this.activeTurnId ?? "");
      }
      this.reasoningSummaryIndex.set(itemId, idx);
      onTextDelta(p);
    });
    // item/plan/delta is intentionally NOT forwarded: codex marks it EXPERIMENTAL
    // and warns concatenated deltas need not match the completed plan. The
    // structured turn/plan/updated stream is the authoritative plan source.

    // codex withdrew a pending server->client request (e.g. turn aborted). The
    // requestId matches the original request's inbound rpc id; fire its group to
    // answer codex locally and drop the app-side prompt.
    this.ep.onNotification("serverRequest/resolved", (p) => {
      // No id means nothing to correlate; bail rather than let a missing id
      // collapse to the "" key and fire an unrelated retractor.
      if (p?.requestId == null) return;
      const key = String(p.requestId);
      const group = this.retractors.get(key);
      if (!group) return;
      this.retractors.delete(key);
      group.retract();
    });

    this.ep.onRequest("item/commandExecution/requestApproval", (p, rpcId) => {
      // A stdin write or human command is not a command line, and an unusable cwd would
      // make the bridge assume the session's own copy; both fail toward asking.
      const isCommand = p?.kind === undefined || p?.kind === null || p?.kind === "command";
      const cwdOk = p?.cwd === undefined || p?.cwd === null
        || (typeof p.cwd === "string" && p.cwd.length <= PERMISSION_CWD_MAX);
      // Network, extra-permission and non-local-environment requests ask for more than running the
      // command in the sandbox, so matching the command text would grant that too. Codex tags every
      // ordinary request with environmentId "local", so only another environment counts.
      const escalated = p?.networkApprovalContext != null || p?.additionalPermissions != null
        || p?.proposedNetworkPolicyAmendments != null
        || (p?.environmentId != null && p.environmentId !== "local");
      const cmd = isCommand && cwdOk && !escalated
        ? (typeof p?.command === "string" ? shellCommandText(p.command) : codexCommandText(p?.command))
        : undefined;
      const cwd = cmd && typeof p?.cwd === "string" ? p.cwd : undefined;
      return this.handleApproval(p, rpcId, {
        // `command` is the whole `/bin/zsh -lc "…"` string, file bodies and
        // all when codex writes a file through a heredoc, so it travels as
        // the detail rather than as a title that has to fit on one line.
        title: "Run command?",
        ...(typeof p?.command === "string" && p.command.length > 0
          ? { detail: p.command }
          : cmd ? { detail: cmd.command } : {}),
        ...(cmd ?? {}),
        ...(cwd ? { cwd } : {}),
        options: [
          { optionId: "ok", label: "Allow", kind: "allow_once" },
          { optionId: "always", label: "Allow for session", kind: "allow_always" },
          { optionId: "no", label: "Deny", kind: "reject" },
        ],
        // codex CommandExecutionApprovalDecision; null = retracted -> cancel.
        reply: (o) => ({
          decision: o === "ok" ? "accept" : o === "always" ? "acceptForSession" : o === null ? "cancel" : "decline",
        }),
      });
    });
    this.ep.onRequest("item/fileChange/requestApproval", (p, rpcId) =>
      this.handleApproval(p, rpcId, {
        title: this.fileChangeTitle(p?.itemId),
        options: [
          { optionId: "ok", label: "Allow", kind: "allow_once" },
          { optionId: "no", label: "Deny", kind: "reject" },
        ],
        // codex FileChangeApprovalDecision: accept|acceptForSession|decline|cancel
        // (v2/item.rs). null = retracted -> cancel (interrupts the turn).
        reply: (o) => ({ decision: o === "ok" ? "accept" : o === null ? "cancel" : "decline" }),
      }));
    // Reply shape verified against codex-rs/app-server-protocol/src/protocol/v2/permissions.rs:
    // GrantedPermissionProfile {network?, fileSystem?} + scope "turn"|"session".
    // There is no deny sentinel — deny = empty grant with turn scope; the granted
    // profile echoes the request (same field shapes on both sides).
    this.ep.onRequest("item/permissions/requestApproval", (p, rpcId) =>
      this.handleApproval(p, rpcId, {
        title: permissionsTitle(p?.permissions),
        options: [
          { optionId: "ok", label: "Allow", kind: "allow_once" },
          { optionId: "always", label: "Allow for session", kind: "allow_always" },
          { optionId: "no", label: "Deny", kind: "reject" },
        ],
        reply: (o) => ({
          permissions: o === "ok" || o === "always" ? (p?.permissions ?? {}) : {},
          scope: o === "always" ? "session" : "turn",
        }),
      }));

    this.ep.onRequest("item/tool/requestUserInput", (p, rpcId) => this.handleUserInput(p, rpcId));

    this.ep.onRequest("mcpServer/elicitation/request", (p, rpcId) => this.handleElicitation(p, rpcId));
  }

  // Fan a set of prompts out as agent:question, collect one answer each, and
  // reply to codex exactly once — when every prompt is answered (finishComplete)
  // or when the turn dies and the still-pending prompts are retracted
  // (finishRetracted). Shared by requestUserInput and the elicitation form path,
  // which differ only in how they build each prompt and assemble their reply. A
  // single prompt group is keyed by the inbound rpc id; the session guarantees
  // each prompt is answered at most once. Callers guarantee items >= 1.
  private collectAnswers<T>(
    rpcId: number | string | undefined,
    items: T[],
    spec: {
      question: (item: T) => { req: QuestionRequest; labels?: readonly string[] };
      onAnswer: (item: T, value: string) => void;
      finishComplete: () => void;
      finishRetracted: (retracted: T[]) => void;
    },
  ): void {
    const key = this.retractorKey(rpcId);
    const group = this.promptGroup();
    this.retractors.set(key, group);
    const retracted: T[] = [];
    let remaining = items.length;
    for (const item of items) {
      const { req, labels } = spec.question(item);
      this.askQuestion(req, (value) => {
        if (value === null) retracted.push(item);
        else spec.onAnswer(item, Array.isArray(value) ? (value[0] ?? "") : value);
        if (--remaining > 0) return;
        this.retractors.delete(key);
        // Partial sets still reply — collected answers stand, retracted entries
        // fill an empty array — then the app-side prompts are withdrawn.
        if (retracted.length > 0) spec.finishRetracted(retracted);
        else spec.finishComplete();
      }, { group, single: true, ...(labels ? { labels } : {}) });
    }
  }

  // One agent:question per codex questions[] entry; the RPC reply is sent once,
  // after ALL entries are answered: {answers: {<codexId>: {answers: [text]}}}.
  // codex options carry only label+description (no id) — the session synthesizes
  // index ids for the app and translates the echoed index back to the label.
  private handleUserInput(p: any, rpcId?: number | string): Promise<unknown> {
    const rawQuestions: any[] = Array.isArray(p?.questions) ? p.questions : [];
    const prepared = rawQuestions.map((q) => {
      const opts: any[] = Array.isArray(q?.options) ? q.options : [];
      return {
        codexId: String(q?.id ?? ""),
        prompt: String(q?.question ?? q?.header ?? "?"),
        isSecret: !!q?.isSecret,
        hasOptions: opts.length > 0 && !q?.isOther,
        labels: opts.map((o) => String(o?.label ?? "")),
        options: opts.map((o, i) => ({
          id: String(i),
          label: String(o?.label ?? ""),
          ...(o?.description ? { description: String(o.description) } : {}),
        })),
      };
    });
    return new Promise((resolve) => {
      const answers: Record<string, { answers: string[] }> = {};
      if (prepared.length === 0) return resolve({ answers });
      this.collectAnswers(rpcId, prepared, {
        question: (q) => ({
          req: {
            itemId: p?.itemId,
            kind: q.hasOptions ? "single_select" : "text",
            prompt: q.prompt,
            ...(q.isSecret ? { isSecret: true } : {}),
            ...(q.hasOptions ? { options: q.options } : {}),
          },
          ...(q.hasOptions ? { labels: q.labels } : {}),
        }),
        onAnswer: (q, text) => { answers[q.codexId] = { answers: [text] }; },
        finishComplete: () => resolve({ answers }),
        finishRetracted: (retracted) => {
          for (const q of retracted) answers[q.codexId] ??= { answers: [] };
          resolve({ answers });
        },
      });
    });
  }

  // An MCP server behind codex asks the user for structured input. Flatten it
  // (structured/mcp-elicitation) onto question or permission prompts and
  // reassemble the reply.
  private handleElicitation(p: any, rpcId?: number | string): Promise<unknown> {
    const plan = planElicitation(p);
    // A form or link is for the user to fill in; the Lead only gets confirmations.
    if (this.lead && plan.mode !== "confirm") return Promise.resolve({ action: "decline" });
    if (plan.mode === "confirm") {
      return this.handleApproval(p, rpcId, {
        title: plan.message || `Allow the ${String(p?.serverName ?? "MCP")} server to continue?`,
        options: confirmOptions(plan.persist),
        reply: confirmReply,
      });
    }
    if (plan.mode === "verify") {
      return this.handleApproval(p, rpcId, {
        title: plan.title,
        reason: plan.description || undefined,
        detail: plan.challenge,
        options: VERIFY_OPTIONS,
        reply: (o) => o === "verify"
          ? this.verifyUser(plan)
          : verificationRefusal(o === null ? "cancel" : "decline", o === null ? "interrupted" : "userDeclined"),
      });
    }
    return new Promise((resolve) => {
      // Single-prompt paths (url / json-fallback) manage their own group because
      // the answer value itself decides accept vs decline; the multi-field form
      // path below uses the shared collectAnswers helper instead.
      if (plan.mode === "url" || plan.mode === "json-fallback") {
        const key = this.retractorKey(rpcId);
        const group = this.promptGroup();
        this.retractors.set(key, group);
        this.askQuestion(questionRequest(plan.question), (raw) => {
          this.retractors.delete(key);
          if (raw === null) { resolve({ action: "cancel" }); return; }
          const v = Array.isArray(raw) ? (raw[0] ?? "") : raw;
          if (plan.mode === "url") {
            resolve(v === "done" ? { action: "accept" } : { action: "decline" });
            return;
          }
          try {
            resolve({ action: "accept", content: JSON.parse(v) });
          } catch {
            // Never leave the server request hanging on a bad answer; decline
            // and tell the user why the prompt vanished.
            resolve({ action: "decline" });
            this.emitError(agentError({
              category: "unknown",
              message: "elicitation answer was not valid JSON; request declined",
              retryable: false,
            }));
          }
        }, { group, single: true });
        return;
      }
      const content: Record<string, unknown> = {};
      this.collectAnswers(rpcId, plan.questions, {
        question: (fq) => ({ req: questionRequest(fq) }),
        onAnswer: (fq, v) => { content[fq.name] = fq.coerce(v); },
        finishComplete: () => resolve({ action: "accept", content }),
        finishRetracted: () => resolve({ action: "cancel" }),
      });
    });
  }

  // The user approved the card; codex signs the challenge with this computer's
  // device key (an OS biometric prompt) and the proof is the accepted content.
  private async verifyUser(plan: Extract<ElicitationPlan, { mode: "verify" }>): Promise<unknown> {
    try {
      const res = await this.ep.request("userVerification/verify", {
        challenge: plan.challenge, title: plan.title, description: plan.description,
      }) as { proof?: unknown } | null;
      return res?.proof
        ? { action: "accept", content: res.proof }
        : verificationRefusal("cancel", "invalidResponse");
    } catch (err) {
      return verificationRefusal("cancel", verificationFailureReason(err));
    }
  }

  // Fail closed beyond the start-time checks: the session bus, or a server Codex brings up itself for
  // a feature the Lead's config turns off (ChatGPT apps, computer use), coming up anyway, or a
  // browser or computer-use key Codex only warned about, must stop the Lead. The user's own servers pass.
  private registerLeadWatches(): void {
    this.ep.onNotification("mcpServer/startupStatus/updated", (p) => {
      const name = typeof p?.name === "string" ? p.name : "";
      if (LEAD_FORBIDDEN_MCP_SERVERS.has(name)) this.failLeadClosed(leadViolation("toolsMismatch", `mcp server ${name}`));
    });
    const onWarning = (text: string) => {
      if (LEAD_FAIL_CLOSED_WARNING.test(text)) {
        const detail = leadViolation("sandboxNotReadOnly", text);
        if (this.threadId) this.failLeadClosed(detail);
        else this.leadIgnoredKey = detail;
        return;
      }
      log.warn("codex config warning for lead session %s: %s", this.sessionId, text);
    };
    this.ep.onNotification("configWarning", (p) => onWarning([p?.summary, p?.details].filter((t) => typeof t === "string").join(" ")));
    this.ep.onNotification("warning", (p) => onWarning(typeof p?.message === "string" ? p.message : ""));
  }

  private handleApproval(p: any, rpcId: number | string | undefined, opts: {
    title: string;
    reason?: string;
    command?: string;
    commandExact?: boolean;
    cwd?: string;
    detail?: string;
    options: Array<{ optionId: string; label: string; kind: "allow_once" | "allow_always" | "reject" }>;
    reply: (optionId: string | null) => unknown;
  }): Promise<unknown> {
    return new Promise((resolve) => {
      const key = this.retractorKey(rpcId);
      const group = this.promptGroup();
      this.retractors.set(key, group);
      this.askPermission({
        itemId: p?.itemId,
        title: opts.title,
        reason: opts.reason ?? p?.reason ?? undefined,
        ...(opts.command !== undefined ? { command: opts.command } : {}),
        ...(opts.commandExact !== undefined ? { commandExact: opts.commandExact } : {}),
        ...(opts.cwd !== undefined ? { cwd: opts.cwd } : {}),
        ...(opts.detail !== undefined ? { detail: opts.detail } : {}),
        // The Lead is asked once per call; a remembered answer would outlive the call it was given for.
        options: this.lead ? opts.options.filter((o) => o.kind !== "allow_always") : opts.options,
      }, (o, note) => {
        this.retractors.delete(key);
        resolve(opts.reply(o));
        if (note) this.steerDenyNote(note);
      }, group);
    });
  }

  // A codex decision carries no text, so the user's reason joins the running
  // turn as their own words. After the decline, so the model reads it as the
  // answer to the request it just lost; a turn that already ended drops it.
  private steerDenyNote(note: string): void {
    const turnId = this.activeTurnId;
    if (!this.threadId || !turnId) return;
    setTimeout(() => {
      this.ep.request("turn/steer", {
        threadId: this.threadId,
        expectedTurnId: turnId,
        input: [{ type: "text", text: `I denied that request. ${note}` }],
      }).catch((err: unknown) => log.warn({ err }, "codex turn/steer with a deny reason failed"));
    }, 0);
  }

  private fileChangeTitle(itemId: unknown): string {
    const paths = this.fileChangePaths.get(String(itemId ?? "")) ?? [];
    if (paths.length === 0) return "Apply file changes?";
    const shown = paths.slice(0, 3).join(", ");
    return `Apply changes to ${paths.length} file(s): ${shown}${paths.length > 3 ? ", …" : ""}`;
  }

  // codex's text-blob plan item — folded into the same synthetic plan item that
  // turn/plan/updated drives, and skipped once a structured plan has arrived.
  private handleTextPlan(p: any): void {
    const turnId: string = p?.turnId ?? this.activeTurnId ?? "";
    if (this.structuredPlanTurns.has(turnId)) return;
    this.emitPlan(turnId, [{ text: String(p?.item?.text ?? ""), status: "pending" }]);
  }
}

// Display names for codex's built-in permission profiles; the id still goes
// back on turn/start. The raw ":danger-full-access" read as "approve
// everything", but a profile sets only the sandbox: codex still asks before
// MCP tool calls, and the browser plugin asks before each site.
const PROFILE_NAMES: Record<string, string> = {
  ":danger-full-access": "Full access",
};

// codex-rs app-server's per-call ceiling for thread/turns/list pages.
const CODEX_TURNS_PAGE_MAX = 100;

// codex rejects a method it does not know while deserializing the request, so
// the refusal is serde's tagged-enum error ("unknown variant `<method>`") and
// carries no dedicated code. Matched on text: a miss only skips a fallback.
function isUnknownMethod(err: unknown, method: string): boolean {
  const message = err instanceof Error ? err.message : String(err);
  return message.includes(`unknown variant \`${method}\``);
}

// Both refusals come back before codex touches the thread's history, so a
// rollback after either cannot drop a turn twice. Timeouts and dropped streams
// are deliberately excluded: the revert may have landed.
function rollbackMayServe(err: unknown): boolean {
  const message = err instanceof Error ? err.message : String(err);
  return isUnknownMethod(err, "thread/revert") || message.includes("only supports paginated threads");
}

function questionRequest(q: FlatQuestion): QuestionRequest {
  return {
    kind: q.kind,
    prompt: q.prompt,
    ...(q.options ? { options: q.options } : {}),
  };
}

function permissionsTitle(profile: any): string {
  const parts: string[] = [];
  if (profile && typeof profile === "object") {
    if (profile.network) parts.push("network");
    if (profile.fileSystem) parts.push("file system");
  }
  return parts.length > 0 ? `Grant permissions: ${parts.join(", ")}` : "Grant additional permissions?";
}
