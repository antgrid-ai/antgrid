import {
  MAX_NOTIFICATION_BODY_LEN,
  closingSentences,
  readTailUntil,
  readTranscriptTail,
} from "../../transcript-tail";
import type { TranscriptOpts } from "../types";
import { queuedHumanPrompt } from "./transcript-read";

/** Plain text from a Claude message `content` field (string or parts array). */
export function messageText(content: unknown): string | null {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    return content
      .filter((p): p is { type: string; text: string } => !!p && (p as any).type === "text")
      .map((p) => p.text).join("");
  }
  return null;
}

/**
 * Closing text of the LAST assistant turn, whitespace-collapsed and capped. A
 * turn-end notification answers "does this need me?" and the ask lands at the
 * end of a message, so the body is built from the closing sentence rather than
 * the opening one. Returns null when no assistant turn carries text — a
 * tool-only final turn is not a summary, so the caller falls back to the label.
 * Never throws.
 */
export async function lastAssistantText(
  path: string,
  maxChars: number = MAX_NOTIFICATION_BODY_LEN,
): Promise<string | null> {
  const raw = await readTranscriptTail(path);
  if (!raw) return null;
  let last: string | null = null;
  for (const line of raw.split("\n")) {
    if (!line.trim()) continue;
    let obj: any;
    try { obj = JSON.parse(line); } catch { continue; }
    if (obj?.type !== "assistant") continue;
    const text = messageText(obj?.message?.content);
    const collapsed = text ? text.replace(/\s+/g, " ").trim() : "";
    if (collapsed) last = collapsed;
  }
  if (!last) return null;
  return closingSentences(last, maxChars) || null;
}

// Mirrors ./title.ts's JSONL iteration, but collects a rolling window of the
// last N message texts instead of title-specific fields. Both conversation roles
// are included: the handler needs conversation context, not just the agent's
// turn. Only user/assistant records are conversation — Claude Code also writes
// `api-request-blob` records into the same file, each a `message` carrying a
// request's system prompt, tool list or replayed turns, which would otherwise
// crowd the real messages out of the window. A prompt typed mid-turn is the
// exception: it is written only as an attachment (see queuedHumanPrompt).
function claudeMessagesIn(raw: string): string[] {
  const out: string[] = [];
  for (const line of raw.split("\n")) {
    if (!line.trim()) continue;
    try {
      const obj = JSON.parse(line);
      const queued = queuedHumanPrompt(obj);
      if (queued !== undefined) {
        out.push(queued);
        continue;
      }
      if (obj?.type !== "user" && obj?.type !== "assistant") continue;
      const text = messageText(obj?.message?.content);
      if (text) out.push(text);
    } catch { /* skip malformed line */ }
  }
  return out;
}

export async function readLastClaudeMessages(transcriptPath: string, n: number): Promise<string[]> {
  if (n <= 0) return []; // slice(-0) === slice(0) — the whole array, not none
  // Widened until it HAS n, rather than whatever one fixed byte window happened
  // to hold: a Claude transcript carries its tool results inline, and
  // messageText keeps only `text` parts, so the entries that fill the window are
  // mostly the ones this drops. See TAIL_WINDOW_BYTES for what that cost the
  // handler's judge before it was measured.
  return (await readTailUntil(transcriptPath, n, claudeMessagesIn, { keepOversized: hasTextContent })).slice(-n);
}

// An oversized line is kept when its content is typed text: a string or a text
// part. Claude writes one content block per line, and a tool result opens with
// tool_use_id or tool_result instead. Only the FIRST "content" counts, since a
// tool result nests a string content of its own. An assistant line names its
// own type after the message, past the head, so the content is what tells. A
// queued prompt names its attachment type ahead of the prompt, but its origin
// trails it, so every queued command is claimed and the parser decides.
const hasTextContent = (head: string) => {
  if (head.includes('"attachment":{"type":"queued_command"')) return true;
  const at = head.indexOf('"content":');
  return at >= 0 && /^(?:"|\[\{"type":"text")/.test(head.slice(at + '"content":'.length));
};

// Walks a Claude `message.content` value looking for a text leaf starting
// with [prefix] — either a plain "text" part, or one nested inside a
// "tool_result" part's own content array (a tool call the user interrupted
// mid-run reports it there, not as a top-level text part).
function contentStartsWith(content: unknown, prefix: string): boolean {
  if (typeof content === "string") return content.startsWith(prefix);
  if (!Array.isArray(content)) return false;
  return content.some((part) => {
    if (!part || typeof part !== "object") return false;
    const p = part as { type?: unknown; text?: unknown; content?: unknown };
    if (p.type === "text") return typeof p.text === "string" && p.text.startsWith(prefix);
    if (p.type === "tool_result") return contentStartsWith(p.content, prefix);
    return false;
  });
}

/**
 * Whether one parsed transcript record marks Claude's turn as manually
 * interrupted — the only trace an interrupt leaves on a CLI older than 2.1.337,
 * which added the Interrupt hook. Matches a user entry whose content carries the
 * marker text (`[Request interrupted by user]`, and the `for tool use`
 * variant); an assistant entry or an ordinary user message is never a match.
 */
export function isInterruptRecord(record: unknown): boolean {
  if (!record || typeof record !== "object") return false;
  const r = record as { type?: unknown; message?: { role?: unknown; content?: unknown } };
  if (r.type !== "user" || r.message?.role !== "user") return false;
  return contentStartsWith(r.message.content, "[Request interrupted by user");
}

/** The transcript path is the caller's own input echoed back — claude's hook
 *  posts it, so there is nothing to discover and it is always followable. */
export async function readTranscript(opts: TranscriptOpts): Promise<{ msgs: string[]; transcriptPath?: string }> {
  if (!opts.transcriptPath) return { msgs: [] };
  return {
    msgs: await readLastClaudeMessages(opts.transcriptPath, opts.maxMsgs),
    transcriptPath: opts.transcriptPath,
  };
}
