import { join } from "node:path";
import { z } from "zod";
import type { HookCommand } from "../../hook-command";
import { materializeJson } from "../launch-inject";
import { compact, namesTheSession, parseOrEmpty, titlePost, type HookInvocation, type HookPost, type HookStdoutProfile } from "../hook-posts";
import { MEMORY_SESSION_NOTICE, memorySessionStartOutput } from "../../memory-guidance";
import type { HookInjectCtx, HookPostCtx, LaunchAugmentation } from "../types";

// The one tool whose whole purpose is to stop and ask the user. Claude renders
// it through the same permission dialog as any other call, so its Notification
// is indistinguishable from an ordinary permission prompt — a PreToolUse
// matcher is the only signal that NAMES the tool, and the only way a terminal
// session can report a question as a question.
const ASK_QUESTION_TOOL = "AskUserQuestion";

function claudeHook(command: HookCommand, event: string) {
  return {
    type: "command",
    command: command.binary,
    args: [...command.preargs, "claude", event],
    timeout: 5,
  };
}

function materializeClaudePlugin(
  abDir: string,
  command: HookCommand,
): string | null {
  const targetDir = join(abDir, "plugin", "claude");
  const manifestPath = join(targetDir, ".claude-plugin", "plugin.json");
  const hooksPath = join(targetDir, "hooks", "hooks.json");
  const manifest = {
    name: "antgrid-session-namer",
    version: "0.1.0",
    description: "Reports agent lifecycle events to the Antgrid bridge.",
  };
  const hooks = {
    hooks: {
      SessionStart: [{ hooks: [claudeHook(command, "session-start")] }],
      Stop: [{ hooks: [claudeHook(command, "stop")] }],
      // A turn that died on a provider fault fires StopFailure INSTEAD of Stop,
      // so without this an armed Handler sees nothing for the whole limit window.
      StopFailure: [{ hooks: [claudeHook(command, "stop-failure")] }],
      // Claude matches a Notification hook's `matcher` against `notification_type`
      // (its own hook metadata says so), so this is what keeps the hook process
      // from spawning for the types `toPosts` below throws away — an installed
      // CLI old enough to send no type at all ignores the matcher and sends
      // every Notification regardless, which is why `toPosts` still has to keep
      // its no-type fallback rather than trusting this to gate them. The two
      // elicitation types are included because the CLI's own dialog registry
      // classes them a session-level block (`waitingFor: "input needed"`), same
      // as a permission prompt, not a background event.
      Notification: [{ matcher: "permission_prompt|idle_prompt|elicitation_dialog|elicitation_url_dialog", hooks: [claudeHook(command, "notification")] }],
      // The trio that makes a terminal session's own question visible. The
      // `matcher` is a RegEx over the tool name, so all three run for this one
      // tool and nothing else. The post hooks are not decoration: they carry the
      // same `tool_use_id` back, and on a PTY there is no resolve RPC — that id
      // returning is the only deterministic word that the question is over.
      //
      // Both completions are registered because they are alternatives: a call
      // that fails reports PostToolUseFailure INSTEAD of PostToolUse. A question
      // the user escapes out of reports NEITHER (measured on 2.1.332 and
      // 2.1.337), and Claude fires no Stop or StopFailure on an interrupt either,
      // so that case is retired by `Interrupt` below. Without it the session
      // would rest at "needs you" and swallow every later block on that slot as
      // a re-announcement of a prompt that is no longer on screen.
      //
      // None may take `async: true`. A synchronous PreToolUse completes before
      // the dialog is drawn, which is what puts the question on record ahead of
      // the permission Notification Claude schedules seconds later — and that
      // ordering is the whole basis for suppressing the second one.
      PreToolUse: [{ matcher: ASK_QUESTION_TOOL, hooks: [claudeHook(command, "question")] }],
      // A second, catch-all group on the SAME event: Claude runs every matching
      // group for one tool call, so AskUserQuestion still fires both. This one
      // is `async` — unlike its sibling above — because it re-asserts a status
      // the turn already has rather than reporting a fact only a synchronous
      // hook can order against the Notification Claude schedules afterward.
      PostToolUse: [
        { matcher: ASK_QUESTION_TOOL, hooks: [claudeHook(command, "question-answered")] },
        { matcher: "", hooks: [{ ...claudeHook(command, "tool-done"), async: true }] },
      ],
      PostToolUseFailure: [
        { matcher: ASK_QUESTION_TOOL, hooks: [claudeHook(command, "question-answered")] },
        // A second, catch-all group on the SAME event, same reasoning as
        // PostToolUse's catch-all above: a failed tool call is still activity,
        // and this is the only re-assert a turn gets when the failing call is
        // the last thing before an otherwise-silent stretch. Async because it
        // reports a fact, not the ordering PreToolUse/PostToolUse/
        // PostToolUseFailure's AskUserQuestion trio depends on.
        { matcher: "", hooks: [{ ...claudeHook(command, "tool-failed"), async: true }] },
      ],
      // A fresh turn: resets control-plane work status to "working" so a
      // re-prompt of an existing session (the Stop hook already fired
      // task_complete) no longer reads as done/attention. See hook-runner's
      // "user-prompt" event → POST /turn-start.
      UserPromptSubmit: [{ hooks: [claudeHook(command, "user-prompt")] }],
      // The turn ended without a Stop: Esc or Ctrl+C, a denied permission dialog
      // (an escaped AskUserQuestion included), a rewind. Claude 2.1.337 added the
      // event; an older CLI ignores the key and still runs every hook above.
      // Never `async`: an async run could post after the next prompt's
      // turn-start and close that turn instead.
      Interrupt: [{ hooks: [claudeHook(command, "interrupt")] }],
    },
  };
  return materializeJson("Claude plugin", { [manifestPath]: manifest, [hooksPath]: hooks }) ? targetDir : null;
}

