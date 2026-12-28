import { homedir } from "node:os";
import { join } from "node:path";
import { z } from "zod";
import { hookShellCommand } from "../../hook-command";
import { logger } from "../../host";
import { compact, parseOrEmpty, titlePost, type HookInvocation, type HookPost } from "../hook-posts";
import { NO_INJECTION } from "../launch-inject";
import { runningUnderTest } from "../test-runner";
import { installManagedTomlHook } from "../toml-hooks";
import type { HookInjectCtx, HookPostCtx, LaunchAugmentation } from "../types";

const begin = "# BEGIN ANTGRID KIMI IDENTITY";
const end = "# END ANTGRID KIMI IDENTITY";

// Ours by what it runs rather than by the markers around it: Kimi's own config
// writer drops comments, and a relocated bridge leaves a command naming the
// old binary, which Kimi would otherwise keep running beside the new one.
function isManaged(hook: unknown): boolean {
  const { event, command } = (hook ?? {}) as { event?: unknown; command?: unknown };
  return typeof event === "string" && typeof command === "string"
    && HOOKED.some(([kimiEvent, name]) => kimiEvent === event
      && new RegExp(`(["'])kimi\\1\\s+(["'])${name}\\2\\s*$`).test(command));
}

// Kimi's own event names mapped to our hook events. TurnStarted is not used:
// UserPromptSubmit is the one that carries the submitted prompt's session.
// Interrupt and StopFailure close turns Stop never reports: a turn that dies on
// a provider error fires StopFailure alone.
const HOOKED = [
  ["SessionStart", "session-start"],
  ["UserPromptSubmit", "user-prompt"],
  ["Stop", "stop"],
  ["StopFailure", "stop-failure"],
  ["Interrupt", "interrupt"],
] as const;

export function inject({ kimiHome, hookCommand }: HookInjectCtx): LaunchAugmentation {
  // Kimi exposes only user-level hooks.
  if (kimiHome === undefined && runningUnderTest()) return NO_INJECTION;
  const path = join(kimiHome ?? process.env.KIMI_CODE_HOME ?? join(homedir(), ".kimi-code"), "config.toml");
  try {
    // Kimi's hook runner uses Node shell:true (cmd.exe on Windows), not
    // PowerShell. Every kimi on the machine runs this hook and waits for it, so
    // outside an Antgrid terminal, where its post would be dropped anyway, the
    // shell skips starting the bridge binary at all.
    const fields = HOOKED.map(([event, name]) => {
      const run = hookShellCommand(hookCommand, "kimi", name, { callOperator: false });
      const command = process.platform === "win32"
        ? `if defined ANTGRID_TERMINAL_ID ${run}`
        : `test -z "$ANTGRID_TERMINAL_ID" || ${run}`;
      return { event, command, timeout: 5 };
    });
    installManagedTomlHook({ path, begin, end, isManaged, agent: "Kimi", fields });
    return { args: [], env: {}, observation };
  } catch (error) {
    logger.warn("Could not install Kimi session identity hook: %s", error);
    return NO_INJECTION;
  }
}

export const events = ["session-start", "user-prompt", "stop", "stop-failure", "interrupt"] as const;
export const turnBoundaryEvents = { start: ["user-prompt"], end: ["stop", "stop-failure", "interrupt"] } as const;
export const posts = ["/session-title", "/turn-start", "/notify", "/handler-event"] as const;
// notifications stays false: the audible/OSC 9 signal is still the source, and
// Stop posts a task_complete only to close the turn.
export const observation = { notifications: false, titles: true, handler: false, turnStart: true, turnEnd: true, hookAlive: false } as const;
const Payload = z.object({
  session_id: z.string().nullish(),
  session_title: z.string().nullish(),
  agent_id: z.string().nullish(),
  transcript_path: z.string().nullish(),
  error_type: z.string().nullish(),
  error_message: z.string().nullish(),
});

// Stop fires for a subagent's turn too, under the parent's session id, while the
// parent is still working. 2.11 names the agent in every turn hook; 2.10 shows it
// only in Stop's transcript path, <session>/agents/<agent>/wire.jsonl. 2.1.1
// sends neither, so there a subagent's Stop cannot be told from the session's.
const AGENT_WIRE = /[\\/]agents[\\/]([^\\/]+)[\\/]wire\.jsonl$/;

function fromSubagent({ agent_id, transcript_path }: z.infer<typeof Payload>): boolean {
  const agent = agent_id ?? (transcript_path ? AGENT_WIRE.exec(transcript_path)?.[1] : undefined);
  return agent !== undefined && agent !== "main";
}

export async function toPosts(invocation: HookInvocation, { port, terminalId, readStdin }: HookPostCtx): Promise<HookPost[]> {
  if (!terminalId) return [];
  const payload = parseOrEmpty(Payload, await readStdin());
  if (!payload || fromSubagent(payload)) return [];
  switch (invocation.event) {
    case "session-start":
      return compact([titlePost(port, terminalId, payload.session_id, "kimi", payload.session_title ? { title: payload.session_title } : {})]);
    case "user-prompt":
      return [{ port, path: "/turn-start", body: { terminalId } }];
    case "stop":
      return [
        { port, path: "/notify", body: { type: "task_complete", agent: "kimi", terminalId } },
        { port, path: "/handler-event", body: { terminalId, agent: "kimi", event: "turn_end", transcriptPath: "", sessionId: payload.session_id ?? "" } },
      ];
    case "stop-failure":
      return [
        { port, path: "/handler-event", body: { terminalId, agent: "kimi", event: "turn_failed", transcriptPath: "", sessionId: payload.session_id ?? "", errorClass: payload.error_type || "unknown" } },
        { port, path: "/notify", body: { type: "error", agent: "kimi", terminalId, ...(payload.error_message ? { message: payload.error_message } : {}) } },
      ];
    case "interrupt":
      return [{ port, path: "/handler-event", body: { terminalId, agent: "kimi", event: "turn_interrupted", transcriptPath: "", sessionId: payload.session_id ?? "" } }];
    default:
      return [];
  }
}
