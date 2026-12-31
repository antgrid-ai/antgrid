import { afterEach, beforeEach, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createKeyedLock } from "../../src/keyed-lock";
import {
  LeadRefusal,
  MAX_APPROVALS_KEPT,
  MAX_DECISIONS_STORED,
  MAX_FINISHED_TASKS_KEPT,
  MAX_HISTORY_PER_TASK,
  MAX_NEEDS_YOU_KEPT,
  MAX_PAST_LEAD_SESSIONS,
  MAX_USER_MESSAGES,
  USER_TEXT_BUDGET,
  USER_TEXT_MAX,
  type TodosPlan,
  type LeadApproval,
  type LeadDecision,
  type LeadNeedsYou,
  type LeadStoreState,
  type LeadTask,
  type UserMessage,
} from "../../src/lead/contracts";
import { __setRootForTest } from "../../src/logger";
import {
  LeadStore,
  emptyLeadState,
  leadStorePath,
  loadLeadStore,
  ring,
  makeTaskRoom,
  type LeadStoreIo,
} from "../../src/lead/store";

const PID = "proj1";
let dir: string;
let logLines: string[];

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "lead-store-"));
  logLines = [];
  __setRootForTest({ write: (m: string) => { logLines.push(m); } }, "info");
});
afterEach(() => {
  rmSync(dir, { recursive: true, force: true });
});

const noSleep: Partial<LeadStoreIo> = { sleepMs: () => {} };
const path = () => leadStorePath(dir, PID);

function seed(text: string, file = path()): void {
  mkdirSync(join(dir, "agents", PID), { recursive: true });
  writeFileSync(file, text);
}

let n = 0;
const uid = () => `id-${++n}`;

function task(over: Partial<LeadTask> = {}): LeadTask {
  return {
    id: uid(),
    title: "Add dark mode",
    short: "Dark mode",
    slug: "dark-mode",
    areas: [],
    state: "working",
    order: 0,
    createdAt: 1,
    firstMessageId: "m1",
    goals: [],
    stall: { noProgressTurnEnds: 0, recentProgressKeys: [] },
    history: [],
    safeguards: [],
    ...over,
  } as unknown as LeadTask;
}

function userMsg(over: Partial<UserMessage> = {}): UserMessage {
  return { id: uid(), at: 1, text: "hello", via: "chat", taskId: null, binding: null, ...over };
}

function approval(state: LeadApproval["state"]): LeadApproval {
  return {
    id: uid(), taskId: "t", kind: "worker_prompt", command: "bun test",
    hard: false, createdAt: 1, state,
  };
}

function needs(resolved: boolean): LeadNeedsYou {
  return { id: uid(), taskId: null, kind: "worker_failed", since: 1, ...(resolved ? { resolvedAt: 2 } : {}) };
}

test.skipIf(process.platform === "win32")("missing file loads empty and the first save creates it with mode 0600", () => {
  expect(loadLeadStore(dir, PID).kind).toBe("empty");
  const store = new LeadStore(dir, PID);
  expect(store.unreadable).toBeNull();
  store.mutate((s) => { s.tasks.push(task()); });
  expect(existsSync(path())).toBe(true);
  expect(statSync(path()).mode & 0o777).toBe(0o600);
  store.dispose();
});

test("unparseable JSON with no .prev loads unreadable and no save ever rewrites it", () => {
  seed("{ not json");
  const store = new LeadStore(dir, PID);
  expect(store.unreadable?.reason).toBe("json");
  const mutators: (() => unknown)[] = [
    () => store.mutate((s) => { s.tasks.push(task()); }),
    () => store.mutate(() => 1, { durable: true }),
    () => store.mutate((s) => { ring.userMessage(s, userMsg()); }),
  ];
  for (const m of mutators) {
    try {
      m();
      throw new Error("expected refusal");
    } catch (err) {
      expect((err as LeadRefusal).code).toBe("LEAD_STORE_UNREADABLE");
    }
  }
  expect(readFileSync(path(), "utf8")).toBe("{ not json");
  expect(readdirSync(join(dir, "agents", PID)).sort()).toEqual(["lead.json"]);
});

test("unparseable JSON with a good .prev loads .prev", () => {
  const good = emptyLeadState(PID);
  good.pastLeadSessionIds = ["old-lead"];
  seed(JSON.stringify(good), `${path()}.prev`);
  seed("{ torn");
  const load = loadLeadStore(dir, PID);
  expect(load.kind).toBe("ok");
  if (load.kind === "ok") {
    expect(load.fromPrev).toBe(true);
    expect(load.state.pastLeadSessionIds).toEqual(["old-lead"]);
  }
  expect(logLines.join("")).toContain("lead_store_recovered_prev");
});

