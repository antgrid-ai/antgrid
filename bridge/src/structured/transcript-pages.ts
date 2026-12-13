import type { AbMessage } from "../protocol";

export type TranscriptPage =
  | { ok: true; frames: AbMessage[]; hasEarlier: boolean; oldestTurnId?: string }
  | { ok: false; stale: true };

interface TurnGroup {
  turnId: string | undefined;
  start: number;
  end: number;
}

// An empty id is what a driver stamps on a frame emitted outside any turn, so
// it means no turn; it could not be a cursor either, since the request schema
// refuses an empty `beforeTurnId`.
function turnIdOf(frame: AbMessage): string | undefined {
  const id = (frame as { turnId?: unknown }).turnId;
  return typeof id === "string" && id.length > 0 ? id : undefined;
}

// A frame without a turnId (usage, a config echo) belongs to the turn it was
// emitted inside, so it rides with the group before it; only frames ahead of
// the first turn form an id-less group of their own. Nothing is dropped, so the
// pages of one read always concatenate back to the whole read.
function groupByTurn(frames: readonly AbMessage[]): TurnGroup[] {
  const groups: TurnGroup[] = [];
  let current: TurnGroup | undefined;
  frames.forEach((frame, index) => {
    const id = turnIdOf(frame);
    if (current === undefined || (id !== undefined && id !== current.turnId)) {
      current = { turnId: id, start: index, end: index + 1 };
      groups.push(current);
    } else {
      current.end = index + 1;
    }
  });
  return groups;
}

/** Slices one transcript read into a page of whole turns: the last
 *  `limitTurns` of them, more only when a recurring turn id widens the page
 *  (see below). Without `limitTurns` the read is returned whole.
 *  `beforeTurnId` is the `oldestTurnId` a previous page reported; a cursor
 *  naming no turn in this read is stale, because the read it came from has
 *  since been re-derived. Never mutates `frames`. */
export function pageTranscriptFrames(
  frames: readonly AbMessage[],
  opts: { limitTurns?: number; beforeTurnId?: string },
): TranscriptPage {
  const groups = groupByTurn(frames);
  // A turn id can recur out of order (a driver stamps a background task's
  // settle with the turn that started it, after later turns), and the cursor
  // is only the id, so it has to name one occurrence unambiguously: the
  // first. Every page therefore starts at the first occurrence of its own
  // oldest id, so the next page ends exactly where this one began, with no
  // turn sent twice or skipped.
  const firstAt = new Map<string, number>();
  groups.forEach((g, i) => {
    if (g.turnId !== undefined && !firstAt.has(g.turnId)) firstAt.set(g.turnId, i);
  });
  const opensPage = (i: number) => i === 0 || firstAt.get(groups[i]!.turnId!) === i;
  let end = groups.length;
  if (opts.beforeTurnId !== undefined) {
    const at = firstAt.get(opts.beforeTurnId);
    if (at === undefined) return { ok: false, stale: true };
    end = at;
  }
  let start = opts.limitTurns === undefined ? 0 : Math.max(0, end - opts.limitTurns);
  // Widened rather than narrowed, so a page never comes back empty when every
  // group in the window is a recurrence.
  while (start < end && !opensPage(start)) start--;
  const page = groups.slice(start, end);
  const oldestTurnId = page.find((g) => g.turnId !== undefined)?.turnId;
  return {
    ok: true,
    frames: page.length === 0 ? [] : frames.slice(page[0]!.start, page[page.length - 1]!.end),
    hasEarlier: start > 0,
    ...(oldestTurnId === undefined ? {} : { oldestTurnId }),
  };
}