export function inject({ abDir, hookCommand }: HookInjectCtx): LaunchAugmentation {
  const pluginDir = materializeClaudePlugin(abDir, hookCommand);
  return pluginDir
    ? { args: ["--plugin-dir", pluginDir], env: {}, notificationsInjected: true }
    : { args: [], env: {}, notificationsInjected: false };
}

const ClaudePayloadSchema = z.object({
  session_id: z.string().nullish(),
  transcript_path: z.string().nullish(),
  message: z.string().nullish(),
  // UserPromptSubmit only: the text the user just submitted. Verified against
  // the shipped CLI, whose hook input for that event is
  // `{hook_event_name:"UserPromptSubmit", prompt, session_title, ...}`.
  prompt: z.string().nullish(),
  // StopFailure only. Left a bare string rather than the CLI's enum so a value
  // added upstream still classifies (as a transient) instead of failing the
  // parse and dropping the event.
  error: z.string().nullish(),
  // PreToolUse/PostToolUse: Claude's own id for THIS tool call, and the only
  // thing correlating the question with the report that answered it — the
  // escalation raised by one is retired by the other. The tool itself is not
  // modelled: the hook's `matcher` is what selects it, so a payload reaching
  // here is already AskUserQuestion's.
  tool_use_id: z.string().nullish(),
  // AskUserQuestion's input, narrowed to what names the block. `options` are
  // deliberately not modelled: the escalation is answered as free text, so the
  // labels would only bloat a loopback POST nobody reads them from.
  tool_input: z.object({
    questions: z.array(z.object({
      question: z.string().nullish(),
      header: z.string().nullish(),
    })).nullish(),
  }).nullish(),
  // Notification only: the CLI's own name for what it is announcing
  // ("permission_prompt", "idle_prompt", …). Absent on an older installed CLI,
  // which is the whole reason the message-text fallback survives below.
  notification_type: z.string().nullish(),
  permission_mode: z.string().nullish(),
});
type ClaudePayload = z.infer<typeof ClaudePayloadSchema>;

// "user-prompt" (→ /turn-start + /session-title): Claude exposes a
// UserPromptSubmit hook that fires before each new turn, and it is the ONLY
// turn-start signal a terminal-mode Claude session has (chat sessions get
// precise `agent:turn-start` frames from their driver instead). Codex declares
// its own UserPromptSubmit-backed "user-prompt" independently (see
// ../codex/hooks.ts). Cursor/Copilot expose no pre-turn hook at all, so their
// terminal-mode sessions infer the start from a submitted keystroke — see
// `needsKeystrokeTurnStart` in ../registry.ts, which reads the
// `turnBoundaryEvents` declared below. Their turn-END hooks still deliver
// attention/error/done.
//
// "question"/"question-answered" are the AskUserQuestion pair, the second of
// which is raised by either completion hook — the two are alternatives and
// report the same fact. They post only to paths `posts` already declares, and
// neither is a turn boundary — a question is a pause inside a turn, not the end
// of one.
export const events = [
  "session-start", "stop", "stop-failure", "notification", "user-prompt",
  "question", "question-answered", "tool-done", "tool-failed", "interrupt",
] as const;

