import { describe, expect, test } from "bun:test";
import type { LeadStoreState } from "../../src/lead/contracts";
import {
  todoItemView,
  todosSummary,
  depsDone,
  firstUnfinishedDep,
  heldByCard,
  itemReady,
  keepGoingCandidates,
  keepGoingWaits,
  openTodoItems,
  positionOf,
  readyItems,
} from "../../src/lead/todo-order";

type Row = Record<string, unknown>;

const item = (id: string, order: number, over: Row = {}): Row => ({
  id, title: `Item ${id}`, state: "draft", order, afterTaskIds: [], todos: { confirmed: { at: 1 } }, ...over,
});
const suggestion = (id: string, order: number): Row =>
  item(id, order, { todos: { suggested: { at: 1 } } });
const running = (id: string, order: number, over: Row = {}): Row =>
  ({ id, title: `Running ${id}`, state: "working", order, afterTaskIds: [], ...over });

const store = (tasks: Row[], keepGoing = false): LeadStoreState =>
  ({ tasks, todos: { keepGoing } }) as unknown as LeadStoreState;

describe("positions", () => {
  const s = store([item("c", 3), suggestion("s", 5), item("a", 1), running("w", 0), item("b", 2, { todos: { confirmed: { at: 1 }, needsOk: { at: 1 } } })]);

  test("open items are ordered and suggestions rank 0", () => {
    expect(openTodoItems(s).map((t) => t.id)).toEqual(["a", "b", "c", "s"]);
    expect(["a", "b", "c", "s", "w", "missing"].map((id) => positionOf(s, id))).toEqual([1, 2, 3, 0, 0, 0]);
  });

  test("a closed or started task is not an open item", () => {
    const closed = store([item("a", 1, { closedAt: 5 }), item("b", 2, { state: "queued" })]);
    expect(openTodoItems(closed)).toEqual([]);
  });
});

describe("dependencies", () => {
  test("every dependency must be done", () => {
    const s = store([item("a", 1, { afterTaskIds: ["d1", "d2"] }), running("d1", 0, { state: "done" }), running("d2", 0)]);
    const a = s.tasks[0]!;
    expect(depsDone(s, a)).toBe(false);
    expect(firstUnfinishedDep(s, a)?.id).toBe("d2");
    expect(depsDone(store([item("x", 1)]), item("x", 1) as never)).toBe(true);
  });

  test("a cancelled or missing dependency never counts as done", () => {
    const s = store([item("a", 1, { afterTaskIds: ["d1"] }), running("d1", 0, { state: "cancelled" })]);
    expect(depsDone(s, s.tasks[0]!)).toBe(false);
    expect(firstUnfinishedDep(s, s.tasks[0]!)?.id).toBe("d1");
    const missing = store([item("a", 1, { afterTaskIds: ["gone"] })]);
    expect(depsDone(missing, missing.tasks[0]!)).toBe(false);
    expect(firstUnfinishedDep(missing, missing.tasks[0]!)).toBeUndefined();
  });
});

describe("readiness", () => {
  test("ready needs confirmation, no pending OK, no suggestion flag and finished dependencies", () => {
    const s = store([
      item("ok", 1),
      item("waits", 2, { afterTaskIds: ["w"] }),
      item("needs", 3, { todos: { confirmed: { at: 1 }, needsOk: { at: 1 } } }),
      suggestion("s", 4),
      running("w", 0),
    ]);
    expect(readyItems(s).map((t) => t.id)).toEqual(["ok"]);
    expect(itemReady(s, s.tasks[1]!)).toBe(false);
    expect(itemReady(s, running("plain", 0) as never)).toBe(false);
  });

  test("a suggestion the owner added is ready and placed even if it keeps its suggested mark", () => {
    const added = item("added", 1, { todos: { suggested: { at: 1 }, confirmed: { at: 2, by: "suggestion" } } });
    const s = store([added]);
    expect(readyItems(s).map((t) => t.id)).toEqual(["added"]);
    expect(positionOf(s, "added")).toBe(1);
    expect(todosSummary(s)).toMatchObject({ upNext: 1, suggestions: 0 });
  });
});

describe("summary and item view", () => {
  const s = store([item("a", 1), item("b", 2, { todos: { confirmed: { at: 1 }, needsOk: { at: 1 } } }), suggestion("s", 3), running("w", 0), running("w2", 0)], true);

  test("counts running, up next and suggestions", () => {
    expect(todosSummary(s)).toEqual({ running: 2, upNext: 2, suggestions: 1, keepGoing: true });
  });

  test("an item view gives its place, the open count and the next ready item", () => {
    expect(todoItemView(s, "b")).toEqual({ position: 2, open: 2, next: "Item a", needsOk: true });
    expect(todoItemView(s, "a")).toEqual({ position: 1, open: 2, needsOk: false });
    expect(todoItemView(s, "s")).toBeUndefined();
    expect(todoItemView(s, "w")).toBeUndefined();
  });
});

