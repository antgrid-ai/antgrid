// The Lead's read-only look at what its agents did: their chat. It never writes
// the store, so a read can never move a task; what comes back is fenced text
// the Lead may quote but that carries no authority.

import { logger } from "../../logger";
import { fenceClose, fenceOpen } from "../../session-bus/delivery";
import { pageTranscriptFrames } from "../../structured/transcript-pages";
import type { AbMessage } from "../../protocol";
import {
  AGENT_HISTORY_TOOL_TITLE_MAX,
  AGENT_HISTORY_TOTAL_CHARS,
  AGENT_HISTORY_TURNS_DEFAULT,
  AGENT_HISTORY_TURN_CHARS,
  LeadRefusal,
  attachedMessage,
  isHandedOver,
  sharesProjectFolder,
  type LeadStoreState,
  type LeadWorker,
} from "../contracts";
import type { LeadCtx } from "../service";
import { LEAD_INSTRUCTION_HEAD, USER_RELAY_HEAD, renderAgentHistory } from "../templates";
import { givenBack, sessionFolder, sessionTool } from "./hand-over";
import type { Result } from "./tasks";

const log = logger.child({ component: "lead" });

const RULES_MARK = "[Antgrid's rules for agents]";
const RULES_STARTS = ["You are working on one part of a task for the user"];
const RELAY_HEADS = [LEAD_INSTRUCTION_HEAD, USER_RELAY_HEAD];
const NEXT_RELAY = new RegExp(`\\n\\n(?=(?:${RELAY_HEADS.join("|")}) ")`);
const COPY_MARK = "<its copy>";
// A worker in the project folder has no copy to hide the path of; the label says where it really was.
const FOLDER_MARK = "<the project folder>";

interface Item {
  kind: string;
  role?: "assistant" | "user";
  text?: string;
  title?: string;
  status?: string;
  error?: unknown;
}

interface Turn {
  turnId: string | undefined;
  items: Map<string, Item>;
}

/** A replay arrives as one frame holding the rest. */
function flatten(frames: readonly AbMessage[]): AbMessage[] {
  return frames.flatMap((f) => {
    if ((f as { type?: string }).type !== "agent:transcript-replay") return [f];
    const inner = (f as unknown as { frames?: AbMessage[] }).frames;
    return Array.isArray(inner) ? flatten(inner) : [];
  });
}

function turnsOf(frames: readonly AbMessage[]): Turn[] {
  const turns: Turn[] = [];
  let current: Turn | undefined;
  for (const f of frames) {
    const m = f as { type?: string; turnId?: string; itemId?: string; item?: Item };
    if (m.type !== "agent:item-added" && m.type !== "agent:item-updated") continue;
    if (!m.item || typeof m.itemId !== "string") continue;
    const id = typeof m.turnId === "string" && m.turnId.length > 0 ? m.turnId : undefined;
    if (!current || (id !== undefined && id !== current.turnId)) {
      current = { turnId: id, items: new Map() };
      turns.push(current);
    }
    // Later versions of an item replace earlier ones; the first position is kept.
    current.items.set(m.itemId, m.item);
  }
  return turns;
}

/** The lead's own instruction, without the wrapper Antgrid put around it. */
function leadText(text: string): string {
  const open = text.indexOf(fenceOpen("INSTRUCTION"));
  const close = text.lastIndexOf(fenceClose("INSTRUCTION"));
  let body = text;
  if (open >= 0 && close > open) body = text.slice(open + fenceOpen("INSTRUCTION").length, close).replace(/^\r?\n/, "").replace(/\r?\n$/, "");
  if (RULES_STARTS.some((s) => body.startsWith(s))) {
    const end = body.indexOf("\n\n");
    body = end >= 0 ? `${RULES_MARK}\n${body.slice(end + 2)}` : RULES_MARK;
  }
  return body;
}

