import { query } from "@anthropic-ai/claude-agent-sdk";
import type { SDKMessage, SDKUserMessage, CanUseTool, OnElicitation } from "@anthropic-ai/claude-agent-sdk";
import { spawn } from "node:child_process";
import { stripInheritedCertOverrides } from "../../host";
import { stripParentClaudeSession } from "./parent-session";
import type { ApprovalPolicy, DriverLeadProfile, WorkerPermissionMode } from "../types";
import { isPublishShaped, isPublishShapedToolName } from "../../structured/publish-shape";
import { CLAUDE_WORKER_CHAT_MODES } from "./permission-modes";
import { LEAD_MCP_SERVER, LEAD_READ_TOOLS } from "../lead-profile";
import { LEAD_MCP_ENV_VARS } from "../codex/mcp";

// The slice of the SDK Query object the driver needs (injectable for tests —
// same rationale as CodexEndpoint). The SDK does not export Query cleanly.
export interface ClaudeQueryLike extends AsyncIterable<SDKMessage> {
  interrupt(): Promise<void>;
  setModel(model?: string): Promise<void>;
  setPermissionMode(mode: string): Promise<void>;
  supportedCommands(): Promise<any[]>;
  supportedModels(): Promise<any[]>;
  // Control-channel RPC returning the full init payload (commands, models,
  // account info) — unlike supportedModels()/supportedCommands(), this
  // resolves even with nothing pushed to the prompt stream, forcing the
  // subprocess to boot eagerly instead of waiting on the first prompt
  // (probe-verified against the real binary; see chat-backend.ts's
  // discoverCapabilities()).
  initializationResult(): Promise<any>;
  // Current context occupancy from the control channel. Optional because test
  // doubles and older SDK shapes may not expose this request.
  getContextUsage?(): Promise<any>;
  // Merges into the flag settings layer mid-session (probe-verified: resolves
  // cleanly whether called before or after boot). effortLevel is the live
  // "set effort" mechanism — there is no dedicated setEffort() on Query.
  // ultracode is the session flag behind Claude Code's top effort rung
  // (xhigh + standing dynamic-workflow orchestration) — it is NOT an
  // effortLevel value, so it's set on its own key.
  applyFlagSettings(settings: { effortLevel?: string | null; ultracode?: boolean }): Promise<void>;
  // Stops a background task by id; the SDK then emits a task_notification
  // with status "stopped" (sdk.d.ts Query.stopTask).
  stopTask(taskId: string): Promise<void>;
  close(): void;
}

export interface PromptStreamController {
  push(msg: SDKUserMessage): void;
  end(reason: string): void;
  isEnded(): boolean;
}

export interface SpawnClaudeOpts {
  cwd: string;
  binPath?: string;
  resume?: string;
  model?: string;
  canUseTool: CanUseTool;
  onElicitation?: OnElicitation;
  onStderr: (line: string) => void;
  abortController: AbortController;
  /** Fires with the child's exit code (null for a signal). Registered before the SDK sees the child so the code is known by the time its iterator ends. */
  onExit?: (code: number | null) => void;
  extraArgs?: Record<string, string | null>;
  extraEnv?: Record<string, string>;
  approvalPolicy?: ApprovalPolicy;
  allowedTools?: string[];
  /** A lead-made worker: its permission mode follows the Lead and its publish-shaped calls are forced to canUseTool. */
  worker?: { mode: WorkerPermissionMode };
  /** Read-only Lead profile. When set, every other permission input on this object is ignored. */
  lead?: DriverLeadProfile;
}

export interface SpawnedClaude {
  query: ClaudeQueryLike;
  controller: PromptStreamController;
}