test("version 2 loads unreadable/shape", () => {
  seed(JSON.stringify({ ...emptyLeadState(PID), version: 2 }));
  const load = loadLeadStore(dir, PID);
  expect(load.kind).toBe("unreadable");
  if (load.kind === "unreadable") expect(load.reason).toBe("shape");
});

test("appends past every cap, then a reload, gives ok", () => {
  // Disk writes are captured rather than performed: hundreds of real writes of a full store would measure the filesystem.
  const appends = MAX_USER_MESSAGES + 50;
  let last = "";
  const store = new LeadStore(dir, PID, { writeFile: (_p, d) => { last = d; } });
  const t = task();
  store.mutate((s) => { s.tasks.push(t); });
  for (let i = 0; i < appends; i++) {
    store.mutate((s) => {
      const row = s.tasks[0]!;
      ring.history(row, { id: uid(), at: i, kind: "stall", text: `e${i}` });
      ring.pastLead(s, `lead-${i}`);
      ring.approval(s, approval(i % 2 ? "open" : "denied"));
      ring.needsYou(s, needs(i % 2 === 0));
      ring.userMessage(s, userMsg({ text: `m${i}`, taskId: t.id, binding: "explicit" }));
    });
  }
  const s = store.state();
  expect(s.tasks[0]!.history.length).toBe(MAX_HISTORY_PER_TASK);
  expect(s.tasks[0]!.historyDropped).toBe(appends - MAX_HISTORY_PER_TASK);
  expect(s.pastLeadSessionIds.length).toBe(MAX_PAST_LEAD_SESSIONS);
  expect(s.approvals.length).toBeLessThanOrEqual(MAX_APPROVALS_KEPT);
  expect(s.needsYou.length).toBeLessThanOrEqual(MAX_NEEDS_YOU_KEPT);
  expect(s.userMessages.length).toBeLessThanOrEqual(MAX_USER_MESSAGES);
  store.dispose();
  seed(last);
  expect(loadLeadStore(dir, PID).kind).toBe("ok");
}, 30_000);

test("an over-long array on disk is trimmed on load and logged", () => {
  const state = emptyLeadState(PID);
  state.pastLeadSessionIds = Array.from({ length: MAX_PAST_LEAD_SESSIONS + 5 }, (_, i) => `l${i}`);
  seed(JSON.stringify(state));
  const load = loadLeadStore(dir, PID);
  expect(load.kind).toBe("ok");
  if (load.kind === "ok") {
    expect(load.state.pastLeadSessionIds.length).toBe(MAX_PAST_LEAD_SESSIONS);
    expect(load.state.pastLeadSessionIds[0]).toBe("l5");
    expect(load.trimmed).toEqual([{ field: "pastLeadSessionIds", dropped: 5 }]);
  }
  expect(logLines.join("")).toContain("lead_store_trimmed");
});

test("a mutation that fails the root schema is refused with INTERNAL and the old state stays", () => {
  const store = new LeadStore(dir, PID);
  store.mutate((s) => { s.tasks.push(task()); });
  const before = readFileSync(path(), "utf8");
  try {
    store.mutate((s) => { (s.tasks[0] as { state: string }).state = "bogus"; });
    throw new Error("expected refusal");
  } catch (err) {
    expect((err as LeadRefusal).code).toBe("INTERNAL");
  }
  expect(store.state().tasks[0]!.state).toBe("working");
  expect(readFileSync(path(), "utf8")).toBe(before);
  expect(logLines.join("")).toContain("lead_store_mutation_invalid");
  store.dispose();
});

test("reset_store renames to .bad-<ms>, keeps the bad file and starts empty", () => {
  seed("garbage");
  const store = new LeadStore(dir, PID, { now: () => 1234 });
  expect(store.unreadable).not.toBeNull();
  store.reset();
  expect(store.unreadable).toBeNull();
  expect(store.state().tasks).toEqual([]);
  expect(existsSync(path())).toBe(false);
  expect(readFileSync(`${path()}.bad-1234`, "utf8")).toBe("garbage");
  store.mutate((s) => { s.tasks.push(task()); });
  expect(loadLeadStore(dir, PID).kind).toBe("ok");
  store.dispose();
});

test("a claim write fsyncs", () => {
  const calls: string[] = [];
  const store = new LeadStore(dir, PID, {
    writeFile: () => { calls.push("plain"); },
    writeFileDurable: () => { calls.push("durable"); },
  });
  store.mutate((s) => { s.tasks.push(task()); });
  store.mutate((s) => { s.tasks[0]!.busy = { op: "close_task", attemptId: "a1", since: 1 }; }, { durable: true });
  expect(calls).toEqual(["plain", "durable"]);
  store.dispose();
});

test("the default durable writer writes the bytes with an fsynced temp file", () => {
  const store = new LeadStore(dir, PID);
  store.mutate((s) => { s.tasks.push(task()); }, { durable: true });
  expect(JSON.parse(readFileSync(path(), "utf8")).tasks.length).toBe(1);
  expect(readdirSync(join(dir, "agents", PID)).filter((f) => f.endsWith(".tmp"))).toEqual([]);
  store.dispose();
});

