import { readdir, readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";

// Claude Code persists each session's transcript as a JSONL file at
// <projects root>/<cwd-slug>/<session-id>.jsonl. The Agent SDK exposes no
// transcript-read API (probe-verified), so the driver reads this file directly
// to backfill history on a cold resume — the on-disk entries are already in
// claudeResumeReplay's expected shape ({ type, message, uuid }). See
// chat-backend.ts's getTranscriptSnapshot.

// The slug replaces every non-alphanumeric char in the absolute cwd with "-",
// with NO collapsing of consecutive dashes ("C:\" -> "C--"). Verified against
// the real binary's on-disk layout — keep in lockstep if Claude Code changes it.
export function claudeProjectSlug(cwd: string): string {
  return cwd.replace(/[^a-zA-Z0-9]/g, "-");
}

/** Claude Code cuts a longer slug here and appends a hash of the path. */
export const CLAUDE_SLUG_MAX = 200;

/** Whether a folder of the projects root is the one Claude Code keeps for `slug`. Without case, because one Windows
 *  directory can be spelled in several. */
export function isClaudeProjectFolder(folder: string, slug: string): boolean {
  const cut = (s: string): string => (slug.length > CLAUDE_SLUG_MAX ? s.slice(0, CLAUDE_SLUG_MAX) : s).toLowerCase();
  return cut(folder) === cut(slug);
}

// Bound on replayed entries, mirroring the driver's in-memory HISTORY_MAX_ENTRIES
// so a long-lived session's backfill can't grow unbounded. Keeps the most recent.
const MAX_ENTRIES = 500;

/** CLAUDE_CONFIG_DIR relocates the whole store; ignoring it would miss every session of a user who set it. */
export function resolveClaudeProjectsRoot(seam: string | undefined, env: NodeJS.ProcessEnv = process.env): string {
  if (seam) return seam;
  const configDir = env.CLAUDE_CONFIG_DIR;
  // homedir() resolves to USERPROFILE on Windows, matching buildClaudeEnv's
  // HOME override, so this points at the same ~/.claude the SDK writes to.
  return configDir ? join(configDir, "projects") : join(homedir(), ".claude", "projects");
}

async function tryRead(path: string): Promise<string | null> {
  try {
    return await readFile(path, "utf8");
  } catch {
    return null;
  }
}

// Claude Code records a slash command's echo and its output as ordinary
// string-content user entries — `<command-name>/model</command-name>…` and
// `<local-command-stdout>…`, neither of which carries isMeta (only the
// `<local-command-caveat>` line does). They are CLI plumbing, not the user
// talking, and the live/in-memory path never records them, so drop them here to
// keep disk backfill at parity. A `!` shell escape is logged the same way, as
// `<bash-input>` and `<bash-stdout>`/`<bash-stderr>` entries. Matching requires
// the content be ENTIRELY wrapper elements, so a prompt that merely quotes one
// survives.
const LOCAL_COMMAND_TAG = "command-name|command-message|command-args|command-contents|local-command-stdout|local-command-stderr|bash-input|bash-stdout|bash-stderr";
// Strip-and-check rather than one anchored `(?:<tag>…</tag>)+$` match: repeating
// a group around a lazy inner quantifier backtracks catastrophically on a long
// entry that opens a wrapper but never cleanly closes it.
const LOCAL_COMMAND_ELEMENT = new RegExp(`<(?:${LOCAL_COMMAND_TAG})>[\\s\\S]*?</(?:${LOCAL_COMMAND_TAG})>`, "g");

/** A record Claude Code wrote on someone else's behalf, such as a background
 * task's `<task-notification>`. Records without an origin predate the field
 * and were typed by a person. */
export function isNonHumanOrigin(entry: any): boolean {
  const origin = entry?.origin;
  return typeof origin === "object" && origin !== null && !Array.isArray(origin) && origin.kind !== "human";
}

/** The text of a prompt the user sent while a turn was running.
 * Claude Code records it only as a `queued_command` attachment, with no
 * `type:"user"` record after it, so a reader of user records alone loses the
 * user's mid-turn steering. The same attachment also carries task
 * notifications and peer hand-backs; only a human-origin prompt is the user's.
 * `prompt` is a string, or content parts when the prompt carries an image. */
export function queuedHumanPrompt(entry: any): string | undefined {
  if (entry?.type !== "attachment") return undefined;
  const a = entry.attachment;
  if (a?.type !== "queued_command" || a.commandMode !== "prompt" || a.origin?.kind !== "human") return undefined;
  if (typeof a.prompt === "string") return a.prompt.trim() || undefined;
  if (!Array.isArray(a.prompt)) return undefined;
  let text = "";
  for (const p of a.prompt) if (p?.type === "text" && typeof p.text === "string") text += p.text;
  return text.trim() || undefined;
}

export function isLocalCommandNoise(entry: any): boolean {
  const c = entry?.message?.content;
  if (typeof c !== "string") return false;
  const s = c.trim();
  if (!s.startsWith("<")) return false; // ordinary prompt — cheap reject
  return s.replace(LOCAL_COMMAND_ELEMENT, "").trim() === "";
}

function parseTranscript(raw: string): any[] {
  const out: any[] = [];
  for (const line of raw.split("\n")) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    let entry: any;
    try {
      entry = JSON.parse(trimmed);
    } catch {
      continue; // partial/corrupt line — skip, don't fail the whole read
    }
    // A user entry nobody typed (a finished background task, a subagent's
    // hand-back) opens a turn of its own: one that arrives mid-turn is written
    // as an attachment. Only the boundary is kept, since the live path shows no
    // prompt for it. Ahead of the isMeta drop, which some of them carry.
    if (entry?.type === "user" && entry.isSidechain !== true && isNonHumanOrigin(entry)) {
      out.push({ type: "user", uuid: entry.uuid, timestamp: entry.timestamp, message: { role: "user", content: "" } });
      continue;
    }
    // Subagent (Task) sidechain turns and injected meta turns are not part of
    // the user-visible main thread — the live/in-memory path never records
    // them, so drop them here to keep disk backfill at parity.
    if (entry?.isSidechain === true || entry?.isMeta === true) continue;
    // Replay reads user entries, and the live path showed this prompt as one.
    const queued = queuedHumanPrompt(entry);
    if (queued !== undefined) {
      out.push({ type: "user", uuid: entry.uuid, timestamp: entry.timestamp, message: { role: "user", content: queued } });
      continue;
    }
    if (entry?.type !== "user" && entry?.type !== "assistant") continue;
    if (isLocalCommandNoise(entry)) continue;
    out.push(entry);
  }
  // Cap AFTER filtering so the budget counts real messages, not queue-operation
  // / attachment noise.
  if (out.length > MAX_ENTRIES) out.splice(0, out.length - MAX_ENTRIES);
  return out;
}

// Returns the session's completed-history entries (claudeResumeReplay-shaped),
// or [] if the transcript can't be located/read. `root` is injectable for tests.
export async function readClaudeTranscript(
  cwd: string,
  sessionId: string,
  root: string = resolveClaudeProjectsRoot(undefined),
): Promise<any[]> {
  const primary = join(root, claudeProjectSlug(cwd), `${sessionId}.jsonl`);
  let raw = await tryRead(primary);
  if (raw == null) {
    // Fallback: the session id is a globally-unique UUID, so scan project dirs
    // for it — covers a cwd that differs from the one Claude recorded
    // (symlink/case) or a future slug-algorithm drift.
    let dirs: string[];
    try {
      dirs = await readdir(root);
    } catch {
      return [];
    }
    for (const dir of dirs) {
      raw = await tryRead(join(root, dir, `${sessionId}.jsonl`));
      if (raw != null) break;
    }
  }
  if (raw == null) return [];
  return parseTranscript(raw);
}