// "stop-failure" is deliberately not an `end`: it posts a turn-end notify only
// on the fatal classes, and claude never infers a turn start anyway.
export const turnBoundaryEvents = {
  start: ["user-prompt"],
  end: ["stop", "interrupt"],
} as const;

export const posts = ["/session-title", "/turn-start", "/turn-activity", "/notify", "/handler-event", "/memory/bootstrap"] as const;

// Claude Code fires SessionStart on startup, resume, clear and compaction, so
// the notice comes back after a compaction summarises it away.
export const stdout: HookStdoutProfile = memorySessionStartOutput(MEMORY_SESSION_NOTICE);
export const observation = { notifications: true, titles: true, handler: true, turnStart: true, turnEnd: true, hookAlive: false } as const;

// StopFailure reasons no amount of waiting fixes. They take the ordinary
// turn_end path so the judge escalates at once, matching what the chat-side
// classifier does with the same categories — parking them instead would burn
// the transient ceiling on two useless "continue" nudges first.
const CLAUDE_FATAL_STOP_ERRORS = new Set([
  "authentication_failed", "oauth_org_not_allowed", "billing_error",
  "invalid_request", "model_not_found", "max_output_tokens",
  "account_on_hold", "verification_required", "cloud_credential_error",
]);

// Anything unrecognized is treated as transient: a value added upstream should
// cost a backoff, not an immediate page.
function claudeStopFailureEvent(errorClass: string): "limit_hit" | "turn_failed" | "turn_end" {
  if (errorClass === "rate_limit") return "limit_hit";
  return CLAUDE_FATAL_STOP_ERRORS.has(errorClass) ? "turn_end" : "turn_failed";
}

// Bounds the loopback POST, not the display. Set to the engine's escalation row
// width, which is a ceiling rather than a parity: the engine clips the COMPOSED
// body ("Agent asks: …"), so a question arriving at this cap is cut a second
// time by the length of that prefix. Raising the constant to make the two cuts
// agree cannot work — it only makes the second one longer.
const MAX_QUESTION_DETAIL_CHARS = 400;

// The tool allows 1-4 questions and only the first is surfaced, mirroring the
// chat backend's read of the identical tool_input. A question with no text of
// its own still names its block through the header the dialog shows above it.
function askedQuestion(input: ClaudePayload): string {
  const asked = input.tool_input?.questions?.[0];
  return (asked?.question ?? asked?.header ?? "").trim().slice(0, MAX_QUESTION_DETAIL_CHARS);
}

// The permission Notification is the ONLY place the CLI says which tool it is
// blocked on, and it says it in a sentence: the hook payload for that event is
// `{message, title, notification_type}` and carries no `tool_name` at all.
// Verified template: `Claude needs your permission to use ${toolName}` — matched
// on the suffix so the product name is free to change.
//
// This is what lets the host tell "the AskUserQuestion we already announced" from
// "a Bash call that needs approval" while both are outstanding on one slot; a
// suppression keyed on the slot alone silences the second. A miss returns
// undefined, which the host reads as "cannot say which prompt this is about".
// A terminal session always misses (issue #258): the TUI sends the bare "Claude
// needs your permission". So the host lets an open question absorb ONE unnamed
// notification shortly after it opened, and forwards every other one.
const PERMISSION_PROMPT_TOOL = /needs your permission to use (\S+)/;

function permissionPromptTool(message: string | null | undefined): string | undefined {
  return message?.match(PERMISSION_PROMPT_TOOL)?.[1];
}

