// An agent's chat read back from its vendor's own saved conversation, for when
// no live driver can answer: a stopped agent, or one running in a terminal.
// The store is copied into a private directory first, the way a handoff copies
// it, so the vendor's file is never parsed in place while the agent may still
// be writing it.

import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { AgentForkSupport } from "antgrid-agents/contracts";
import { HANDOFF_STAGE_DEADLINE_MS, type HandoffEvent, type HandoffSnapshotOpts } from "antgrid-agents/handoff";
import { createMessage, type AbMessage } from "../protocol";

/** Only the newest turns are kept while the parse streams, so a long
 *  conversation costs no more memory than a search can use. */
export const SAVED_HISTORY_TURNS_KEPT = 200;
const ITEMS_PER_TURN_KEPT = 200;

type Item = { itemId: string; kind: string; role?: "user" | "assistant"; text?: string; title?: string; status?: string };

export async function readSavedHistory(args: {
  sessionId: string;
  fork: Pick<AgentForkSupport, "snapshot" | "events">;
  snapshotOpts: Omit<HandoffSnapshotOpts, "outDir" | "signal">;
  /** Where the private copy is made; the system temp directory by default. */
  tmpRoot?: string;
  deadlineMs?: number;
}): Promise<AbMessage[] | undefined> {
  const dir = await mkdtemp(join(args.tmpRoot ?? tmpdir(), "antgrid-lead-history-"));
  const signal = AbortSignal.timeout(args.deadlineMs ?? HANDOFF_STAGE_DEADLINE_MS);
  try {
    const snapshot = await args.fork.snapshot({ ...args.snapshotOpts, outDir: dir, signal });
    if (!snapshot) return undefined;
    const turns: Item[][] = [];
    let n = 0;
    const current = (): Item[] => {
      if (turns.length === 0) turns.push([]);
      return turns[turns.length - 1]!;
    };
    const add = (turn: Item[], item: Omit<Item, "itemId">): void => {
      turn.push({ itemId: `saved:${n++}`, ...item });
      // The prompt that opened the turn is kept; the oldest work after it goes first.
      if (turn.length > ITEMS_PER_TURN_KEPT) turn.splice(1, 1);
    };
    const sink = (e: HandoffEvent): void => {
      switch (e.kind) {
        case "user":
          turns.push([]);
          if (turns.length > SAVED_HISTORY_TURNS_KEPT) turns.shift();
          add(current(), { kind: "message", role: "user", text: e.text });
          return;
        case "assistant":
          add(current(), { kind: "message", role: "assistant", text: e.text });
          return;
        case "tool_call":
          add(current(), { kind: "tool_call", title: e.input ? `${e.name}: ${e.input}` : e.name });
          return;
        case "tool_result": {
          if (!e.isError) return;
          const turn = current();
          for (let i = turn.length - 1; i >= 0; i--) {
            const it = turn[i]!;
            if (it.kind !== "tool_call" || it.status !== undefined) continue;
            if (e.name !== undefined && !it.title?.startsWith(e.name)) continue;
            it.status = "failed";
            return;
          }
          return;
        }
        case "compaction":
          add(current(), { kind: "compaction" });
          return;
        case "note":
          return;
      }
    };
    await args.fork.events(dir, snapshot, sink, signal);
    return turns.flatMap((items, t) =>
      items.map((item) =>
        createMessage("agent:item-added", { sessionId: args.sessionId, turnId: `saved:turn:${t}`, itemId: item.itemId, item }),
      ),
    );
  } finally {
    await rm(dir, { recursive: true, force: true, maxRetries: 3, retryDelay: 100 }).catch(() => {});
  }
}