test("EBUSY on read is retried and a later success loads ok", () => {
  seed(JSON.stringify(emptyLeadState(PID)));
  let reads = 0;
  const load = loadLeadStore(dir, PID, {
    ...noSleep,
    readFile: (p) => {
      if (++reads < 3) throw Object.assign(new Error("busy"), { code: "EBUSY" });
      return readFileSync(p, "utf8");
    },
  });
  expect(load.kind).toBe("ok");
  expect(reads).toBe(3);
});

test("only ENOENT loads empty", () => {
  let reads = 0;
  const load = loadLeadStore(dir, PID, {
    ...noSleep,
    readFile: () => {
      reads++;
      throw Object.assign(new Error("denied"), { code: "EACCES" });
    },
  });
  expect(load.kind).toBe("unreadable");
  if (load.kind === "unreadable") expect(load.reason).toBe("io");
  expect(reads).toBe(4);
  const other = loadLeadStore(dir, PID, {
    readFile: () => { throw Object.assign(new Error("boom"), { code: "EIO" }); },
  });
  expect(other.kind).toBe("unreadable");
});

test("a failed write keeps the change in memory, sets storeWriteFailing and retries", async () => {
  let failing = true;
  const writes: string[] = [];
  const store = new LeadStore(dir, PID, {
    writeFile: (_p, d) => {
      if (failing) throw new Error("disk full");
      writes.push(d);
    },
  });
  store.mutate((s) => { s.tasks.push(task()); });
  expect(store.writeFailing).toBe(true);
  expect(store.state().tasks.length).toBe(1);
  failing = false;
  store.mutate((s) => { s.tasks.push(task()); });
  expect(store.writeFailing).toBe(false);
  expect(JSON.parse(writes[0]!).tasks.length).toBe(2);
  store.dispose();
});

// The store owns no lock; these three show the claim, work, commit pattern the
// service builds on the keyed lock holds against the store's validation.
type Svc = { store: LeadStore; withLock: ReturnType<typeof createKeyedLock> };
function svc(): Svc {
  return { store: new LeadStore(dir, PID, { writeFile: () => {}, writeFileDurable: () => {} }), withLock: createKeyedLock() };
}
async function claim(s: Svc, taskId: string, op: "close_task" | "start_worker", attemptId: string): Promise<void> {
  await s.withLock(PID, async () => {
    s.store.mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId)!;
      if (t.busy) throw new LeadRefusal("TASK_BUSY", "busy");
      t.busy = { op, attemptId, since: 1 };
    }, { durable: true });
  });
}

test("a conflicting action on a busy task gets TASK_BUSY", async () => {
  const s = svc();
  const t = task();
  s.store.mutate((d) => { d.tasks.push(t); });
  await claim(s, t.id, "close_task", "a1");
  let code: string | undefined;
  try { await claim(s, t.id, "start_worker", "a2"); } catch (e) { code = (e as LeadRefusal).code; }
  expect(code).toBe("TASK_BUSY");
  expect(s.store.state().tasks[0]!.busy?.attemptId).toBe("a1");
});

test("the commit step re-reads the task: a task cancelled during work is not closed", async () => {
  const s = svc();
  const t = task();
  s.store.mutate((d) => { d.tasks.push(t); });
  await claim(s, t.id, "close_task", "a1");
  await s.withLock(PID, async () => { s.store.mutate((d) => { d.tasks[0]!.state = "cancelled"; delete d.tasks[0]!.busy; }); });
  const committed = await s.withLock(PID, async () =>
    s.store.mutate((d) => {
      const row = d.tasks.find((x) => x.id === t.id)!;
      if (row.busy?.attemptId !== "a1" || row.state === "cancelled") return false;
      row.closedAt = 9;
      return true;
    }),
  );
  expect(committed).toBe(false);
  expect(s.store.state().tasks[0]!.closedAt).toBeUndefined();
});

test("the lock is not held across git", async () => {
  const s = svc();
  const a = task();
  const b = task();
  s.store.mutate((d) => { d.tasks.push(a, b); });
  let releaseGit!: () => void;
  const git = new Promise<void>((r) => { releaseGit = r; });
  await claim(s, a.id, "close_task", "a1");
  const first = (async () => {
    await git; // work outside the lock
    await s.withLock(PID, async () => s.store.mutate((d) => { delete d.tasks[0]!.busy; }));
  })();
  await claim(s, b.id, "start_worker", "b1");
  expect(s.store.state().tasks[1]!.busy?.attemptId).toBe("b1");
  releaseGit();
  await first;
  expect(s.store.state().tasks[0]!.busy).toBeUndefined();
});