export async function toPosts(
  invocation: HookInvocation,
  { port, terminalId, readStdin }: HookPostCtx,
): Promise<HookPost[]> {
  const posts: Array<HookPost | null> = [];
  const input = parseOrEmpty(ClaudePayloadSchema, await readStdin());
  if (!input) return [];
  if (invocation.event === "session-start" || invocation.event === "stop") {
    posts.push(
      titlePost(port, terminalId, input.session_id, "claude", {
        // Omitted when absent, never "": setAgentSession falls back to the path
        // it already holds only for a NULLISH one, so an empty string overwrites
        // it — and this post repeats for the life of the session, so a single
        // report without a path would cost the handler's judge and the resume
        // preflight the real one.
        ...(input.transcript_path ? { transcriptPath: input.transcript_path } : {}),
      }),
    );
  }
  if (invocation.event === "user-prompt") {
    // A fresh turn began — reset control-plane work status to "working" so a
    // re-prompt of an existing session (or one resumed after a granted
    // permission) stops showing the previous turn's done/attention. No
    // notification: this is state, not a user-facing alert.
    posts.push({
      port,
      path: "/turn-start",
      body: { ...(terminalId ? { terminalId } : {}) },
    });
    // Name the session from the prompt the user just submitted. This is the
    // whole reason Claude's naming does not wait for the turn to end, and it is
    // Claude-only because no other agent exposes a pre-turn hook — the rest
    // reach the same code from their turn-END post, minutes later on a real
    // task. The bridge treats `prompt` as "name this now", so it must not ride
    // any other event.
    posts.push(
      titlePost(port, terminalId, input.session_id, "claude", {
        ...(namesTheSession(input.prompt) ? { prompt: input.prompt } : {}),
        ...(input.transcript_path ? { transcriptPath: input.transcript_path } : {}),
      }),
    );
  }
  if (invocation.event === "tool-done") {
    // Every tool completion, not just the one that ends the turn: a sibling
    // call finishing while the turn is otherwise idle (a background Task,
    // a slow Bash) is itself evidence the agent is still working, and this is
    // the only signal that re-asserts it between UserPromptSubmit and Stop.
    posts.push({
      port,
      path: "/turn-activity",
      body: { ...(terminalId ? { terminalId } : {}) },
    });
  }
  if (invocation.event === "tool-failed") {
    // A failed tool call is still activity. An interrupt never reaches here:
    // 2.1.337 reports it through "interrupt" below, and an older CLI reports it
    // nowhere, so it is confirmed against the transcript instead (see
    // AgentSpec.transcriptInterrupt).
    posts.push({
      port,
      path: "/turn-activity",
      body: { ...(terminalId ? { terminalId } : {}) },
    });
  }
  if (invocation.event === "stop") {
    posts.push({
      port,
      path: "/notify",
      body: {
        type: "task_complete",
        agent: "claude",
        ...(terminalId ? { terminalId } : {}),
        ...(input.transcript_path ? { transcriptPath: input.transcript_path } : {}),
      },
    });
    if (terminalId) {
      posts.push({
        port,
        path: "/handler-event",
        body: {
          terminalId,
          agent: "claude",
          event: "turn_end",
          transcriptPath: input.transcript_path ?? "",
          sessionId: input.session_id ?? "",
        },
      });
    }
  }
  if (invocation.event === "stop-failure" && terminalId) {
    const errorClass = input.error || "unknown";
    const event = claudeStopFailureEvent(errorClass);
    posts.push({
      port,
      path: "/handler-event",
      body: {
        terminalId,
        agent: "claude",
        event,
        transcriptPath: input.transcript_path ?? "",
        sessionId: input.session_id ?? "",
        errorClass,
      },
    });
    // StopFailure fires INSTEAD of Stop, so nothing else ever answers the
    // "working" that UserPromptSubmit set — the session would read as actively
    // working while the agent sits dead at its prompt, whatever the error
    // class. The hook always reports; whether a phone also hears about it is
    // the dispatcher's call — push-dispatcher.ts suppresses this push on a
    // slot the Handler is armed on, so a park, wrap-up or escalation the
    // Handler already announced does not double as a second alert.
    posts.push({
      port,
      path: "/notify",
      body: {
        type: "error",
        ...(terminalId ? { terminalId } : {}),
        ...(input.message ? { message: input.message } : {}),
      },
    });
  }
  // Both halves of the question pair need a slot: an escalation nobody can
  // route to a session is not supervision, it is a stuck row.
  if (invocation.event === "question" && terminalId) {
    const detail = askedQuestion(input);
    posts.push({
      port,
      path: "/handler-event",
      body: {
        terminalId,
        agent: "claude",
        event: "question",
        detail,
        // Omitted when absent, never "": the id is what a later report retires
        // this row BY, and the host reads an id-less retraction as "every prompt
        // on this session is gone". Mint and retirement have to spell "no id"
        // the same way or one tool call's completion takes an unrelated row
        // with it.
        ...(input.tool_use_id ? { promptId: input.tool_use_id } : {}),
        // What the host matches the CLI's later permission Notification against,
        // so a DIFFERENT tool blocking on the same slot is still announced. The
        // matcher above is what makes this a fact rather than a guess.
        promptTool: ASK_QUESTION_TOOL,
        transcriptPath: input.transcript_path ?? "",
        sessionId: input.session_id ?? "",
      },
    });
    // Posted whether or not Handler is armed: it is what puts the slot on
    // "needs you" and what says WHAT was asked, and the notification it
    // pre-empts could only say the "Permission needed" every tool call gets.
    // Whether it is also PUSHED is the host's call — an armed session already
    // gets the escalation's push, carrying this same sentence.
    posts.push({
      port,
      path: "/notify",
      body: {
        type: "question",
        terminalId,
        ...(detail ? { message: detail } : {}),
      },
    });
  }
  if (invocation.event === "interrupt" && terminalId) {
    // No /notify: whoever interrupted the turn is already present. Every
    // source and reason means the same thing — the CLI's own schema calls them
    // "what ended the turn" — so none is modelled.
    posts.push({
      port,
      path: "/handler-event",
      body: {
        terminalId,
        agent: "claude",
        event: "turn_interrupted",
        transcriptPath: input.transcript_path ?? "",
        sessionId: input.session_id ?? "",
      },
    });
  }
  if (invocation.event === "question-answered" && terminalId) {
    // No /notify: a question that is over is not an alert. This exists to retire
    // the escalation the PreToolUse raised, by the id Claude gave that one tool
    // call, which both completion hooks report.
    posts.push({
      port,
      path: "/handler-event",
      body: {
        terminalId,
        agent: "claude",
        event: "prompt_answered",
        // Same spelling the `question` above mints with, for the same reason.
        ...(input.tool_use_id ? { promptId: input.tool_use_id } : {}),
        transcriptPath: input.transcript_path ?? "",
        sessionId: input.session_id ?? "",
      },
    });
  }
  if (invocation.event === "notification") {
    // A present `notification_type` is the CLI naming the event; only some of
    // those names are THIS session's own turn stalling on the user, and words
    // in `message` cannot recover that distinction (a background agent's own
    // completion reads as "<label> finished", not visibly different in shape
    // from a real block). A type outside the allow-list is silence, not a
    // guess. AskUserQuestion wears the permission prompt's clothes here too;
    // its producer above has already reported it, and the host drops this
    // second announcement against that report.
    //
    // The message-text fallback survives ONLY for a payload with no
    // `notification_type` at all — an installed CLI old enough to predate the
    // field, for which the words are the only signal there is.
    const notificationType = input.notification_type;
    const isWaitingNudge = notificationType == null
      ? !!input.message && /waiting/i.test(input.message)
      : notificationType === "idle_prompt" ? true
      : notificationType === "permission_prompt"
        || notificationType === "elicitation_dialog"
        || notificationType === "elicitation_url_dialog" ? false
      : undefined;
    if (isWaitingNudge !== undefined) {
      // Only a block names a tool; the idle nudge is about the session, not
      // about any one call, so asking it for one could only produce a false
      // match.
      const promptTool = isWaitingNudge ? undefined : permissionPromptTool(input.message);
      if (terminalId) {
        posts.push({
          port,
          path: "/handler-event",
          body: {
            terminalId,
            // Still "awaiting_input" for a live permission prompt, not
            // "permission_request": the payload carries no tool_use_id, so an
            // escalation raised from it would have no deterministic retirement
            // signal — the very trap the question hooks exist to avoid.
            agent: "claude",
            event: "awaiting_input",
            transcriptPath: input.transcript_path ?? "",
            sessionId: input.session_id ?? "",
            // The same reading the /notify below branches on, carried so the host's
            // stale-nudge drop cannot classify as an idle nudge the very invocation
            // it is about to record as a live block: this POST is decided before
            // that one has folded into the reduction it reads.
            idleNudge: isWaitingNudge,
            // Carried on both posts of this invocation because the two routes ask
            // the host the same question and must not be answered differently —
            // and this body has no `message` of its own to re-read the tool from.
            ...(promptTool ? { promptTool } : {}),
          },
        });
      }
      posts.push({
        port,
        path: "/notify",
        body: {
          type: isWaitingNudge ? "awaiting_input" : "permission_request",
          ...(terminalId ? { terminalId } : {}),
          ...(input.message ? { message: input.message } : {}),
          ...(promptTool ? { promptTool } : {}),
          ...(input.permission_mode ? { permissionMode: input.permission_mode } : {}),
        },
      });
    }
  }

  return compact(posts);
}