// Keep native provider/configuration variables while removing parent-session
// identity. A chat child must own its session without losing the user's setup.
export function buildClaudeEnv(base?: Record<string, string | undefined>): Record<string, string> {
  const src = base ?? (process.env as Record<string, string | undefined>);
  const env = stripInheritedCertOverrides(stripParentClaudeSession({ ...src }) as Record<string, string>);
  env.CLAUDE_CODE_ENTRYPOINT ??= "cli";                 // first-party rate-limit lane
  // Antgrid owns the session lifecycle; a conversation that hands itself to
  // Claude Code's own background supervisor leaves the slot pointing at a job
  // this bridge does not manage. Chat mode surfaces claude's slash commands
  // (chat-backend's ingestCommands), so `/background` is reachable here too.
  env.CLAUDE_CODE_DISABLE_AGENT_VIEW ??= "1";
  if (process.platform === "win32" && env.USERPROFILE) env.HOME ??= env.USERPROFILE;
  return env;
}

// Explicit paths win verbatim; bare names (incl. the known-agents default
// "claude") must be resolved via PATH because the SDK spawns the executable
// directly — no shell lookup, so a bare name won't spawn on Windows.
export function resolveClaudeBinary(pathHint?: string): string {
  const hint = pathHint ?? "claude";
  if (hint.includes("/") || hint.includes("\\")) return hint;
  return Bun.which(hint) ?? hint; // PATH is augmented at host startup (host-path.ts); let query() surface a not-found error otherwise
}

// Persistent prompt stream: yields queued user messages and blocks (never
// returns) until end() so the SDK keeps the binary's stdin open for the whole
// session. Ending it lets streamInput() return → transport.endInput() closes
// stdin cleanly. See spawn/driver notes: bare-string prompts cause "Stream closed".
export function createPersistentPromptStream(initial?: SDKUserMessage): {
  iterable: AsyncIterable<SDKUserMessage>; controller: PromptStreamController;
} {
  const queue: SDKUserMessage[] = [];
  if (initial) queue.push(initial);
  let ended = false;
  let wake: (() => void) | null = null;
  const notify = () => { const w = wake; wake = null; w?.(); };

  async function* gen(): AsyncGenerator<SDKUserMessage> {
    while (true) {
      while (queue.length) yield queue.shift()!;
      if (ended) return;
      await new Promise<void>((r) => { wake = r; });
    }
  }
  return {
    iterable: gen(),
    controller: {
      push: (m) => { queue.push(m); notify(); },
      end: () => { ended = true; notify(); },
      isEnded: () => ended,
    },
  };
}

// The bridge's own state (host token, run ids) lives here; the Lead never needs it.
const LEAD_READ_DENY = ["Read(~/.antgrid/**)", "Read(~/.antgrid-dev/**)"] as const;

const ASK_HOOK_OUTPUT = {
  hookSpecificOutput: { hookEventName: "PreToolUse" as const, permissionDecision: "ask" as const },
};

// Only these CLI modes may leave a call to the mode itself. Anything else, including a mode this
// code does not know, asks, so an unavailable or failed mode switch fails toward the bridge.
const narrowMode = (mode: unknown): boolean => mode === "auto" || mode === "bypassPermissions";

// Settings `permissions.allow` rules and the mode's own classifier skip canUseTool, so an ask is the
// only route by which a worker's publish reaches the bridge. In acceptEdits, default and plan every
// shell call asks, which is Ask mode. PowerShell sits beside Bash on Windows and has its own allow rules.
const WORKER_ASK_HOOKS = [
  {
    matcher: "^(Bash|PowerShell)$",
    hooks: [async (input: any) => {
      const command = input?.tool_input?.command;
      return narrowMode(input?.permission_mode) && typeof command === "string" && !isPublishShaped(command)
        ? {}
        : ASK_HOOK_OUTPUT;
    }],
  },
  {
    matcher: "^mcp__",
    // Every mode: an allow rule in settings skips canUseTool in acceptEdits too, so the mode never covers a remote-writing MCP tool.
    hooks: [async (input: any) => isPublishShapedToolName(String(input?.tool_name ?? "")) ? ASK_HOOK_OUTPUT : {}],
  },
];