test("ring: a bound message past the budget keeps an authorizing open-task message and trims the rest", () => {
  const state: LeadStoreState = emptyLeadState(PID);
  const open = task();
  state.tasks.push(open);
  const big = "x".repeat(15_000);
  ring.userMessage(state, userMsg({ id: "auth", text: big, taskId: open.id, binding: "explicit" }));
  ring.userMessage(state, userMsg({ id: "hint", text: big, via: "hint", taskId: open.id, binding: "lead" }));
  for (let i = 0; i < 40; i++) ring.userMessage(state, userMsg({ text: big, via: "add_goal", taskId: open.id, binding: "lead" }));
  const auth = state.userMessages.find((m) => m.id === "auth")!;
  expect(auth.trimmed).toBeUndefined();
  expect(auth.text.length).toBe(15_000);
  const hint = state.userMessages.find((m) => m.id === "hint")!;
  expect(hint.trimmed).toBe(true);
  expect(hint.text.length).toBe(200);
});

function worker(over: Partial<LeadStoreState["workers"][number]> = {}): LeadStoreState["workers"][number] {
  return {
    sessionId: uid(), taskId: "t-open", tool: "claude-code", name: "W", branch: null,
    checkoutKind: "managed-worktree", startedAt: 1, wantRunning: false,
    profile: { checkoutPath: "/w", gitRoots: { common: "/c", worktreeId: "w", branchFamily: "f" } },
    ...over,
  } as LeadStoreState["workers"][number];
}

test("ring.worker keeps the array at its cap, dropping closed-task rows before running ones", () => {
  const state = emptyLeadState(PID);
  state.tasks.push(task({ id: "t-open" }), task({ id: "t-closed", closedAt: 5, state: "done" }));
  const running = worker({ wantRunning: true });
  state.workers.push(running);
  for (let i = 0; i < 199; i++) state.workers.push(worker({ taskId: i % 2 ? "t-closed" : "t-open", gone: i % 2 === 1 }));
  const fresh = worker({ wantRunning: true });
  ring.worker(state, fresh);
  expect(state.workers).toHaveLength(200);
  expect(state.workers).toContain(running);
  expect(state.workers[state.workers.length - 1]).toBe(fresh);
  expect(state.workers.filter((w) => w.gone).length).toBe(98);
});

test("ring.worker never drops a row whose copy may still be on disk: a full store refuses the new agent", () => {
  const state = emptyLeadState(PID);
  for (let i = 0; i < 200; i++) state.workers.push(worker({ wantRunning: i % 2 === 0 }));
  const before = [...state.workers];
  expect(ring.workerFits(state)).toBe(false);
  expect(() => ring.worker(state, worker())).toThrow(expect.objectContaining({ code: "WORKER_LIMIT" }));
  expect(state.workers).toEqual(before);
  // A stopped row in the user's own folder has no copy to lose.
  state.workers[7]!.checkoutKind = "project";
  state.workers[7]!.wantRunning = false;
  expect(ring.workerFits(state)).toBe(true);
  ring.worker(state, worker());
  expect(state.workers).toHaveLength(200);
  expect(state.workers).not.toContain(before[7]!);
});

test("makeTaskRoom drops the oldest closed tasks, but none an open task waits on, one with a copy, or one named to keep", () => {
  const state = emptyLeadState(PID);
  for (let i = 0; i < 5; i++) state.tasks.push(task({ id: `c${i}`, state: "done", closedAt: i + 1, afterTaskIds: [] }));
  for (let i = 0; i < 295; i++) state.tasks.push(task({ id: `o${i}`, afterTaskIds: i === 0 ? ["c0"] : [] }));
  state.workers.push(worker({ taskId: "c1" }));
  makeTaskRoom(state, 1, ["c2"]);
  expect(state.tasks.filter((t) => t.closedAt !== undefined).map((t) => t.id)).toEqual(["c0", "c1", "c2", "c4"]);
});

test("makeTaskRoom refuses and changes nothing when too few tasks can go", () => {
  const state = emptyLeadState(PID);
  state.tasks.push(task({ id: "c", state: "done", closedAt: 1, afterTaskIds: [] }));
  for (let i = 0; i < 299; i++) state.tasks.push(task({ id: `o${i}`, state: "done", afterTaskIds: [] }));
  expect(() => makeTaskRoom(state, 2)).toThrow(expect.objectContaining({ code: "TODOS_FULL" }));
  expect(state.tasks).toHaveLength(300);
  makeTaskRoom(state, 1);
  expect(state.tasks).toHaveLength(299);
});

test("a closed task keeps its place in the store while its copy is still on disk", () => {
  const store = new LeadStore(dir, PID, { writeFile: () => {}, writeFileDurable: () => {} });
  store.mutate((d) => {
    for (let i = 0; i < 101; i++) d.tasks.push(task({ id: `done-${i}`, state: "done", closedAt: i + 1 }));
    d.workers.push(worker({ taskId: "done-0" }));
  });
  expect(store.state().tasks.some((t) => t.id === "done-0")).toBe(true);
  expect(store.state().tasks.some((t) => t.id === "done-1")).toBe(false);
  store.dispose();
});

