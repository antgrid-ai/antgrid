import { Database } from "bun:sqlite";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ResolvedTitle } from "../types";
import { firstMessage, manualTitle, readOrNull } from "../title-read";

/**
 * Antigravity transcript title: first `type:"USER_INPUT"` line's `content`,
 * stripped of the `<USER_REQUEST>...</USER_REQUEST>` wrapper (and any appended
 * `<ADDITIONAL_METADATA>`/`<USER_SETTINGS_CHANGE>` blocks) it's wrapped in.
 * Falls back to the raw content for any shape that doesn't match — the wrapper
 * format is observed, not documented. Resolved bridge-side rather than in the
 * hook script itself: the hook runs under bare `node`, which has no reliable
 * sqlite reader. agy's global conversation_summaries.db IS populated for CLI
 * sessions, but its `title` is agy's own generated name (or the user's F2
 * rename — see readAntigravitySummaries) and its `preview` is either that
 * generated name or the raw prompt, so it is no substitute for the opening
 * message. transcriptPath — handed to us directly on every hook payload — is
 * the source. See assets/antigravity/post-title.js and ./hooks.ts.
 */
function extractAntigravityTitle(content: unknown): string | null {
  if (typeof content !== "string") return null;
  const m = /<USER_REQUEST>\s*([\s\S]*?)\s*<\/USER_REQUEST>/.exec(content);
  const text = (m ? m[1] : content).trim();
  return text || null;
}

/** Absolute path to agy's CLI home (`~/.gemini/antigravity-cli`), where the
 *  global command `history.jsonl`, `conversation_summaries.db` and the
 *  per-conversation `brain/<id>` dirs live. A user-chosen title reaches one of
 *  the two stores depending on how it was set: `/rename` is logged to
 *  history.jsonl, a rename from the `/resume` picker (F2) only rewrites the
 *  DB's `title`. */
export function antigravityCliHome(): string {
  return join(homedir(), ".gemini", "antigravity-cli");
}

/** The `<name>` from a `/rename <name>` history entry, or null for a bare
 *  `/rename` (no argument) or a non-rename display string. */
function renameArg(display: unknown): string | null {
  if (typeof display !== "string") return null;
  const m = /^\/rename\s+([\s\S]+)$/.exec(display.trim());
  return m ? m[1].trim() || null : null;
}

/**
 * Latest user-chosen title per conversationId from agy's global command log.
 * Every command agy runs is appended to history.jsonl as
 * `{display, conversationId, type:"slash_command"}`; a `/rename <name>` line is
 * the user's manual title (direct analogue of Claude's `custom-title`). Last
 * matching line wins; a bare `/rename` (no arg) is not a title and does not
 * clear a prior one. Pure (no I/O) so the same parse feeds both the resolver
 * and the live rename watcher.
 */
export function parseAntigravityRenames(raw: string): Map<string, string> {
  const out = new Map<string, string>();
  for (const [cid, { title }] of parseAntigravityRenameEvents(raw)) out.set(cid, title);
  return out;
}

/** {@link parseAntigravityRenames} plus how many `/rename` lines each
 *  conversation has. The watcher keys on the count, not the title alone, so
 *  `/rename a` → F2 `b` → `/rename a` still reports the second `a`. */
export function parseAntigravityRenameEvents(raw: string): Map<string, { title: string; seq: number }> {
  const out = new Map<string, { title: string; seq: number }>();
  for (const line of raw.split("\n")) {
    const t = line.trim();
    if (!t) continue;
    let obj: any;
    try { obj = JSON.parse(t); } catch { continue; }
    if (obj?.type !== "slash_command") continue;
    const cid = obj?.conversationId;
    if (typeof cid !== "string" || !cid) continue;
    const name = renameArg(obj.display);
    if (name) out.set(cid, { title: name, seq: (out.get(cid)?.seq ?? 0) + 1 }); // latest wins
  }
  return out;
}

/** One row of agy's conversation_summaries.db, as far as naming cares. */
export interface AntigravitySummary {
  title: string;
  preview: string;
}

