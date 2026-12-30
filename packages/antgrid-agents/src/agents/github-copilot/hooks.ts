import { join } from "node:path";
import { z } from "zod";
import { hookShellCommand, type HookCommand } from "../../hook-command";
import { materializeJson, NO_INJECTION } from "../launch-inject";
import { compact, parseOrEmpty, titlePost, type HookInvocation, type HookPost } from "../hook-posts";
import type { HookInjectCtx, HookPostCtx, LaunchAugmentation } from "../types";

function materializeCopilotPlugin(
  abDir: string,
  command: HookCommand,
): string | null {
  const targetDir = join(abDir, "plugin", "copilot");
  const manifestPath = join(targetDir, "plugin.json");
  const manifest = {
    name: "antgrid-copilot",
    version: "0.1.0",
    description: "Antgrid bundled GitHub Copilot plugin",
    hooks: {
      sessionStart: [
        {
          type: "command",
          command: hookShellCommand(command, "github-copilot", "session-start"),
          timeoutSec: 5,
        },
      ],
      agentStop: [
        {
          type: "command",
          command: hookShellCommand(command, "github-copilot", "agent-stop"),
          timeoutSec: 5,
        },
      ],
      userPromptSubmitted: [
        {
          type: "command",
          command: hookShellCommand(command, "github-copilot", "user-prompt"),
          timeoutSec: 5,
        },
      ],
      // postToolUse, not preToolUse: Copilot denies the tool call when a
      // preToolUse hook fails, so a liveness ping there would turn a bridge
      // that cannot start into a session that can run no tools.
      postToolUse: [
        {
          type: "command",
          command: hookShellCommand(command, "github-copilot", "post-tool-use"),
          timeoutSec: 5,
        },
      ],
      // Fires only once a prompt is on screen, and Copilot does not wait for it.
      notification: [
        {
          type: "command",
          command: hookShellCommand(command, "github-copilot", "notification"),
          timeoutSec: 5,
        },
      ],
    },
  };
  return materializeJson("bundled Copilot plugin", { [manifestPath]: manifest }) ? targetDir : null;
}

export function inject({ abDir, hookCommand }: HookInjectCtx): LaunchAugmentation {
  const pluginDir = materializeCopilotPlugin(abDir, hookCommand);
  return pluginDir ? { args: ["--plugin-dir", pluginDir], env: {} } : NO_INJECTION;
}

// Copilot has shipped the session id under all of these spellings; the nested
// `session` object is `.nullish()` for the same serde-null reason as its fields.
const CopilotPayloadSchema = z.object({
  sessionId: z.string().nullish(),
  session_id: z.string().nullish(),
  conversationId: z.string().nullish(),
  conversation_id: z.string().nullish(),
  session: z
    .object({
      id: z.string().nullish(),
      sessionId: z.string().nullish(),
    })
    .nullish(),
});

const NotificationPayloadSchema = z.object({
  notification_type: z.string().nullish(),
  message: z.string().nullish(),
  // Must not cost the alert if it changes shape: Copilot already writes its
  // time as text in the hooks it runs for Claude's settings.
  timestamp: z.number().nullish().catch(undefined),
});

// The two that block on the user. Copilot sends others through the same event,
// such as a finished shell command, and none of those needs an answer.
const BLOCKING_NOTIFICATIONS = new Map([
  ["permission_prompt", "permission_request"],
  ["elicitation_dialog", "question"],
]);

export const events = ["session-start", "agent-stop", "user-prompt", "post-tool-use", "notification"] as const;

// `user-prompt` is userPromptSubmitted, which fires before each submitted prompt
// reaches the model, so Copilot's turn start is reported rather than inferred
// from a keystroke. `agent-stop` is the only closer: Copilot's OSC "Agent
// finished" never reaches the work status (no `normalizeTerminalNotification`).
export const turnBoundaryEvents = {
  start: ["user-prompt"],
  end: ["agent-stop"],
} as const;

// Copilot runs each hook through PowerShell and a fresh bridge process, the same
// spawn chain whose latency made codex's start hook land seconds after Enter.
export const provisionalTurnStart = true;

// `/handler-event` carries only `turn_end`, which closes the work-status turn
// without filing a notification. It takes an open prompt down with it: no
// Copilot hook reports a prompt as answered.
export const posts = ["/session-title", "/turn-start", "/turn-activity", "/notify", "/handler-event"] as const;
export const observation = { notifications: true, titles: true, handler: false, turnStart: true, turnEnd: true, hookAlive: false } as const;

// Copilot's plugin host runs hooks without our environment, so the port has to
// come off disk.
export const portFileFallback = true;

export async function toPosts(
  invocation: HookInvocation,
  { port, terminalId, readStdin }: HookPostCtx,
): Promise<HookPost[]> {
  // Drained before the event branch: postToolUse's payload carries the tool's
  // whole result, and a pipe nobody reads can block the writer.
  const raw = await readStdin();
  // Both need the terminal id: without one /turn-start and /turn-activity open
  // the unattributed turn, which reads every running session as working.
  if (invocation.event === "user-prompt") {
    return terminalId ? [{ port, path: "/turn-start", body: { terminalId } }] : [];
  }
  if (invocation.event === "post-tool-use") {
    return terminalId ? [{ port, path: "/turn-activity", body: { terminalId } }] : [];
  }
  if (invocation.event === "notification") {
    const notice = parseOrEmpty(NotificationPayloadSchema, raw);
    const type = BLOCKING_NOTIFICATIONS.get(notice?.notification_type ?? "");
    return type && terminalId
      ? [{ port, path: "/notify", body: {
          type, agent: "github-copilot", terminalId,
          ...(notice?.message ? { message: notice.message } : {}),
          // Copilot does not wait for this hook, so the user can answer first.
          ...(notice?.timestamp ? { raisedAt: notice.timestamp } : {}),
        } }]
      : [];
  }
  const posts: Array<HookPost | null> = [];
  // Ahead of the parse: the turn must close even on a payload we cannot read.
  if (invocation.event === "agent-stop" && terminalId) {
    posts.push({ port, path: "/handler-event", body: { terminalId, agent: "github-copilot", event: "turn_end", closesPrompts: true } });
  }
  const input = parseOrEmpty(CopilotPayloadSchema, raw);
  if (!input) return compact(posts);
  const sessionId =
    input.sessionId ??
    input.session_id ??
    input.session?.id ??
    input.session?.sessionId ??
    input.conversationId ??
    input.conversation_id;
  posts.push(
    titlePost(port, terminalId, sessionId, "github-copilot", {
      // The resume id was already captured at session-start, so the stop post is
      // title resolution only — /session-title skips setAgentSession on it.
      ...(invocation.event === "agent-stop" ? { titleOnly: true } : {}),
    }),
  );

  return compact(posts);
}
