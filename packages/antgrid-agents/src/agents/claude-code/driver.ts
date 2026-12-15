import { ClaudeDriver } from "./chat-backend";
import { spawnClaude } from "./spawn";
import type { StructuredDriver } from "../../structured/structured-driver";
import type { DriverCtx } from "../types";

/**
 * The plugin directory out of a merged launch augmentation, or nothing when
 * this spawn carries none.
 *
 * Index-CHECKED, and that is the whole point: the augmentation merges two
 * profiles that fail independently, so a spawn whose plugin write failed still
 * carries the MCP pair. `args[indexOf(...) + 1]` reads `args[0]` on a miss and
 * hands claude the literal `--mcp-config` as a directory — a launch failure,
 * where the augmenter's contract is a session that starts without the plugin.
 */
export function pluginDirArg(args: string[]): string | undefined {
  const at = args.indexOf("--plugin-dir");
  return at >= 0 ? args[at + 1] : undefined;
}

/**
 * The preapproved tool list out of a merged launch augmentation. It rides as one
 * `--allowedTools=a,b` token (the CLI flag is variadic); the SDK takes the list
 * as an option instead, so the token is unpacked here. Absent => undefined.
 */
export function allowedToolsArg(args: string[]): string[] | undefined {
  const tools = joinedFlagValue(args, "--allowedTools")?.split(",").filter(Boolean);
  return tools?.length ? tools : undefined;
}

function withoutShellRules(tools: string[] | undefined): string[] | undefined {
  const kept = tools?.filter((t) => !/^(Bash|PowerShell)(\(|$)/.test(t));
  return kept?.length ? kept : undefined;
}

/** The value of a `--flag=value` token, the form the augmentation uses for flags
 *  whose separated form would swallow the user's next word. */
function joinedFlagValue(args: string[], flag: string): string | undefined {
  return args.find((arg) => arg.startsWith(`${flag}=`))?.slice(flag.length + 1);
}

// `spawn` is injectable so tests can observe the options without a real claude.
export function createDriver(ctx: DriverCtx, spawn: typeof spawnClaude = spawnClaude): StructuredDriver {
  // Bounded tail of the subprocess's stderr: startup failures (bad auth,
  // corrupted install) otherwise vanish silently — the SDK only invokes
  // this callback, it never surfaces stderr any other way.
  const stderrLines: string[] = [];
  let stderrBytes = 0;
  const pushStderr = (chunk: string) => {
    for (const line of chunk.split("\n")) {
      if (!line) continue;
      stderrLines.push(line);
      stderrBytes += line.length;
    }
    while (stderrLines.length > 40 || stderrBytes > 8_192) {
      stderrBytes -= stderrLines.shift()?.length ?? 0;
    }
  };
  const chatAug = ctx.chatAugment();
  // `claude update` is install-method-sensitive, but this is detection
  // only; the run itself is fail-soft (see the agent:update handler).
  ctx.emitUpdateCheck();
  const lead = ctx.lead;
  if (lead) {
    // The Lead's launch is built entirely from its profile: the shared plugin,
    // MCP config and allow rules would widen what it may touch.
    return new ClaudeDriver({
      sessionId: ctx.sessionId,
      sendMessage: ctx.send,
      cwd: ctx.projectPath,
      lead: { toolNames: lead.mcp.toolNames, onReadOnlyViolation: lead.onReadOnlyViolation },
      spawn: ({ canUseTool, onElicitation, abort, resume, onExit }) =>
        spawn({ cwd: ctx.projectPath, canUseTool, onElicitation, resume, onExit,
          onStderr: pushStderr, abortController: abort, extraEnv: chatAug.env,
          lead }),
      onSessionId: ctx.onAgentSession,
      onExited: ctx.onExited,
      stderrTail: () => stderrLines.join("\n"),
    });
  }
  const pluginDir = pluginDirArg(chatAug.args);
  const mcpConfig = joinedFlagValue(chatAug.args, "--mcp-config");
  const augAllowed = allowedToolsArg(chatAug.args);
  // A worker's mode comes from the Lead's profile, never from approvalPolicy, and
  // it holds no standing shell allow rule, so a publish-shaped call still reaches
  // the bridge's own prompt handling.
  const allowedTools = ctx.worker ? withoutShellRules(augAllowed) : augAllowed;
  const approvalPolicy = ctx.worker ? "default" : ctx.approvalPolicy;
  return new ClaudeDriver({
    sessionId: ctx.sessionId,
    sendMessage: ctx.send,
    cwd: ctx.projectPath,
    ...(ctx.worker ? { worker: { mode: ctx.worker.mode ?? "ask" } } : {}),
    spawn: ({ canUseTool, onElicitation, abort, resume, onExit, workerMode }) =>
      spawn({ cwd: ctx.projectPath, canUseTool, onElicitation, resume, onExit,
        approvalPolicy,
        // The driver's live value, so a mode set between construction and spawn is not lost.
        ...(ctx.worker ? { worker: { mode: workerMode ?? ctx.worker.mode ?? "ask" } } : {}),
        ...(allowedTools ? { allowedTools } : {}),
        onStderr: pushStderr, abortController: abort,
        extraArgs: {
          ...(pluginDir ? { "plugin-dir": pluginDir } : {}),
          ...(mcpConfig ? { "mcp-config": mcpConfig } : {}),
        },
        extraEnv: chatAug.env }),
    onSessionId: ctx.onAgentSession,
    onExited: ctx.onExited,
    stderrTail: () => stderrLines.join("\n"),
  });
}
