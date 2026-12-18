import { afterEach, expect, test } from "bun:test";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LeadRefusal } from "../../src/lead/contracts";
import { parseMessage } from "../../src/protocol";
import { BUS_SESSION_ROW_KEYS } from "../../src/session-bus/request-policy";
import { SessionManager } from "../../src/session-manager";
import { WorktreeError, WorktreeManager } from "../../src/worktrees/worktree-manager";
import { sessionFixture } from "./session-fixture";

let cleanups: Array<() => void> = [];
afterEach(() => {
  for (const c of cleanups) c();
  cleanups = [];
});
function fixture(...args: Parameters<typeof sessionFixture>) {
  const f = sessionFixture(...args);
  cleanups.push(f.cleanup);
  return f;
}

function persisted(root: string): Array<Record<string, unknown>> {
  return JSON.parse(readFileSync(join(root, "agents", "p", "sessions.json"), "utf8")).sessions;
}

test("leadRole and leadTaskId are on the entry before the first flush", async () => {
  const f = fixture();
  const lead = f.manager.create("Lead", { tool: "claude-code", mode: "chat", leadRole: "lead" });
  const worker = await f.manager.create("Worker", {
    tool: "claude-code", mode: "chat", isolation: "worktree", leadWorker: { taskId: "t1", branch: "orchestrator/a/b" },
  });
  f.manager.flushNow();
  const rows = persisted(f.root);
  expect(rows.find((r) => r.id === lead.id)).toMatchObject({ role: "lead" });
  expect(rows.find((r) => r.id === lead.id)?.leadTaskId).toBeUndefined();
  expect(rows.find((r) => r.id === worker.id)).toMatchObject({ leadTaskId: "t1" });
  expect(rows.find((r) => r.id === worker.id)?.role).toBeUndefined();
  expect(() => f.manager.create("Both", { leadRole: "lead", leadWorker: { taskId: "t", branch: "x/y/z" } })).toThrow();
});

test("a session:create spec from the wire cannot set leadRole", () => {
  const parsed = parseMessage(JSON.stringify({
    id: crypto.randomUUID(), timestamp: 1, type: "session:create", requestId: "r", name: "x", leadRole: "lead",
    leadWorker: { taskId: "t", branch: "b" }, role: "lead", leadTaskId: "t",
  }));
  expect(parsed).not.toBeNull();
  expect(parsed).not.toHaveProperty("leadRole");
  expect(parsed).not.toHaveProperty("leadWorker");
  expect(parsed).not.toHaveProperty("role");
  expect(parsed).not.toHaveProperty("leadTaskId");
});

test("a lead worker's row persists no chat mode", async () => {
  const f = fixture();
  const other = f.manager.create("Other", { tool: "claude-code", mode: "chat" });
  f.manager.setSessionConfig(other.id, "mode", "auto");
  const claude = await f.manager.create("W", {
    tool: "claude-code", mode: "chat", isolation: "worktree", leadWorker: { taskId: "t1", branch: "orchestrator/a/b" },
  });
  expect(f.manager.chatModeOf(claude.id)).toBeUndefined();
  const lead = f.manager.create("L", { tool: "claude-code", mode: "chat", leadRole: "lead" });
  expect(f.manager.chatModeOf(lead.id)).toBeUndefined();
});

test("a worker and a lead drop the last-used mode other chats left behind", async () => {
  const f = fixture();
  const other = f.manager.create("Other", { tool: "codex", mode: "chat" });
  f.manager.setSessionConfig(other.id, "mode", "full-access");
  const codexWorker = await f.manager.create("W", {
    tool: "codex", mode: "chat", isolation: "worktree", leadWorker: { taskId: "t1", branch: "orchestrator/a/b" },
  });
  expect(f.manager.chatModeOf(codexWorker.id)).toBeUndefined();
});

test("toWire carries role and leadTaskId", async () => {
  const f = fixture();
  const lead = f.manager.create("Lead", { tool: "claude-code", mode: "chat", leadRole: "lead" });
  const worker = await f.manager.create("W", {
    tool: "claude-code", mode: "chat", isolation: "worktree", leadWorker: { taskId: "t1", branch: "orchestrator/a/b" },
  });
  expect(f.manager.get(lead.id)).toMatchObject({ role: "lead" });
  expect(f.manager.get(worker.id)).toMatchObject({ leadTaskId: "t1" });
  const plain = f.manager.create("Plain");
  expect(f.manager.get(plain.id)).not.toHaveProperty("role");
  expect(f.manager.get(plain.id)).not.toHaveProperty("leadTaskId");
});

