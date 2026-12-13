import { afterEach, beforeEach, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createKeyedLock } from "../../src/keyed-lock";
import {
  LeadRefusal,
  MAX_APPROVALS_KEPT,
  MAX_EVIDENCE_KEPT,
  MAX_HISTORY_PER_TASK,
  MAX_NEEDS_YOU_KEPT,
  MAX_PAST_LEAD_SESSIONS,
  MAX_USER_MESSAGES,
  type LeadApproval,
  type LeadEvidence,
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
    allowedCommands: [],
    approvedCommands: [],
    plan: { steps: [] },
    stall: { noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] },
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
    id: uid(), taskId: "t", kind: "worker_prompt", command: "bun test", commandExact: true,
    hard: false, createdAt: 1, state,
  };
}

function needs(resolved: boolean): LeadNeedsYou {
  return { id: uid(), taskId: null, kind: "stuck", since: 1, ...(resolved ? { resolvedAt: 2 } : {}) };
}

function evidence(): LeadEvidence {
  return {
    id: uid(), taskId: "t", kind: "proof", sha: "a".repeat(40), cleanTree: true, command: "bun test",
    exitCode: 0, outputTail: "", shell: "bash", startedAt: 1, finishedAt: 2,
  };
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

test("1,000 appends of each kind, then a reload, gives ok", () => {
  // Disk writes are captured rather than performed: 1,000 real writes of a full store would measure the filesystem.
  let last = "";
  const store = new LeadStore(dir, PID, { writeFile: (_p, d) => { last = d; } });
  const t = task();
  store.mutate((s) => { s.tasks.push(t); });
  for (let i = 0; i < 1000; i++) {
    store.mutate((s) => {
      const row = s.tasks[0]!;
      ring.history(row, { id: uid(), at: i, kind: "plan_changed", text: `e${i}` });
      ring.pastLead(s, `lead-${i}`);
      ring.approval(s, approval(i % 2 ? "open" : "denied"));
      ring.needsYou(s, needs(i % 2 === 0));
      ring.evidence(s, evidence());
      ring.userMessage(s, userMsg({ text: `m${i}`, taskId: t.id, binding: "explicit" }));
    });
  }
  const s = store.state();
  expect(s.tasks[0]!.history.length).toBe(MAX_HISTORY_PER_TASK);
  expect(s.tasks[0]!.historyDropped).toBe(1000 - MAX_HISTORY_PER_TASK);
  expect(s.pastLeadSessionIds.length).toBe(MAX_PAST_LEAD_SESSIONS);
  expect(s.approvals.length).toBeLessThanOrEqual(MAX_APPROVALS_KEPT);
  expect(s.needsYou.length).toBeLessThanOrEqual(MAX_NEEDS_YOU_KEPT);
  expect(s.evidence.length).toBeLessThanOrEqual(MAX_EVIDENCE_KEPT);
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
  store.mutate((s) => { s.tasks[0]!.busy = { op: "integrate", attemptId: "a1", since: 1 }; }, { durable: true });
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
async function claim(s: Svc, taskId: string, op: "integrate" | "start_worker", attemptId: string): Promise<void> {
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
  await claim(s, t.id, "integrate", "a1");
  let code: string | undefined;
  try { await claim(s, t.id, "start_worker", "a2"); } catch (e) { code = (e as LeadRefusal).code; }
  expect(code).toBe("TASK_BUSY");
  expect(s.store.state().tasks[0]!.busy?.attemptId).toBe("a1");
});

test("the commit step re-reads the task: a task cancelled during work is not marked merged", async () => {
  const s = svc();
  const t = task();
  s.store.mutate((d) => { d.tasks.push(t); });
  await claim(s, t.id, "integrate", "a1");
  await s.withLock(PID, async () => { s.store.mutate((d) => { d.tasks[0]!.state = "cancelled"; delete d.tasks[0]!.busy; }); });
  const committed = await s.withLock(PID, async () =>
    s.store.mutate((d) => {
      const row = d.tasks.find((x) => x.id === t.id)!;
      if (row.busy?.attemptId !== "a1" || row.state === "cancelled") return false;
      row.integration = { base: "main", state: "merged" };
      return true;
    }),
  );
  expect(committed).toBe(false);
  expect(s.store.state().tasks[0]!.integration).toBeUndefined();
});

test("the lock is not held across git", async () => {
  const s = svc();
  const a = task();
  const b = task();
  s.store.mutate((d) => { d.tasks.push(a, b); });
  let releaseGit!: () => void;
  const git = new Promise<void>((r) => { releaseGit = r; });
  await claim(s, a.id, "integrate", "a1");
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
    sessionId: uid(), taskId: "t-open", goalIds: [], tool: "claude-code", name: "W", branch: null,
    checkoutKind: "managed-worktree", startedAt: 1, wantRunning: false,
    profile: { allowedCommands: [], routineGitBase: "main", checkoutPath: "/w", gitRoots: { common: "/c", worktreeId: "w", branchFamily: "f" } },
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

test("ring.worker still makes room when every row is running", () => {
  const state = emptyLeadState(PID);
  for (let i = 0; i < 200; i++) state.workers.push(worker({ wantRunning: true }));
  const first = state.workers[0]!;
  ring.worker(state, worker({ wantRunning: true }));
  expect(state.workers).toHaveLength(200);
  expect(state.workers).not.toContain(first);
});

test("workers of a task the store has pruned go with it", () => {
  const store = new LeadStore(dir, PID, { writeFile: () => {}, writeFileDurable: () => {} });
  store.mutate((d) => {
    for (let i = 0; i < 120; i++) d.tasks.push(task({ id: `done-${i}`, state: "done", closedAt: i + 1 }));
    d.workers.push(worker({ taskId: "done-0" }), worker({ taskId: "done-119" }));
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