test("workers of a task the store has pruned go with it", () => {
  const store = new LeadStore(dir, PID, { writeFile: () => {}, writeFileDurable: () => {} });
  store.mutate((d) => {
    for (let i = 0; i < 120; i++) d.tasks.push(task({ id: `done-${i}`, state: "done", closedAt: i + 1 }));
    d.workers.push(worker({ taskId: "done-0", gone: true }), worker({ taskId: "done-119" }));
  });
  expect(store.state().workers.map((w) => w.taskId)).toEqual(["done-119"]);
  store.dispose();
});

test("loading from .prev sets the corrupt main file aside so the first write cannot overwrite the good copy", () => {
  const good = emptyLeadState(PID);
  good.pastLeadSessionIds = ["old-lead"];
  seed(JSON.stringify(good), `${path()}.prev`);
  seed("{ torn");
  const store = new LeadStore(dir, PID);
  expect(store.unreadable).toBeNull();
  const files = readdirSync(join(dir, "agents", PID));
  expect(files.some((f) => f.startsWith("lead.json.bad-"))).toBe(true);
  expect(files).not.toContain("lead.json");
  expect(JSON.parse(readFileSync(`${path()}.prev`, "utf8")).pastLeadSessionIds).toEqual(["old-lead"]);
  store.dispose();
});

test("a read that fails transiently is retried later and the intact file is kept", () => {
  seed(JSON.stringify({ ...emptyLeadState(PID), pastLeadSessionIds: ["kept"] }));
  let locked = true;
  const store = new LeadStore(dir, PID, {
    ...noSleep,
    readFile: (p) => {
      if (locked) throw Object.assign(new Error("busy"), { code: "EBUSY" });
      return readFileSync(p, "utf8");
    },
  });
  expect(store.unreadable?.reason).toBe("io");
  expect(store.retryLoad()).toBe(false);
  locked = false;
  expect(store.retryLoad()).toBe(true);
  expect(store.unreadable).toBeNull();
  expect(store.state().pastLeadSessionIds).toEqual(["kept"]);
  expect(readdirSync(join(dir, "agents", PID))).toEqual(["lead.json"]);
  store.dispose();
});

test("a damaged file is never retried into a readable state", () => {
  seed("{ torn");
  const store = new LeadStore(dir, PID);
  expect(store.unreadable?.reason).toBe("json");
  expect(store.retryLoad()).toBe(false);
  store.dispose();
});

test("dispose makes one last attempt at a failing write", () => {
  let failing = true;
  const writes: string[] = [];
  const store = new LeadStore(dir, PID, {
    writeFile: (_p, d) => {
      if (failing) throw new Error("disk full");
      writes.push(d);
    },
  });
  store.mutate((s) => { s.tasks.push(task()); });
  expect(store.writeFailing).toBe(true);
  failing = false;
  store.dispose();
  expect(JSON.parse(writes[0]!).tasks).toHaveLength(1);
});

function decision(over: Partial<LeadDecision> = {}): LeadDecision {
  return {
    id: uid(), text: "Use tabs", quote: "use tabs", sourceMessageId: "m1", scope: "task", taskId: null,
    scopeBy: "lead", state: "live", at: 1, ...over,
  };
}

function plan(status: TodosPlan["status"]): TodosPlan {
  return {
    id: uid(), at: 1, status, source: { kind: "chat", userMessageIds: ["m1"] }, intro: "", items: [{
      title: "T", short: "T", orderNote: "", after: [],
      goals: [{ title: "G", quote: "q", proof: { kind: "report" }, expects: "the commit" }],
    }], leftOut: [], questionIds: [],
  };
}

const openTask = (id: string) => task({ id });
const closedTask = (id: string) => task({ id, state: "done", closedAt: 5 });

test("decisions and a worker's sent and seen decision ids persist across a load", () => {
  const store = new LeadStore(dir, PID);
  store.mutate((s) => {
    s.tasks.push(openTask("t1"));
    ring.decision(s, decision({ id: "d1", taskId: "t1" }));
    ring.decision(s, decision({ id: "d2", scope: "project", scopeQuote: "everywhere", scopeBy: "user" }));
    s.workers.push({
      sessionId: "w1", taskId: "t1", tool: "codex", name: "w", branch: null, checkoutKind: "project",
      startedAt: 1, wantRunning: true, decisionIdsSent: ["d1"], decisionIdsSeen: ["d1", "d2"],
      profile: { checkoutPath: "/c", gitRoots: { common: "/g", worktreeId: "w", branchFamily: "f" } },
    });
  });
  store.dispose();
  const load = loadLeadStore(dir, PID);
  expect(load.kind).toBe("ok");
  if (load.kind !== "ok") return;
  expect(load.state.decisions.map((d) => d.id)).toEqual(["d1", "d2"]);
  expect(load.state.workers[0]).toMatchObject({ decisionIdsSent: ["d1"], decisionIdsSeen: ["d1", "d2"] });
});