function leadOptions(lead: DriverLeadProfile) {
  return {
    tools: [...LEAD_READ_TOOLS],
    allowedTools: [...LEAD_READ_TOOLS, ...lead.mcp.toolNames.map((n) => `mcp__${LEAD_MCP_SERVER}__${n}`)],
    disallowedTools: [...LEAD_READ_DENY],
    // Placeholders only: Claude expands ${VAR} from its own environment, so the
    // secret never appears in argv or in this object.
    mcpServers: {
      [LEAD_MCP_SERVER]: {
        type: "stdio" as const,
        command: lead.mcp.command.binary,
        args: [...lead.mcp.command.preargs],
        env: Object.fromEntries(LEAD_MCP_ENV_VARS.map((v) => [v, `\${${v}}`])),
      },
    },
    strictMcpConfig: true,
    permissionMode: "dontAsk" as const,
    systemPrompt: { type: "preset" as const, preset: "claude_code" as const, append: lead.instructions },
  };
}

export function spawnClaude(opts: SpawnClaudeOpts, sdkQuery: typeof query = query): SpawnedClaude {
  const { iterable, controller } = createPersistentPromptStream();
  const lead = opts.lead;
  const q = sdkQuery({
    prompt: iterable,
    options: {
      pathToClaudeCodeExecutable: resolveClaudeBinary(opts.binPath),
      cwd: opts.cwd,
      settingSources: ["user", "project", "local"],
      systemPrompt: { type: "preset", preset: "claude_code" },
      ...(!lead && !opts.worker && opts.approvalPolicy === "bypass"
        ? { permissionMode: "bypassPermissions", allowDangerouslySkipPermissions: true }
        : {}),
      // Explicit, because the SDK's `default` is stripped by nativeClaudeArgs and a native
      // `permissions.defaultMode` of auto or bypass would then answer Bash without the bridge.
      ...(!lead && opts.worker
        ? {
          permissionMode: CLAUDE_WORKER_CHAT_MODES[opts.worker.mode],
          // A later switch to full needs the flag at launch: the CLI refuses setPermissionMode("bypassPermissions") without it.
          allowDangerouslySkipPermissions: true,
          hooks: { PreToolUse: WORKER_ASK_HOOKS },
        }
        : {}),
      // Owning the spawn is the only way to drop the SDK's forced default mode
      // (see nativeClaudeArgs). It also turns the SDK's `stderr` option inert,
      // so stderr is read here.
      spawnClaudeCodeProcess: (options) => {
        const child = spawn(options.command, nativeClaudeArgs(options.args),
          { cwd: options.cwd, env: options.env, signal: options.signal, stdio: "pipe", windowsHide: true });
        child.once("exit", (code) => opts.onExit?.(code));
        child.stderr.on("data", (chunk: Buffer) => opts.onStderr(chunk.toString()));
        return child;
      },
      canUseTool: opts.canUseTool,
      onElicitation: opts.onElicitation,
      env: { ...buildClaudeEnv(), ...(opts.extraEnv ?? {}) },
      abortController: opts.abortController,
      ...(opts.model ? { model: opts.model } : {}),
      ...(opts.resume ? { resume: opts.resume } : {}),
      ...(!lead && opts.extraArgs ? { extraArgs: opts.extraArgs } : {}),
      // Allow rules, not canUseTool: the user's deny rules still outrank them. The SDK
      // warns (CLAUDE_SDK_CAN_USE_TOOL_SHADOWED) that canUseTool is skipped for these
      // tools on every query; that is the intent, not a misconfiguration.
      ...(!lead && opts.allowedTools ? { allowedTools: opts.allowedTools } : {}),
      ...(lead ? leadOptions(lead) : {}),
    },
  }) as unknown as ClaudeQueryLike;
  return { query: q, controller };
}

// The pinned SDK emits --permission-mode default even when no mode is selected.
// Leave that choice to the CLI so permissions.defaultMode in native settings
// remains effective; explicit Antgrid bypass and live mode picks still win.
export function nativeClaudeArgs(args: string[]): string[] {
  const result = [...args];
  const at = result.indexOf("--permission-mode");
  // Only `default` is stripped. An explicit `dontAsk` must reach the CLI; without the flag, project settings would pick the mode.
  if (at >= 0 && result[at + 1] === "default") result.splice(at, 2);
  return result;
}