/** The messages in one prompt: those waiting for an agent reach it together, each in its own wrapper. */
function relayedParts(text: string): string[] {
  if (!RELAY_HEADS.some((h) => text.startsWith(h))) return [text];
  const parts: string[] = [];
  for (const piece of text.split(NEXT_RELAY)) {
    // The same words quoted inside a message are not the start of another.
    if (parts.length > 0 && !parts.at(-1)!.includes(fenceClose("INSTRUCTION"))) parts[parts.length - 1] += `\n\n${piece}`;
    else parts.push(piece);
  }
  return parts;
}

/** One labelled entry; every continuation line is indented so quoted text can never open a label of its own. */
function entry(label: string, text: string): string {
  const [first = "", ...rest] = text.replace(/\r\n?/g, "\n").split("\n");
  return [`${label} ${first}`, ...rest.map((l) => `  ${l}`)].join("\n");
}

function itemLine(item: Item): string | undefined {
  if (item.kind === "message" && (item.role === "user" || item.role === "assistant")) {
    const text = item.text ?? "";
    if (text.trim().length === 0) return undefined;
    if (item.role === "assistant") return entry("agent:", text);
    return relayedParts(text)
      .map((p) => (p.startsWith(LEAD_INSTRUCTION_HEAD) ? entry("lead:", leadText(p)) : entry("user:", p)))
      .join("\n");
  }
  if (item.kind === "tool_call") {
    const title = (item.title ?? "tool").replace(/\s+/g, " ").trim().slice(0, AGENT_HISTORY_TOOL_TITLE_MAX);
    const failed = item.status === "failed" || item.error !== undefined;
    return `[tool: ${title}${failed ? " · failed" : ""}]`;
  }
  if (item.kind === "compaction") return "[context compacted]";
  return undefined;
}

function capTurn(text: string): { text: string; cut: boolean } {
  if (text.length <= AGENT_HISTORY_TURN_CHARS) return { text, cut: false };
  const half = Math.floor(AGENT_HISTORY_TURN_CHARS / 2);
  const left = text.length - 2 * half;
  return { text: `${text.slice(0, half)}\n[... ${left} characters left out ...]\n${text.slice(text.length - half)}`, cut: true };
}

function withoutCheckoutPath(text: string, checkoutPath: string, mark: string): string {
  if (checkoutPath.length === 0) return text;
  const variants = new Set([checkoutPath, checkoutPath.replaceAll("\\", "/"), checkoutPath.replaceAll("/", "\\")]);
  let out = text;
  for (const v of variants) out = out.split(v).join(mark);
  return out;
}

type Readable = Pick<LeadWorker, "sessionId" | "name" | "tool" | "checkoutKind" | "gone"> & { taskId?: string; checkoutPath: string };

/** An agent, or a session the user put on a message. A session the user has back is theirs alone again. */
async function readable(ctx: LeadCtx, state: LeadStoreState, id: string): Promise<Readable | undefined> {
  const w = state.workers.find((x) => x.sessionId === id);
  if (w && !w.gone && givenBack(ctx, w)) return undefined;
  if (w && !(isHandedOver(w) && w.gone)) return { ...w, checkoutPath: w.profile.checkoutPath };
  const m = state.userMessages.find((x) => attachedMessage(x, id));
  const row = m && ctx.deps.sessions.get(id);
  const checkoutPath = row && (await sessionFolder(ctx, id));
  if (!checkoutPath) return undefined;
  return { sessionId: id, name: m.handOver!.name, tool: sessionTool(row), checkoutKind: row.checkoutId === "main" ? "project" : "managed-worktree", checkoutPath };
}