test("ring.decision makes room by evicting an ended decision first and never refuses", () => {
  const s = emptyLeadState(PID);
  s.tasks.push(openTask("t1"), closedTask("t2"));
  for (let i = 0; i < MAX_DECISIONS_STORED; i++) s.decisions.push(decision({ id: `d${i}`, taskId: "t1" }));
  s.decisions[7]!.state = "undone";
  ring.decision(s, decision({ id: "new", taskId: "t1" }));
  expect(s.decisions.length).toBe(MAX_DECISIONS_STORED);
  expect(s.decisions.some((d) => d.id === "d7")).toBe(false);
  expect(s.decisions.some((d) => d.id === "d0")).toBe(true);

  s.decisions[3]!.taskId = "t2";
  ring.decision(s, decision({ id: "newer", taskId: "t1" }));
  expect(s.decisions.some((d) => d.id === "d3")).toBe(false);
  expect(s.decisions.some((d) => d.id === "d0")).toBe(true);

  ring.decision(s, decision({ id: "newest", taskId: "t1" }));
  expect(s.decisions.length).toBe(MAX_DECISIONS_STORED);
  expect(s.decisions.some((d) => d.id === "d0")).toBe(false);
  expect(s.decisions.at(-1)!.id).toBe("newest");
});

test("pruning finished tasks drops their decisions and the plans and change sets only they referenced", () => {
  const store = new LeadStore(dir, PID);
  store.mutate((s) => {
    s.tasks.push(openTask("keep"));
    for (let i = 0; i < MAX_FINISHED_TASKS_KEPT; i++) s.tasks.push(closedTask(`c${i}`));
    ring.decision(s, decision({ id: "dc0", taskId: "c0" }));
    ring.decision(s, decision({ id: "dc1", taskId: "c1" }));
    ring.decision(s, decision({ id: "dkeep", taskId: "keep" }));
    ring.decision(s, decision({ id: "dproject", scope: "project", taskId: null }));
    const settled = { ...plan("confirmed"), id: "p-old", taskIds: ["c0"] };
    s.todos.plans.push(settled, { ...plan("confirmed"), id: "p-live", taskIds: ["c1", "keep"] }, { ...plan("waiting"), id: "p-wait", taskIds: ["c0"] });
    s.todos.leftOut.push({ id: "lo1", text: "x", why: "y", planId: "p-old", at: 1 }, { id: "lo2", text: "x", why: "y", planId: "p-live", at: 1 });
    s.todos.changeSets.push({ id: "cs1", at: 1, finishedTaskId: "c0", changeIds: [], nextUp: "none" });
  });
  expect(store.state().decisions.length).toBe(4);
  store.mutate((s) => {
    s.tasks.push(closedTask("c-extra"));
  });
  const s = store.state();
  expect(s.tasks.some((t) => t.id === "c0")).toBe(false);
  expect(s.decisions.map((d) => d.id).sort()).toEqual(["dc1", "dkeep", "dproject"]);
  expect(s.todos.plans.map((p) => p.id).sort()).toEqual(["p-live", "p-wait"]);
  expect(s.todos.leftOut.map((l) => l.id)).toEqual(["lo2"]);
  expect(s.todos.changeSets).toEqual([]);
  store.dispose();
});

test("pruning keeps a finished task an open item still waits on and drops the next oldest instead", () => {
  const store = new LeadStore(dir, PID, { writeFile: () => {}, writeFileDurable: () => {} });
  store.mutate((s) => {
    for (let i = 0; i < MAX_FINISHED_TASKS_KEPT; i++) s.tasks.push(task({ id: `done-${i}`, state: "done", closedAt: i + 1 }));
    s.tasks.push(task({ id: "item", state: "draft", afterTaskIds: ["done-0"] }));
  });
  store.mutate((s) => {
    s.tasks.push(task({ id: "done-new", state: "done", closedAt: 10_000 }));
  });
  const ids = store.state().tasks.map((t) => t.id);
  expect(ids).toContain("done-0");
  expect(ids).not.toContain("done-1");
  expect(store.state().tasks.filter((t) => t.closedAt !== undefined)).toHaveLength(MAX_FINISHED_TASKS_KEPT);
  store.dispose();
});