/**
 * Every conversation's `title` and `preview` from agy's global
 * conversation_summaries.db, or null when the DB is absent or unreadable (so a
 * caller can keep what it last saw rather than mistake a failed read for every
 * title vanishing).
 *
 * `title` alone cannot say who named the conversation. agy writes its own
 * generated name there too (current builds put the same string in `preview`;
 * older ones left the raw prompt in `preview`), and a rename from the `/resume`
 * picker (F2) rewrites `title` only. So the two callers each infer a rename
 * from context rather than from the value: the watcher from a named title
 * CHANGING, the resolver from a `/rename` the DB has since moved away from.
 *
 * Opened read-only and never copied: a copy would miss rows still in the -wal.
 */
export function readAntigravitySummaries(antigravityHome: string): Map<string, AntigravitySummary> | null {
  const path = join(antigravityHome, "conversation_summaries.db");
  if (!existsSync(path)) return null;
  let db: Database | null = null;
  try {
    db = new Database(path, { readonly: true });
    // Never wait on agy's own writer; the next change event re-reads.
    db.run("PRAGMA busy_timeout = 0");
    const rows = db
      .query("SELECT conversation_id AS id, title, preview FROM conversation_summaries")
      .all() as Array<{ id: unknown; title: unknown; preview: unknown }>;
    const out = new Map<string, AntigravitySummary>();
    for (const r of rows) {
      if (typeof r.id !== "string" || !r.id) continue;
      out.set(r.id, {
        title: typeof r.title === "string" ? r.title.trim() : "",
        preview: typeof r.preview === "string" ? r.preview.trim() : "",
      });
    }
    return out;
  } catch {
    return null;
  } finally {
    db?.close();
  }
}

/**
 * The F2 rename that superseded `rename` (the conversation's latest `/rename`),
 * or null. A DB title that differs from both the `/rename` and agy's `preview`
 * was set after the `/rename` and was not agy's generated name, so it is the
 * user's later choice.
 */
function laterPickerRename(rename: string, row: AntigravitySummary | undefined): string | null {
  if (!row?.title || row.title === rename || row.title === row.preview) return null;
  return row.title;
}

/** The latest `/rename` title the user set for `conversationId`, or null. Reads
 *  agy's global history.jsonl under `antigravityHome`. Never throws. */
export async function resolveAntigravityRename(
  conversationId: string,
  antigravityHome: string,
): Promise<string | null> {
  const raw = await readOrNull(join(antigravityHome, "history.jsonl"));
  if (raw === null) return null;
  return parseAntigravityRenames(raw).get(conversationId) ?? null;
}

export async function resolveAntigravityTranscriptTitle(transcriptPath: string): Promise<string | null> {
  const raw = await readOrNull(transcriptPath);
  if (raw === null) return null;
  for (const line of raw.split("\n")) {
    const t = line.trim();
    if (!t) continue;
    let obj: any;
    try { obj = JSON.parse(t); } catch { continue; }
    if (obj?.type === "USER_INPUT") {
      const title = extractAntigravityTitle(obj.content);
      if (title) return title;
    }
  }
  return null;
}

/**
 * agy's best available conversation name, in the same precedence order every
 * other resolver uses (manual rename > first message):
 *   1. the user's own name: the latest `/rename` from history.jsonl, or an F2
 *      rename from the `/resume` picker that has since replaced it in
 *      conversation_summaries.db.
 *   2. first user message from the transcript — until our generated name lands.
 *
 * agy's OWN name (the DB's generated `title`/`preview`) is deliberately not
 * reported — see ResolvedTitle. That is why the DB is consulted only when a
 * `/rename` exists: with no `/rename` to compare against, a DB title cannot be
 * told apart from agy's own name, and an F2 rename then reaches the slot through
 * the watcher alone (whose manual rank the per-turn first-message read cannot
 * displace — see TitleRank in the bridge's session-namer.ts).
 *
 * Resolving the rename here (not only in the watcher) keeps a Stop/PreInvocation
 * re-derive from clobbering it back down — including an older `/rename`
 * clobbering a newer F2 rename — and makes it survive resume.
 */
export async function resolveAntigravityTitle(
  conversationId: string,
  antigravityHome: string,
  transcriptPath?: string,
): Promise<ResolvedTitle | null> {
  const rename = await resolveAntigravityRename(conversationId, antigravityHome);
  if (rename) {
    const row = readAntigravitySummaries(antigravityHome)?.get(conversationId);
    return manualTitle(laterPickerRename(rename, row) ?? rename);
  }
  if (!transcriptPath) return null;
  const first = await resolveAntigravityTranscriptTitle(transcriptPath);
  return first ? firstMessage(first) : null;
}
