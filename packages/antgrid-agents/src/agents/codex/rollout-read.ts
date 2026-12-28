// bridge/src/agents/codex/rollout-read.ts
import { Database } from "bun:sqlite";
import { existsSync, readdirSync } from "node:fs";
import { readdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { readTailUntil } from "../../transcript-tail";
import { openMaybeZstd, type RolloutSource } from "../handoff";
import { codexHomeDir } from "./home";
import { MAX_LINEAGE_DEPTH, baseSegment, rolloutKey } from "./rollout-locate";
import { stateDbVersion } from "./title";

// codex wraps typed input in a contextual template; everything before this
// marker is injected scaffolding, not the user's words (codex-rs protocol.rs
// USER_MESSAGE_BEGIN — codex's own extractors strip it the same way).
const USER_MESSAGE_BEGIN = "## My request for Codex:";

// Resolved rollout paths, keyed by (home, threadId) so test fixtures with
// reused thread ids never cross homes. A live rollout never moves (archiving
// and .zst compression only touch cold sessions), so a hit needs only an
// existence re-check. Misses are deliberately not cached: codex defers file
// creation for new threads, so a miss may become a hit on the next call.
const resolvedPaths = new Map<string, string>();
const RESOLVED_CACHE_CAP = 200;

const ZST = ".zst";

async function entriesDesc(path: string): Promise<string[]> {
  try {
    return (await readdir(path)).sort((a, b) => b.localeCompare(a));
  } catch {
    return [];
  }
}

/**
 * The thread's current rollout as Codex itself records it. A rolled-back thread
 * continues in a new rollout-<ts>-<threadId>_<rolloutId>.jsonl while its old
 * file stays on disk as the history base, so a filename match — and above all
 * a cached one — can name a file Codex no longer appends to.
 */
function rolloutPathFromStateDb(threadId: string, home: string): string | undefined {
  let db: Database | null = null;
  try {
    const newest = readdirSync(home)
      .filter((f) => stateDbVersion(f) >= 0)
      .sort((a, b) => stateDbVersion(b) - stateDbVersion(a))[0];
    if (!newest) return undefined;
    db = new Database(join(home, newest), { readonly: true });
    // Synchronous on the bridge's loop: never wait on codex's write lock.
    db.exec("PRAGMA busy_timeout = 0");
    const row = db.query("SELECT rollout_path FROM threads WHERE id = ?").get(threadId) as { rollout_path?: string | null } | null;
    const path = row?.rollout_path?.trim();
    if (!path) return undefined;
    if (existsSync(path)) return path;
    // Codex compresses a rollout idle for about a week to <path>.zst and leaves
    // the row naming the .jsonl it replaced.
    const compressed = `${path}${ZST}`;
    return existsSync(compressed) ? compressed : undefined;
  } catch {
    return undefined;
  } finally {
    db?.close();
  }
}

/**
 * Rollout file for a thread: the path codex's state DB records, else a scan of
 * sessions/<YYYY>/<MM>/<DD>/rollout-<ts>-<threadId>[_<rolloutId>].jsonl, newest
 * date dirs and names first (zero-padded, so lexicographic desc is chronological
 * desc). Either may be a compressed .jsonl.zst: a fork or handoff of a session
 * idle for a week reads one. archived_sessions/ is deliberately not searched.
 * Never throws.
 */
export async function findCodexRolloutPath(threadId: string, codexHome?: string): Promise<string | undefined> {
  const home = codexHome ?? codexHomeDir();
  const recorded = rolloutPathFromStateDb(threadId, home);
  if (recorded) return recorded;
  const cacheKey = `${home}\0${threadId}`;
  const cached = resolvedPaths.get(cacheKey);
  if (cached && existsSync(cached)) return cached;
  const sessions = join(home, "sessions");
  const exact = `-${threadId}.jsonl`;
  const revision = `-${threadId}_`;
  const isRollout = (f: string) => f.endsWith(exact) || (f.includes(revision) && f.endsWith(".jsonl"));
  for (const y of await entriesDesc(sessions)) {
    for (const m of await entriesDesc(join(sessions, y))) {
      for (const d of await entriesDesc(join(sessions, y, m))) {
        for (const f of await entriesDesc(join(sessions, y, m, d))) {
          if (f.endsWith(ZST) && isRollout(f.slice(0, -ZST.length))) {
            // Sorts ahead of a plain sibling, which only a resume rewrites and
            // which is then the live file. Not cached: the resume can follow.
            const plain = join(sessions, y, m, d, f.slice(0, -ZST.length));
            return existsSync(plain) ? plain : join(sessions, y, m, d, f);
          }
          if (isRollout(f)) {
            const path = join(sessions, y, m, d, f);
            if (resolvedPaths.size >= RESOLVED_CACHE_CAP) {
              resolvedPaths.delete(resolvedPaths.keys().next().value!);
            }
            resolvedPaths.set(cacheKey, path);
            return path;
          }
        }
      }
    }
  }
  return undefined;
}

/**
 * Last n conversation texts from a codex rollout, chronological. Reads only
 * event_msg lines: they carry what was actually typed and said, while their
 * response_item twins duplicate the text plus injected context
 * (<environment_context>, AGENTS.md dumps) as fake user turns — taking one side
 * is also what prevents double-counting. Paginated rollouts (codex 0.16x, and
 * every older file its migration rewrote) record messages as item_completed
 * UserMessage/AgentMessage items; legacy rollouts as user_message/agent_message.
 * Unknown line types (codex writes variants newer than any reader, e.g.
 * world_state) and torn lines are skipped, matching codex's own tolerant
 * loader. A forked or rolled-back thread's file starts at the fork point, so
 * the messages before it are read from the rollouts it continues. Never throws.
 */
export async function readLastCodexMessages(path: string, n: number, codexHome?: string): Promise<string[]> {
  if (n <= 0) return []; // slice(-0) === slice(0) — the whole array, not none
  const own = await readOwnMessages(path, n);
  if (own.compacted || !own.continues || own.msgs.length >= n) return own.msgs.slice(-n);
  return [...await readBaseMessages(path, n - own.msgs.length, codexHome ?? codexHomeDir()), ...own.msgs].slice(-n);
}

interface Conversation {
  msgs: string[];
  /** A compaction checkpoint was read, so anything older left the context. */
  compacted: boolean;
  /** The first record was read and names a base. Without it the read may have
   * stopped short, and the base's messages would follow a silent gap. */
  continues: boolean;
}

async function readOwnMessages(path: string, n: number): Promise<Conversation> {
  if (path.endsWith(ZST)) {
    // A zstd frame has no tail to seek to, and a cold rollout no longer grows.
    try {
      return conversationIn(new TextDecoder().decode(await Bun.zstdDecompress(await readFile(path))));
    } catch {
      return { msgs: [], compacted: false, continues: false };
    }
  }
  // Widened until it HAS n — same bound, same reason, as the Claude reader. A
  // rollout interleaves its conversation with response_item twins and tool
  // traffic this drops, so the share of a byte window that survives to here is
  // small and varies by session.
  let compacted = false;
  let continues = false;
  const parse = (raw: string) => {
    const read = conversationIn(raw);
    compacted ||= read.compacted;
    continues ||= read.continues;
    return read.msgs;
  };
  const msgs = await readTailUntil(path, n, parse, { keepOversized: readsLine });
  return { msgs, compacted, continues };
}

// Finding a base scans the store and reading one streams it from its start.
const BASE_READ_TIMEOUT_MS = 5_000;

/** The last messages before `leafPath` begins. A base that is missing or
 * unreadable ends the walk with what the nearer ones gave. */
async function readBaseMessages(leafPath: string, n: number, home: string): Promise<string[]> {
  let msgs: string[] = [];
  try {
    const signal = AbortSignal.timeout(BASE_READ_TIMEOUT_MS);
    let source = await openMaybeZstd(leafPath);
    const visited = new Set<string>();
    while (source && msgs.length < n && visited.size < MAX_LINEAGE_DEPTH) {
      visited.add(rolloutKey(source));
      const base = await baseSegment(source, visited, { home, signal });
      if (!base) break;
      const read = await readPrefix(base.source, base.end, signal);
      msgs = [...read.msgs, ...msgs];
      if (read.compacted) break;
      source = base.source;
    }
  } catch {
    // The thread's own messages are still worth returning.
  }
  return msgs;
}

/** The conversation in the first `end` bytes of a rollout. What follows them
 * was rolled back, or belongs to the thread this one was forked from. */
async function readPrefix(source: RolloutSource, end: number, signal: AbortSignal): Promise<Conversation> {
  const kept: string[] = [];
  let pending: Uint8Array[] = [];
  let left = end;
  for await (const chunk of source.open()) {
    signal.throwIfAborted();
    const bytes = Buffer.from(chunk.buffer, chunk.byteOffset, Math.min(chunk.byteLength, left));
    left -= bytes.length;
    let start = 0;
    for (let nl = bytes.indexOf(0x0a); nl >= 0; nl = bytes.indexOf(0x0a, start)) {
      const line = Buffer.concat([...pending, bytes.subarray(start, nl)]);
      if (readsLine(line.toString("utf8", 0, LINE_HEAD_BYTES))) kept.push(line.toString("utf8"));
      pending = [];
      start = nl + 1;
    }
    // Copied: the source may reuse its chunk once the loop moves on.
    if (start < bytes.length) pending.push(Uint8Array.from(bytes.subarray(start)));
    if (left <= 0) break;
  }
  return conversationIn(kept.join("\n"));
}

// The first "type" in a rollout line is its own; only timestamp and ordinal
// come before it. A compaction checkpoint carries the history it replaces, so
// it can be oversized and must still be read to reset the list. An event_msg is
// claimed only when it can be a message: paginated rollouts also carry tool
// output (MCP screenshots, command output) as item_completed events, and
// claiming those would let them fill the windows again. A head too short to
// name the payload or item is claimed rather than risk dropping a message.
const LINE_HEAD_BYTES = 1024;
const LINE_TYPE = /"type":"([a-z_]+)"/;
const PAYLOAD_TYPE = /"payload":\{"type":"([a-z_]+)"/;
const ITEM_TYPE = /"item":\{"type":"([A-Za-z]+)"/;
const readsLine = (head: string) => {
  const type = LINE_TYPE.exec(head)?.[1];
  if (type === "compacted" || type === "session_meta") return true;
  if (type !== "event_msg") return false;
  const payload = PAYLOAD_TYPE.exec(head)?.[1];
  if (payload === undefined || payload === "user_message" || payload === "agent_message") return true;
  if (payload !== "item_completed") return false;
  const item = ITEM_TYPE.exec(head)?.[1];
  return item === undefined || item === "UserMessage" || item === "AgentMessage";
};

function conversationIn(raw: string): Conversation {
  let out: string[] = [];
  let compacted = false;
  let continues = false;
  for (const line of raw.split("\n")) {
    if (!line.trim()) continue;
    let obj: any;
    try { obj = JSON.parse(line); } catch { continue; }
    if (obj?.type === "compacted") {
      // History before a compaction left the model's context; what the
      // checkpoint carries forward is the surviving base.
      out = compactedBase(obj.payload);
      compacted = true;
      continue;
    }
    if (obj?.type === "session_meta" && obj.payload?.history_base) continues = true;
    if (obj?.type !== "event_msg") continue;
    const p = obj.payload;
    if (p?.type === "item_completed") {
      const item = p.item;
      if (item?.type === "UserMessage") {
        const text = withoutRequestWrapper(itemText(item));
        if (text) out.push(text);
      } else if (item?.type === "AgentMessage") {
        const text = itemText(item).trim();
        if (text) out.push(text);
      }
    } else if (p?.type === "user_message" && typeof p.message === "string") {
      const text = withoutRequestWrapper(p.message);
      if (text) out.push(text);
    } else if (p?.type === "agent_message" && typeof p.message === "string") {
      const text = p.message.trim();
      if (text) out.push(text);
    }
  }
  return { msgs: out, compacted, continues };
}

/** The turns a compaction checkpoint keeps verbatim in retained_context, user
 * and assistant lists apart, so `order` (the thread-wide sequence) restores
 * the interleaving. */
export function retainedTurns(payload: any): { role: "user" | "assistant"; text: string }[] {
  const retained = payload?.retained_context;
  const entries = (list: unknown, role: "user" | "assistant") =>
    (Array.isArray(list) ? list : [])
      .filter((m: any) => typeof m?.text === "string" && typeof m?.order === "number")
      .map((m: any) => ({ order: m.order as number, role, text: role === "user" ? withoutRequestWrapper(m.text) : m.text.trim() }));
  return [...entries(retained?.user_messages, "user"), ...entries(retained?.assistant_messages, "assistant")]
    .sort((a, b) => a.order - b.order)
    .filter((e) => e.text)
    .map(({ role, text }) => ({ role, text }));
}

// Injected user-role messages (AGENTS.md dumps, environment context, plugin
// lists) are not something the user said.
const INJECTED_USER_TEXT = /^\s*(?:<|# AGENTS)/;
export const isInjectedUserText = (text: string) => INJECTED_USER_TEXT.test(text);

/** The user's own messages from a checkpoint's replacement_history, the only
 * plaintext an older checkpoint (empty `message`, no retained turns) keeps:
 * its summary item is encrypted and its agent_message entries are traffic
 * between sub-agents, not replies to the user. */
export function replacementUserTexts(payload: any): string[] {
  if (!Array.isArray(payload?.replacement_history)) return [];
  const texts: string[] = [];
  for (const entry of payload.replacement_history) {
    if (entry?.type !== "message" || entry.role !== "user" || !Array.isArray(entry.content)) continue;
    const raw = entry.content.map((part: any) => (typeof part?.text === "string" ? part.text : "")).join("");
    if (isInjectedUserText(raw)) continue;
    const text = withoutRequestWrapper(raw);
    if (text) texts.push(text);
  }
  return texts;
}

// Legacy checkpoints carry a summary in `message`. Later ones leave it empty
// and keep the recent turns in retained_context (codex 0.162 and later at
// least); those in between keep only the user's messages, in
// replacement_history.
function compactedBase(payload: any): string[] {
  const summary = typeof payload?.message === "string" ? payload.message.trim() : "";
  if (summary) return [summary];
  const turns = retainedTurns(payload);
  if (turns.length > 0) return turns.map((turn) => turn.text);
  return replacementUserTexts(payload);
}

export function withoutRequestWrapper(message: string): string {
  const idx = message.indexOf(USER_MESSAGE_BEGIN);
  return (idx >= 0 ? message.slice(idx + USER_MESSAGE_BEGIN.length) : message).trim();
}

// A long user message arrives split across several text parts, each carrying
// its own line breaks, so the parts are joined with nothing between them.
// UserMessage spells the part type "text", AgentMessage "Text"; images
// (local_image) carry no text and are dropped.
function itemText(item: any): string {
  if (!Array.isArray(item?.content)) return "";
  return item.content
    .filter((part: any) => typeof part?.text === "string" && String(part.type).toLowerCase() === "text")
    .map((part: any) => part.text)
    .join("");
}