test("an over-long decisions array on disk is trimmed on load, oldest first", () => {
  const state = emptyLeadState(PID);
  for (let i = 0; i < MAX_DECISIONS_STORED + 4; i++) state.decisions.push(decision({ id: `d${i}` }));
  seed(JSON.stringify(state));
  const load = loadLeadStore(dir, PID);
  expect(load.kind).toBe("ok");
  if (load.kind !== "ok") return;
  expect(load.state.decisions.length).toBe(MAX_DECISIONS_STORED);
  expect(load.state.decisions[0]!.id).toBe("d4");
  expect(load.trimmed).toEqual([{ field: "decisions", dropped: 4 }]);
});

test("a worker's over-long decision id lists on disk are trimmed on load, not refused", () => {
  const state = emptyLeadState(PID);
  state.workers.push({
    sessionId: "w1", taskId: "t1", tool: "codex", name: "w", branch: null, checkoutKind: "project",
    startedAt: 1, wantRunning: true,
    decisionIdsSent: Array.from({ length: 30 }, (_, i) => `s${i}`),
    decisionIdsSeen: Array.from({ length: MAX_DECISIONS_STORED + 2 }, (_, i) => `d${i}`),
    profile: { checkoutPath: "/c", gitRoots: { common: "/g", worktreeId: "w", branchFamily: "f" } },
  });
  seed(JSON.stringify(state));
  const load = loadLeadStore(dir, PID);
  expect(load.kind).toBe("ok");
  if (load.kind !== "ok") return;
  expect(load.state.workers[0]!.decisionIdsSent).toHaveLength(24);
  expect(load.state.workers[0]!.decisionIdsSeen).toHaveLength(MAX_DECISIONS_STORED);
  expect(load.state.workers[0]!.decisionIdsSeen![0]).toBe("d2");
});

test("an over-long plans array on disk keeps the waiting plan", () => {
  const state = emptyLeadState(PID);
  state.todos.plans.push({ ...plan("waiting"), id: "waiting" });
  for (let i = 0; i < 11; i++) state.todos.plans.push({ ...plan("confirmed"), id: `p${i}` });
  seed(JSON.stringify(state));
  const load = loadLeadStore(dir, PID);
  expect(load.kind).toBe("ok");
  if (load.kind !== "ok") return;
  expect(load.state.todos.plans.length).toBe(10);
  expect(load.state.todos.plans.some((p) => p.id === "waiting")).toBe(true);
});

test("ring.plan never drops a waiting plan while a settled one exists", () => {
  const s = emptyLeadState(PID);
  s.todos.plans.push({ ...plan("waiting"), id: "w" });
  for (let i = 0; i < 9; i++) s.todos.plans.push({ ...plan("replaced"), id: `r${i}` });
  ring.plan(s, { ...plan("waiting"), id: "w2" });
  expect(s.todos.plans.length).toBe(10);
  expect(s.todos.plans.map((p) => p.id)).toContain("w");
  expect(s.todos.plans.map((p) => p.id)).not.toContain("r0");
});

test("a message whose primary task is closed but whose extra task is open is neither evicted nor trimmed", () => {
  const s = emptyLeadState(PID);
  s.tasks.push(closedTask("tc"), openTask("to"));
  ring.userMessage(s, userMsg({ id: "shared", taskId: "tc", binding: "lead", alsoTaskIds: ["to"] }));
  ring.userMessage(s, userMsg({ id: "closed-only", taskId: "tc", binding: "explicit" }));
  while (s.userMessages.length < MAX_USER_MESSAGES) ring.userMessage(s, userMsg({ taskId: "to", binding: "explicit" }));
  ring.userMessage(s, userMsg({ id: "latest", taskId: "to", binding: "explicit" }));
  expect(s.userMessages.length).toBe(MAX_USER_MESSAGES);
  expect(s.userMessages.some((m) => m.id === "shared")).toBe(true);
  expect(s.userMessages.some((m) => m.id === "closed-only")).toBe(false);

  const b = emptyLeadState(PID);
  b.tasks.push(closedTask("tc"), openTask("to"));
  const big = "x".repeat(USER_TEXT_MAX);
  ring.userMessage(b, userMsg({ id: "shared", text: big, taskId: "tc", binding: "lead", alsoTaskIds: ["to"] }));
  for (let i = 0; i < Math.ceil(USER_TEXT_BUDGET / USER_TEXT_MAX) + 2; i++) {
    ring.userMessage(b, userMsg({ text: big, taskId: "tc", binding: "explicit" }));
  }
  expect(b.userMessages[0]!.trimmed).toBeUndefined();
  expect(b.userMessages.some((m) => m.trimmed === true)).toBe(true);
});

