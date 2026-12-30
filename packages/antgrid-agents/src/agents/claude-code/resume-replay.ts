import { createMessage, type AbMessage } from "../../protocol";
import { clipStrings } from "../../structured/tool-display";
import { addUsage, claudeToolDisplay, mapAssistantContent, mapToolKind, mapUsage, type ClaudeUsageTotals } from "./mapping";

// Claude Code stamps each transcript entry with an ISO-8601 `timestamp`. Carry
// it onto the emitted frame's envelope (overriding createMessage's Date.now())
// so a resumed message shows its ORIGINAL time, not the replay moment — same
// contract codex-resume-replay honors. Live/in-memory entries that carry a
// timestamp (see the driver's pushHistory) get it too; anything without one
// degrades to current behavior.
function parseTs(v: unknown): number | undefined {
  if (typeof v !== "string") return undefined;
  const ms = Date.parse(v);
  return Number.isFinite(ms) ? ms : undefined;
}

function stamped(m: AbMessage, at: number | undefined): AbMessage {
  if (at !== undefined) m.timestamp = at;
  return m;
}

interface ReplayTurn {
  turnId: string;
  items: AbMessage[];
  firstTs?: number;
  lastTs?: number;
  /** Sum of the turn's distinct API responses, the figure the live result frame reports for the turn. */
  usage?: ClaudeUsageTotals;
  /** The turn's last visible assistant message, where the app shows the turn's usage. */
  lastTextItemId?: string;
  lastTextTs?: number;
}

// Is this entry a user prompt, and what does it render as? Claude writes a
// prompt either as a plain string or as content blocks (attachments, images) —
// both start an exchange, so both must be recognized here or the turn boundary
// is missed and the answer folds into the previous turn. A tool_result rides on
// a type:"user" entry too, but it's the agent's own tool output echoed back, not
// a prompt; the replay reads it only for its error flag. `text` may be empty (an
// image-only prompt, or a turn Claude started itself): the turn still opens,
// there's just nothing to render.
function userPrompt(h: any): { text: string } | undefined {
  if (h?.type !== "user") return undefined;
  const c = h?.message?.content;
  if (typeof c === "string") return { text: c };
  if (!Array.isArray(c)) return undefined;
  if (c.some((b: any) => b?.type === "tool_result")) return undefined;
  let text = "";
  for (const b of c) if (b?.type === "text" && typeof b.text === "string") text += b.text;
  return { text };
}