export async function readAgentHistory(
  ctx: LeadCtx,
  i: { workerId: string; turns?: number; search?: string },
): Promise<Result> {
  const state = ctx.read();
  const worker = await readable(ctx, state, i.workerId);
  if (!worker) throw new LeadRefusal("UNKNOWN_WORKER", `No worker ${i.workerId} on this project.`);
  const task = state.tasks.find((t) => t.id === worker.taskId);
  // A stopped agent is still the Lead's to look back on; only the wording of a failed read differs.
  const running = !worker.gone && ctx.deps.sessions.isRunning(worker.sessionId);
  const unavailable = new LeadRefusal(
    "HISTORY_UNAVAILABLE",
    running
      ? "That agent's chat cannot be read right now. Try again after its current turn ends."
      : "That agent is not running and Antgrid has no copy of its chat to read. get_state with taskIds shows its last report when Antgrid still has one.",
  );

  const limit = Math.max(1, i.turns ?? AGENT_HISTORY_TURNS_DEFAULT);
  const search = i.search?.trim().toLowerCase();
  const turnsIn = (frames: readonly AbMessage[]): { turns: { lines: string[] }[]; hasEarlier: boolean } => {
    const page = pageTranscriptFrames(flatten(frames), search ? {} : { limitTurns: limit });
    if (!page.ok) return { turns: [], hasEarlier: false };
    const turns = turnsOf(page.frames)
      .map((t) => ({ lines: [...t.items.values()].map(itemLine).filter((l): l is string => l !== undefined) }))
      .filter((t) => t.lines.length > 0);
    return { turns, hasEarlier: page.hasEarlier };
  };

  let read: { turns: { lines: string[] }[]; hasEarlier: boolean } = { turns: [], hasEarlier: false };
  if (ctx.deps.transcript) {
    try {
      read = turnsIn((await ctx.deps.transcript(i.workerId)).frames);
    } catch {
      // A live read that fails still leaves the vendor's own saved copy to try.
    }
  }
  // A worker with no live driver (stopped, or in a terminal) has its chat only in its vendor's own store.
  if (read.turns.length === 0 && ctx.deps.savedTranscript) {
    let saved: AbMessage[] | undefined;
    try {
      saved = await ctx.deps.savedTranscript(worker.sessionId, worker.checkoutPath);
    } catch (err) {
      log.info({ workerId: i.workerId, reason: err instanceof Error ? err.name : "unknown" }, "lead_saved_history_unreadable");
      throw unavailable;
    }
    if (saved === undefined) {
      log.info({ workerId: i.workerId, tool: worker.tool }, "lead_saved_history_none");
      return {
        text: "There is no saved history for this agent: Antgrid found no chat of its own that it can read. get_state with taskIds shows its last report when Antgrid still has one.",
        turnsShown: 0,
        hasEarlier: false,
        truncated: false,
        noSavedHistory: true,
      };
    }
    read = turnsIn(saved);
  }
  const all = read.turns;
  if (all.length === 0) throw unavailable;

  let candidates = all;
  let matched: number | undefined;
  let hasEarlier = read.hasEarlier;
  if (search) {
    const hits = all.filter((t) => t.lines.join("\n").toLowerCase().includes(search));
    matched = hits.length;
    hasEarlier = hits.length > limit;
    candidates = hits.slice(-limit);
  }

  // Newest first until the budget is spent, then printed oldest first.
  const picked: string[] = [];
  let used = 0;
  let truncated = false;
  for (let n = candidates.length - 1; n >= 0; n--) {
    const capped = capTurn(candidates[n]!.lines.join("\n"));
    const text = withoutCheckoutPath(capped.text, worker.checkoutPath, sharesProjectFolder(worker) ? FOLDER_MARK : COPY_MARK);
    if (picked.length > 0 && used + text.length > AGENT_HISTORY_TOTAL_CHARS) {
      truncated = true;
      hasEarlier = true;
      break;
    }
    if (capped.cut) truncated = true;
    picked.unshift(text);
    used += text.length;
  }

  const body = picked.join("\n\n");
  log.info(
    { workerId: i.workerId, turnsShown: picked.length, chars: body.length, truncated, searched: search !== undefined },
    "lead_read_agent_history",
  );
  return {
    text: renderAgentHistory({
      ...(worker.taskId !== undefined ? { taskTitle: task?.title ?? "" } : {}),
      workerName: worker.name,
      workerId: worker.sessionId,
      turnsShown: picked.length,
      hasEarlier,
      body,
    }),
    turnsShown: picked.length,
    hasEarlier,
    truncated,
    ...(matched !== undefined ? { matched } : {}),
  };
}