describe("keep going and cards", () => {
  const card = (taskId: string | null, over: Row = {}): Row => ({ id: `n-${taskId}`, taskId, kind: "worker_failed", since: 1, ...over });
  const withCards = (tasks: Row[], needsYou: Row[], approvals: Row[] = []): LeadStoreState =>
    ({ tasks, needsYou, approvals, todos: { keepGoing: true } }) as unknown as LeadStoreState;
  const candidates = (s: LeadStoreState) => keepGoingCandidates(s).map((t) => t.id);

  test("only a card on the item or on work it waits for, at any depth, holds it", () => {
    const tasks = [item("a", 1, { afterTaskIds: ["mid"] }), running("mid", 0, { state: "done", afterTaskIds: ["root"] }), running("root", 0, { state: "done" }), item("b", 2), running("other", 0)];
    const a = tasks[0] as never;
    expect(heldByCard(withCards(tasks, [card("other"), card(null)]), a)).toBe(false);
    expect(heldByCard(withCards(tasks, [card("root")]), a)).toBe(true);
    expect(heldByCard(withCards(tasks, [card("a", { waitsOn: "lead" })]), a)).toBe(false);
    expect(heldByCard(withCards(tasks, [card("a", { resolvedAt: 2 })]), a)).toBe(false);
    expect(heldByCard(withCards(tasks, [], [{ taskId: "mid", state: "open" }]), a)).toBe(true);
    expect(heldByCard(withCards(tasks, [], [{ taskId: "mid", state: "denied" }]), a)).toBe(false);
  });

  test("a question left open on a confirmed plan holds the item it is about, or every item when it names none", () => {
    const tasks = [item("a", 1), item("b", 2)];
    const plan = (rows: Row[]): LeadStoreState =>
      ({
        tasks, needsYou: rows, approvals: [],
        todos: { keepGoing: true, plans: [{ id: "p", status: "confirmed", taskIds: ["a", "b"], questionIds: rows.map((r) => r.id) }] },
      }) as unknown as LeadStoreState;
    const ask = (itemIndex?: number): Row => ({ id: "q", taskId: null, kind: "lead_question", since: 1, ask: { questions: [], ...(itemIndex === undefined ? {} : { itemIndex }) } });
    expect(candidates(plan([ask(0)]))).toEqual(["b"]);
    expect(candidates(plan([ask(1)]))).toEqual(["a"]);
    expect(candidates(plan([ask()]))).toEqual([]);
    expect(candidates(plan([{ ...ask(0), resolvedAt: 2 }]))).toEqual(["a", "b"]);
    expect(candidates(plan([{ ...ask(0), waitsOn: "lead" }]))).toEqual(["a", "b"]);
    expect(keepGoingWaits(plan([ask()]), true)).toBe(true);
  });

  test("the waits flag is set exactly when keep going has nothing to start and a card holds an item", () => {
    const cases: [Row[], Row[]][] = [
      [[item("a", 1), item("b", 2)], []],
      [[item("a", 1), item("b", 2)], [card("a")]],
      [[item("a", 1), item("b", 2)], [card("a"), card("b")]],
      [[item("a", 1)], [card(null), card("other")]],
      [[item("a", 1, { afterTaskIds: ["w"] }), running("w", 0)], [card("w")]],
      [[item("a", 1, { afterTaskIds: ["w"] }), running("w", 0)], []],
    ];
    for (const [tasks, rows] of cases) {
      const s = withCards(tasks, rows);
      const anyHeld = openTodoItems(s).some((t) => heldByCard(s, t));
      expect(keepGoingWaits(s, true)).toBe(candidates(s).length === 0 && anyHeld);
    }
    expect(candidates(withCards([item("a", 1), item("b", 2)], [card("a")]))).toEqual(["b"]);
    expect(keepGoingWaits(withCards([item("a", 1)], []), false)).toBe(true);
  });

  test("an added suggestion that kept its mark counts as an item; an unanswered one does not", () => {
    const added = item("added", 1, { todos: { suggested: { at: 1 }, confirmed: { at: 2, by: "suggestion" } } });
    expect(keepGoingWaits(withCards([added], [card("added")]), true)).toBe(true);
    expect(candidates(withCards([added], []))).toEqual(["added"]);
    expect(keepGoingWaits(withCards([suggestion("s", 1)], [card("s")]), false)).toBe(false);
  });
});

describe("an item the Lead added that the owner has not confirmed", () => {
  test("is placed and ranked like the wire lists it", () => {
    const a = item("a", 1);
    const lead = item("lead", 2, { todos: { source: "lead" } });
    const b = item("b", 3);
    const s = store([a, lead, b]);
    expect(openTodoItems(s).map((t) => t.id)).toEqual(["a", "lead", "b"]);
    expect([a, lead, b].map((t) => positionOf(s, t.id as string))).toEqual([1, 2, 3]);
  });

  test("an item the owner typed and has not confirmed stays out", () => {
    const own = item("own", 1, { todos: { source: "user" } });
    expect(openTodoItems(store([own]))).toEqual([]);
  });
});
