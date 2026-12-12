import { describe, expect, test } from "bun:test";
import type { AbMessage } from "../src/protocol";
import { pageTranscriptFrames } from "../src/structured/transcript-pages";

// Frames are opaque to the pager apart from `turnId`, so a tag is enough to
// tell which ones came back.
function f(tag: string, turnId?: string): AbMessage {
  return { type: "agent:text", tag, ...(turnId === undefined ? {} : { turnId }) } as unknown as AbMessage;
}
const tags = (frames: AbMessage[]) => frames.map((m) => (m as unknown as { tag: string }).tag);

// pre (no turn) | t1: a b | t2: c, usage (id-less) | t3: d e
const READ = [
  f("pre"),
  f("a", "t1"), f("b", "t1"),
  f("c", "t2"), f("usage"),
  f("d", "t3"), f("e", "t3"),
];

describe("pageTranscriptFrames", () => {
  test("no limit returns the whole read, unsliced, as a copy", () => {
    const page = pageTranscriptFrames(READ, {});
    expect(page).toEqual({ ok: true, frames: READ, hasEarlier: false, oldestTurnId: "t1" });
    if (page.ok) expect(page.frames).not.toBe(READ);
  });

  test("limitTurns keeps the last N turns, with id-less frames riding their turn", () => {
    const page = pageTranscriptFrames(READ, { limitTurns: 2 });
    expect(page.ok).toBe(true);
    if (!page.ok) return;
    expect(tags(page.frames)).toEqual(["c", "usage", "d", "e"]);
    expect(page.hasEarlier).toBe(true);
    expect(page.oldestTurnId).toBe("t2");
  });

  test("a leading id-less group counts as a turn and is never dropped", () => {
    const page = pageTranscriptFrames(READ, { limitTurns: 4 });
    expect(page.ok).toBe(true);
    if (!page.ok) return;
    expect(tags(page.frames)).toEqual(tags(READ));
    expect(page.hasEarlier).toBe(false);
    // The first returned group carries no id, so the cursor is the next one.
    expect(page.oldestTurnId).toBe("t1");
  });

  test("beforeTurnId pages backwards, and the pages concatenate to the read", () => {
    const tail = pageTranscriptFrames(READ, { limitTurns: 1 });
    expect(tail.ok && tags(tail.frames)).toEqual(["d", "e"]);
    expect(tail.ok && tail.oldestTurnId).toBe("t3");

    const middle = pageTranscriptFrames(READ, { limitTurns: 2, beforeTurnId: "t3" });
    expect(middle.ok).toBe(true);
    if (!middle.ok) return;
    expect(tags(middle.frames)).toEqual(["a", "b", "c", "usage"]);
    expect(middle.hasEarlier).toBe(true);
    expect(middle.oldestTurnId).toBe("t1");

    const head = pageTranscriptFrames(READ, { limitTurns: 2, beforeTurnId: "t1" });
    expect(head).toEqual({ ok: true, frames: [READ[0]!], hasEarlier: false });
  });

  test("a cursor at the first turn yields an empty page with nothing earlier", () => {
    const frames = [f("a", "t1"), f("b", "t2")];
    expect(pageTranscriptFrames(frames, { limitTurns: 5, beforeTurnId: "t1" }))
      .toEqual({ ok: true, frames: [], hasEarlier: false });
  });

  test("a cursor naming no turn in the read is stale", () => {
    expect(pageTranscriptFrames(READ, { limitTurns: 2, beforeTurnId: "gone" })).toEqual({ ok: false, stale: true });
    expect(pageTranscriptFrames([], { limitTurns: 2, beforeTurnId: "t1" })).toEqual({ ok: false, stale: true });
  });

  test("an open last turn adopted by trailing id-less frames stays whole", () => {
    // A live turn's later frames may carry no id; they still belong to it.
    const frames = [f("a", "t1"), f("b", "t2"), f("tool"), f("text")];
    const page = pageTranscriptFrames(frames, { limitTurns: 1 });
    expect(page.ok && tags(page.frames)).toEqual(["b", "tool", "text"]);
    expect(page.ok && page.hasEarlier).toBe(true);
  });

  test("a turn id that recurs out of order is paged with no overlap and no gap", () => {
    // A background task's settle is stamped with the turn that started it,
    // after later turns: x | a | b | a again.
    const frames = [f("x1", "x"), f("a1", "a"), f("b1", "b"), f("a2", "a")];
    const tail = pageTranscriptFrames(frames, { limitTurns: 3 });
    expect(tail.ok && tags(tail.frames)).toEqual(["a1", "b1", "a2"]);
    expect(tail.ok && tail.oldestTurnId).toBe("a");
    const next = pageTranscriptFrames(frames, { limitTurns: 3, beforeTurnId: "a" });
    expect(next).toEqual({ ok: true, frames: [frames[0]!], hasEarlier: false, oldestTurnId: "x" });
  });

  test("a window opening on a recurrence widens to the nearest first appearance", () => {
    const frames = [f("x1", "x"), f("a1", "a"), f("b1", "b"), f("a2", "a"), f("c1", "c")];
    // The last two groups are a2 | c1, and "a" would name a1, not a2, so the
    // page reaches back one group to b1, whose id first appears there.
    const tail = pageTranscriptFrames(frames, { limitTurns: 2 });
    expect(tail.ok && tags(tail.frames)).toEqual(["b1", "a2", "c1"]);
    expect(tail.ok && tail.oldestTurnId).toBe("b");
    const next = pageTranscriptFrames(frames, { limitTurns: 2, beforeTurnId: "b" });
    expect(next.ok && tags(next.frames)).toEqual(["x1", "a1"]);
    expect(next.ok && next.hasEarlier).toBe(false);
  });

  test("walking every page of a read with recurring ids rebuilds it exactly", () => {
    const frames = [
      f("p0"),
      f("a1", "a"), f("b1", "b"), f("a2", "a"), f("c1", "c"),
      f("b2", "b"), f("u1"), f("d1", "d"), f("a3", "a"), f("e1", "e"),
    ];
    for (const limitTurns of [1, 2, 3, 4, 20]) {
      const pages: string[][] = [];
      let cursor: string | undefined;
      for (let guard = 0; guard < 20; guard++) {
        const page = pageTranscriptFrames(frames, { limitTurns, beforeTurnId: cursor });
        expect(page.ok).toBe(true);
        if (!page.ok) return;
        expect(page.frames.length).toBeGreaterThan(0);
        pages.unshift(tags(page.frames));
        if (!page.hasEarlier) break;
        cursor = page.oldestTurnId;
      }
      expect(pages.flat()).toEqual(tags(frames));
    }
  });

  test("an empty turn id is no turn, so it never becomes a cursor", () => {
    const frames = [f("pre", ""), f("a", "t1"), f("between", ""), f("b", "t2")];
    const page = pageTranscriptFrames(frames, { limitTurns: 1 });
    expect(page.ok && tags(page.frames)).toEqual(["b"]);
    const head = pageTranscriptFrames(frames, { limitTurns: 1, beforeTurnId: "t2" });
    expect(head.ok && tags(head.frames)).toEqual(["a", "between"]);
    expect(head.ok && head.oldestTurnId).toBe("t1");
    const all = pageTranscriptFrames(frames, { limitTurns: 5 });
    expect(all.ok && all.oldestTurnId).toBe("t1");
  });

  test("empty input pages to nothing", () => {
    expect(pageTranscriptFrames([], {})).toEqual({ ok: true, frames: [], hasEarlier: false });
    expect(pageTranscriptFrames([], { limitTurns: 3 })).toEqual({ ok: true, frames: [], hasEarlier: false });
  });

  test("never mutates the input", () => {
    const frames = [...READ];
    pageTranscriptFrames(frames, { limitTurns: 1 });
    pageTranscriptFrames(frames, { limitTurns: 1, beforeTurnId: "t2" });
    expect(frames).toEqual(READ);
  });
});