// Replay history as one turn PER USER PROMPT. Claude's transcript carries no
// turn ids of its own (unlike codex, which replays per real turn), so the
// prompt boundary is what we have to synthesize from. Not one turn for the whole
// conversation: the app folds a settled turn down to its prompt plus trailing
// answer (deriveRows), so a single all-history turn hid every assistant message
// and tool call behind one fold row. User-visible history only; a tool_result
// contributes just its error status, never its output. Best-effort — unknown shapes are skipped.
export function claudeResumeReplay(sessionId: string, history: any[], cwd?: string): AbMessage[] {
  const erroredToolUses = new Set<string>();
  for (const h of Array.isArray(history) ? history : []) {
    const c = h?.type === "user" ? h?.message?.content : undefined;
    if (!Array.isArray(c)) continue;
    for (const b of c) {
      if (b?.type === "tool_result" && b.is_error === true && b.tool_use_id != null) erroredToolUses.add(String(b.tool_use_id));
    }
  }
  const turns: ReplayTurn[] = [];
  let current: ReplayTurn | null = null;
  // A prompt always starts a turn; anything before the first prompt (or after a
  // shape we skipped) lands in a leading turn rather than being dropped.
  const openTurn = (): ReplayTurn => {
    current = { turnId: `resumed:${turns.length}`, items: [] };
    turns.push(current);
    return current;
  };
  const turnFor = (at: number | undefined): ReplayTurn => {
    const t = current ?? openTurn();
    if (at !== undefined) {
      t.firstTs ??= at;
      t.lastTs = at;
    }
    return t;
  };

  // Claude persists one API response as multiple content-block entries that
  // repeat message.id and usage. Count each response once and report the turn's sum,
  // as the live result frame does, so a reconnect shows the number the live turn showed.
  const usageEmitted = new Set<string>();
  for (const h of Array.isArray(history) ? history : []) {
    const at = parseTs(h?.timestamp);
    // The summary a compacted session restarts from is a user entry with no
    // isMeta, but nobody typed it. Live, compaction is a marker inside the turn
    // that ran it (chat-backend's onCompactBoundary), so the replay renders the
    // same marker there instead of opening a turn whose prompt is the summary.
    if (h?.type === "user" && h?.isCompactSummary === true) {
      const t = turnFor(at);
      const itemId = `compaction:${h.uuid ?? t.items.length}`;
      t.items.push(stamped(createMessage("agent:item-added", { sessionId, turnId: t.turnId, itemId,
        item: { itemId, kind: "compaction", summary: "Context compacted" } }), at));
      continue;
    }
    const prompt = userPrompt(h);
    if (prompt) {
      current = null; // close the open turn; this prompt starts the next
      const t = turnFor(at);
      if (prompt.text) {
        const itemId = `umsg:${h.uuid ?? t.items.length}`;
        t.items.push(stamped(createMessage("agent:item-added", { sessionId, turnId: t.turnId, itemId,
          item: { itemId, kind: "message", role: "user", text: prompt.text } }), at));
      }
    } else if (h?.type === "assistant") {
      const { text, toolUses } = mapAssistantContent(h?.message?.content ?? []);
      if (!text && toolUses.length === 0) continue;
      const t = turnFor(at);
      const msgKey = h?.message?.id ?? h?.uuid;
      if (h?.message?.usage && msgKey != null && !usageEmitted.has(String(msgKey))) {
        usageEmitted.add(String(msgKey));
        t.usage ??= { inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0, totalTokens: 0 };
        addUsage(t.usage, mapUsage(h.message.usage));
      }
      if (text) {
        const itemId = `msg:${h.uuid ?? t.items.length}`;
        t.items.push(stamped(createMessage("agent:item-added", { sessionId, turnId: t.turnId, itemId,
          item: { itemId, kind: "message", role: "assistant", text } }), at));
        t.lastTextItemId = itemId;
        t.lastTextTs = at;
      }
      for (const tu of toolUses) {
        const itemId = `tool:${tu.id}`;
        const display = claudeToolDisplay(tu.name, tu.input, cwd);
        t.items.push(stamped(createMessage("agent:item-added", { sessionId, turnId: t.turnId, itemId,
          item: {
            itemId, kind: "tool_call", status: erroredToolUses.has(tu.id) ? "error" : "completed",
            toolKind: mapToolKind(tu.name), title: tu.name,
            // Clipped: a replayed Write would otherwise carry the whole file body.
            ...(tu.input !== undefined ? { rawInput: clipStrings(tu.input) } : {}),
            ...(display ? { display } : {}),
          } }), at));
      }
    }
  }

  const out: AbMessage[] = [];
  for (const t of turns) {
    if (t.items.length === 0) continue; // a prompt whose entries were all skipped
    out.push(stamped(createMessage("agent:turn-start", { sessionId, turnId: t.turnId }), t.firstTs));
    out.push(...t.items);
    // Anchored to an item, not turn-level: a replayed frame without an itemId would overwrite the live session meter.
    if (t.usage && t.lastTextItemId) {
      out.push(stamped(createMessage("agent:usage", {
        sessionId, turnId: t.turnId, itemId: t.lastTextItemId,
        // History does not expose a reconstructible cumulative total.
        total: {},
        last: t.usage,
      }), t.lastTextTs));
    }
    out.push(stamped(createMessage("agent:turn-end", { sessionId, turnId: t.turnId, stopReason: "end_turn" }), t.lastTs));
  }
  return out;
}