test("a damaged persisted role stays contained as unreadable", async () => {
  const f = fixture();
  const dir = join(f.root, "agents", "p");
  const { mkdirSync } = await import("node:fs");
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "sessions.json"), JSON.stringify({
    version: 1,
    sessions: [{ id: "a", name: "A", archived: false, role: 7 }, { id: "b", name: "B", archived: false, leadTaskId: "" }],
  }));
  const rows = await SessionManager.readPersisted(f.root, "p", true);
  expect(rows).toHaveLength(2);
  const m = new SessionManager({
    projectId: "p", projectPath: f.root, storeDir: f.root, terminalManager: { has: () => false } as never,
    agentSpec: { command: "claude", name: "claude-code" }, sendMessage: () => {},
  });
  expect(m.get("a")).toMatchObject({ role: "unreadable" });
  expect(m.get("b")).toMatchObject({ leadTaskId: "unreadable" });
});

test("lead-fields-not-on-bus-rows", () => {
  expect(BUS_SESSION_ROW_KEYS as readonly string[]).not.toContain("role");
  expect(BUS_SESSION_ROW_KEYS as readonly string[]).not.toContain("leadTaskId");
});

test("startGuard refuses an internal start", () => {
  const f = fixture({ startGuard: (entry) => (entry.role === "lead" ? { code: "LEAD_ROW_LOCKED", message: "no" } : null) });
  const lead = f.manager.create("Lead", { tool: "claude-code", mode: "chat", leadRole: "lead" });
  let caught: unknown;
  try {
    void f.manager.start(lead.id);
  } catch (error) {
    caught = error;
  }
  expect(caught).toBeInstanceOf(LeadRefusal);
  expect((caught as LeadRefusal).code).toBe("LEAD_ROW_LOCKED");
});

test("a lead worker's delete leaves its copy unless removeCheckout is true", async () => {
  const f = fixture();
  const worker = await f.manager.create("W", {
    tool: "claude-code", mode: "chat", isolation: "worktree", leadWorker: { taskId: "t1", branch: "orchestrator/a/b" },
  });
  const checkoutId = f.manager.get(worker.id)!.checkoutId!;
  expect(await f.manager.delete(worker.id)).toBe(true);
  expect(f.manager.get(worker.id)).toBeUndefined();
  const kept = await f.store.get(checkoutId);
  expect(kept).toMatchObject({ leadOwnerTaskId: "t1", sessionId: null });
});

test("prepareForSession with a branch skips nextBranch and validates the name", async () => {
  const abDir = mkdtempSync(join(tmpdir(), "antgrid-lead-branch-"));
  const repo = mkdtempSync(join(tmpdir(), "antgrid-lead-repo-"));
  cleanups.push(() => { rmSync(abDir, { recursive: true, force: true }); rmSync(repo, { recursive: true, force: true }); });
  const git = async (...args: string[]) => {
    const proc = Bun.spawn(["git", ...args], { cwd: repo, stdout: "pipe", stderr: "pipe" });
    await proc.exited;
  };
  writeFileSync(join(repo, "a.txt"), "x");
  await git("init");
  await git("config", "user.email", "t@t");
  await git("config", "user.name", "t");
  await git("add", ".");
  await git("commit", "-m", "init");
  const manager = new WorktreeManager({ abDir });
  const record = await manager.prepareForSession({
    projectId: "proj", repoPath: repo, sessionId: "s1", branch: "orchestrator/task/limiter", leadOwnerTaskId: "t1",
  });
  expect(record.branch).toBe("orchestrator/task/limiter");
  expect(record.leadOwnerTaskId).toBe("t1");
  const again = manager.prepareForSession({ projectId: "proj", repoPath: repo, sessionId: "s2", branch: "orchestrator/task/limiter" });
  await expect(again).rejects.toBeInstanceOf(WorktreeError);
  await expect(again).rejects.toMatchObject({ code: "WORKTREE_CONFLICT" });
  const bad = manager.prepareForSession({ projectId: "proj", repoPath: repo, sessionId: "s3", branch: "bad..name" });
  await expect(bad).rejects.toMatchObject({ code: "WORKTREE_CONFLICT" });
}, 30000);

test("a lead worker with no branch runs shared in the project folder, and a branch still needs its own worktree", () => {
  const f = fixture();
  const w = f.manager.create("Reader", { tool: "claude-code", mode: "chat", isolation: "shared", leadWorker: { taskId: "t1" } });
  expect(f.manager.get(w.id)).toMatchObject({ leadTaskId: "t1", checkoutId: "main" });
  expect(() => f.manager.create("Bad", { tool: "claude-code", mode: "chat", isolation: "shared", leadWorker: { taskId: "t1", branch: "orchestrator/a/b" } }))
    .toThrow("needs its own worktree");
});