test("a plan_ok message of an open task is never trimmed and is evicted last", () => {
  const b = emptyLeadState(PID);
  b.tasks.push(closedTask("tc"), openTask("to"));
  const big = "x".repeat(USER_TEXT_MAX);
  ring.userMessage(b, userMsg({ id: "ok", text: big, via: "plan_ok", taskId: "to", binding: "explicit" }));
  for (let i = 0; i < Math.ceil(USER_TEXT_BUDGET / USER_TEXT_MAX) + 2; i++) {
    ring.userMessage(b, userMsg({ text: big, taskId: "tc", binding: "explicit" }));
  }
  expect(b.userMessages[0]!.id).toBe("ok");
  expect(b.userMessages[0]!.trimmed).toBeUndefined();

  const s = emptyLeadState(PID);
  s.tasks.push(openTask("to"));
  ring.userMessage(s, userMsg({ id: "ok", via: "plan_ok", taskId: "to", binding: "explicit" }));
  while (s.userMessages.length < MAX_USER_MESSAGES) ring.userMessage(s, userMsg({ taskId: null, binding: null }));
  ring.userMessage(s, userMsg({ id: "latest", taskId: "to", binding: "explicit" }));
  expect(s.userMessages.some((m) => m.id === "ok")).toBe(true);
  expect(s.userMessages.length).toBe(MAX_USER_MESSAGES);
});

test("a store with a no-branch task, evidence, a tracker link and a url import survives a save and a load", () => {
  const store = new LeadStore(dir, PID);
  const evidence = { id: "abcdef01", name: "run.log", cited: "out/run.log", bytes: 4, mediaType: "text/plain", at: 2 };
  const goal = {
    id: "g1", title: "Repro", ref: "g1", quote: "q", sourceMessageId: "m1", addedAt: 1, addedAfterStart: false,
    dependsOn: [], proof: { kind: "report" }, state: "done", expects: "e", needsEvidence: true, evidence: [evidence],
  };
  store.mutate((s) => {
    s.tasks.push(task({
      id: "t1", noBranch: true, goals: [goal],
      todos: { source: "user", handPlaced: false, changes: [], link: { url: "https://a.test/issues/1" } },
    } as unknown as Partial<LeadTask>));
    s.todos.imports.push({ url: "https://a.test/issues/1", at: 1, planId: "p1" });
    s.workers.push({
      sessionId: "w1", taskId: "t1", tool: "claude-code", name: "w", branch: null, checkoutKind: "project", startedAt: 1,
      wantRunning: true, profile: { checkoutPath: "C:/project" },
    });
  }, { durable: true });
  store.dispose();
  const load = loadLeadStore(dir, PID);
  expect(load.kind).toBe("ok");
  if (load.kind !== "ok") return;
  const t = load.state.tasks[0]!;
  expect(t.noBranch).toBe(true);
  expect(t.goals[0]!.evidence).toEqual([evidence]);
  expect(t.todos?.link).toEqual({ url: "https://a.test/issues/1" });
  expect(load.state.todos.imports).toEqual([{ url: "https://a.test/issues/1", at: 1, planId: "p1" }]);
  expect(load.state.workers[0]!.profile.gitRoots).toBeUndefined();
});

test("the message behind a live rule for every task is neither evicted nor cut, and one behind an ended rule is", () => {
  const rule = (id: string, sourceMessageId: string, state: "live" | "undone"): LeadDecision => ({
    id, text: "Open a pull request", quote: "open a pull request", sourceMessageId, scope: "project", taskId: null, scopeBy: "lead", state, at: 1,
  });
  const s = emptyLeadState(PID);
  s.tasks.push(closedTask("tc"), openTask("to"));
  s.decisions.push(rule("d1", "live", "live"), rule("d2", "ended", "undone"));
  ring.userMessage(s, userMsg({ id: "live", taskId: "tc", binding: "lead" }));
  ring.userMessage(s, userMsg({ id: "ended", taskId: "tc", binding: "lead" }));
  while (s.userMessages.length < MAX_USER_MESSAGES) ring.userMessage(s, userMsg({ taskId: "to", binding: "explicit" }));
  for (let i = 0; i < 3; i++) ring.userMessage(s, userMsg({ taskId: "to", binding: "explicit" }));
  expect(s.userMessages.length).toBe(MAX_USER_MESSAGES);
  expect(s.userMessages.some((m) => m.id === "live")).toBe(true);
  expect(s.userMessages.some((m) => m.id === "ended")).toBe(false);

  const b = emptyLeadState(PID);
  b.tasks.push(closedTask("tc"));
  b.decisions.push(rule("d1", "live", "live"), rule("d2", "ended", "undone"));
  const big = "x".repeat(USER_TEXT_MAX);
  ring.userMessage(b, userMsg({ id: "live", text: big, taskId: "tc", binding: "lead" }));
  ring.userMessage(b, userMsg({ id: "ended", text: big, taskId: "tc", binding: "lead" }));
  for (let i = 0; i < Math.ceil(USER_TEXT_BUDGET / USER_TEXT_MAX) + 2; i++) {
    ring.userMessage(b, userMsg({ text: big, taskId: "tc", binding: "explicit" }));
  }
  expect(b.userMessages.map((m) => m.trimmed === true).slice(0, 2)).toEqual([false, true]);
});