/** Give the replay's in-flight turn the live turn's identity.
 *
 *  A snapshot read mid-turn ends in the turn still streaming, under a synthetic
 *  `resumed:N` id, closed by a turn-end it has not had, and with its prompt as
 *  `umsg:` where the live stream sent `user:<turnId>`. A client holding the live
 *  turn would render it twice, the copy marked finished. Relabelled, the replay
 *  turn IS the live one: same ids, still open. Adopted only when its prompt is
 *  the live prompt — the prompt may not be on disk yet, and the last replay
 *  turn is then a finished one that must keep its turn-end. Text alone cannot
 *  tell a repeated prompt ("continue") from the live one, so `at`, when given,
 *  also requires the prompt to have been written no earlier than it was sent. */
export function adoptLiveTurn(frames: AbMessage[], live: { turnId: string; prompt: string; at?: number }): AbMessage[] {
  const { lastStart, tail, prompt } = lastReplayTurn(frames);
  if (lastStart < 0) return frames;
  if (prompt?.item.text !== live.prompt) return frames;
  if (live.at !== undefined && prompt.timestamp < live.at) return frames;
  const userItemId = `user:${live.turnId}`;
  const adopted: AbMessage[] = [];
  for (const f of tail) {
    if (f.type === "agent:turn-end") continue;
    const m = { ...f, turnId: live.turnId } as AbMessage & { itemId?: string; item?: Record<string, unknown> };
    if (f === (prompt as unknown as AbMessage)) {
      m.itemId = userItemId;
      m.item = { ...m.item, itemId: userItemId };
    }
    adopted.push(m);
  }
  return [...frames.slice(0, lastStart), ...adopted];
}

/** [adoptLiveTurn] for a turn Claude started itself, which has no prompt to
 *  match. An item the live stream already sent identifies it instead: both
 *  sides name messages and tool calls by Claude's own ids. */
export function adoptSelfStartedTurn(frames: AbMessage[], turnId: string, sent: (itemId: string) => boolean): AbMessage[] {
  const { lastStart, tail, prompt } = lastReplayTurn(frames);
  if (lastStart < 0 || prompt) return frames;
  if (!tail.some((f) => f.type === "agent:item-added" && sent(f.itemId))) return frames;
  return [
    ...frames.slice(0, lastStart),
    ...tail.filter((f) => f.type !== "agent:turn-end").map((f) => ({ ...f, turnId }) as AbMessage),
  ];
}

/** Give each finished turn that launched work still running its live id back.
 *  That work keeps sending frames under the live id, and a client that knows the
 *  turn only as `resumed:N` would open a second turn for them that nothing ends.
 *  [launches] maps a launching tool item to the turn it ran in. */
export function keepLaunchTurnIds(frames: AbMessage[], launches: ReadonlyMap<string, string>): AbMessage[] {
  const liveIds = new Map<string, string>();
  for (const f of frames) {
    if (f.type !== "agent:item-added") continue;
    const live = launches.get(f.itemId);
    if (live !== undefined) liveIds.set(f.turnId, live);
  }
  if (liveIds.size === 0) return frames;
  return frames.map((f) => {
    const live = liveIds.get((f as { turnId?: string }).turnId ?? "");
    return live === undefined ? f : ({ ...f, turnId: live } as AbMessage);
  });
}

type PromptFrame = { itemId: string; timestamp: number; item: { text?: string } };

function lastReplayTurn(frames: AbMessage[]): { lastStart: number; tail: AbMessage[]; prompt?: PromptFrame } {
  const lastStart = frames.findLastIndex((f) => f.type === "agent:turn-start");
  const tail = lastStart < 0 ? [] : frames.slice(lastStart);
  const prompt = tail.find((f) => {
    const item = (f as { item?: { role?: string } }).item;
    return f.type === "agent:item-added" && item?.role === "user";
  }) as PromptFrame | undefined;
  return { lastStart, tail, ...(prompt ? { prompt } : {}) };
}
