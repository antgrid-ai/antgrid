import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setMemoryLaunchGate } from "../src/agent-host";
import type { SessionEntry } from "../src/protocol";
import { SessionManager } from "../src/session-manager";
import { persisted, runtimeFixture } from "./lead/session-fixture";

const TASK = "t1";
const CONVERSATION = "conversation-1";

type Fixture = ReturnType<typeof runtimeFixture>;
type Options = NonNullable<Parameters<typeof runtimeFixture>[0]>;

let cleanups: Array<() => void> = [];
afterEach(() => {
  for (const c of cleanups.reverse()) c();
  cleanups = [];
});

function fixture(o: Options = {}): Fixture {
  const f = runtimeFixture(o);
  cleanups.push(f.cleanup);
  return f;
}

interface Mine {
  id: string;
  folder: string;
}

/** A session of the user's with a conversation to continue. */
async function mine(
  f: Fixture,
  o: { mode?: "terminal" | "chat"; running?: boolean; place?: "folder" | "copy"; tool?: string; approvalPolicy?: "bypass"; conversation?: false; transcript?: string; followsConfig?: true } = {},
): Promise<Mine> {
  const { mode = "terminal", running = true, place = "folder", tool = "claude-code", approvalPolicy } = o;
  const s: SessionEntry = await f.manager.create("Mine", {
    ...(o.followsConfig ? {} : { tool }), mode, ...(approvalPolicy ? { approvalPolicy } : {}), ...(place === "copy" ? { isolation: "worktree" as const } : {}),
  } as never);
  if (o.conversation !== false) {
    f.conversations.add(CONVERSATION);
    f.manager.setAgentSession(s.id, CONVERSATION, o.transcript);
  }
  if (running) {
    await f.manager.start(s.id);
    await until(() => f.alive(s.id).length === 1, "the session to run");
  }
  f.order.length = 0;
  f.chats.length = 0;
  const folder = place === "copy" ? (await f.store.get(s.checkoutId!))!.path : f.root;
  return { id: s.id, folder };
}

const handOver = (f: Fixture, s: Mine, record: () => Promise<void> = async () => {}): Promise<void> =>
  f.manager.handOverToLead(s.id, TASK, s.folder, async () => {
    f.order.push("record");
    await record();
  });

const saved = (f: Fixture, id: string): Record<string, any> => {
  f.manager.flushNow();
  return persisted(f.root).find((r) => r.id === id)!;
};

/** The session is the user's, in memory and on disk, with its conversation. */
function isMine(f: Fixture, id: string): void {
  for (const row of [f.manager.get(id)!, saved(f, id)] as Record<string, any>[]) {
    expect(row.leadTaskId).toBeUndefined();
    expect(row.leadHandedOver).toBeUndefined();
    expect(row.agentSessionId).toBe(CONVERSATION);
  }
}

/** Nothing happened to a running session: the same run is alive, in its own mode. */
function untouched(f: Fixture, id: string, runId: string | undefined, mode = "terminal"): void {
  expect(runId).toBeDefined();
  expect(f.manager.hookRunId(id)).toBe(runId);
  expect(f.order).toEqual([]);
  expect(f.alive(id)).toHaveLength(1);
  expect(f.manager.get(id)).toMatchObject({ running: true, mode });
  expect(f.manager.get(id)!.leadHandedOver).toBeUndefined();
}

async function until(pred: () => boolean, what: string): Promise<void> {
  const deadline = Date.now() + 3000;
  while (!pred()) {
    if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}`);
    await new Promise((r) => setTimeout(r, 2));
  }
}

/** Something a runtime waits at until the test opens it. */
function gate() {
  const { promise, resolve: open, reject: fail } = Promise.withResolvers<void>();
  const g = { reached: false, open: () => open(), fail: () => fail(new Error("the agent did not start")), wait: () => { g.reached = true; return promise; } };
  return g;
}

/** Waits until `work` is held at the gate; work that ended before it got there says why. */
async function held(g: { reached: boolean }, work: Promise<unknown>, what: string): Promise<void> {
  let early: PromiseSettledResult<unknown> | undefined;
  void settled(work).then((r) => { early = r; });
  await until(() => g.reached || early !== undefined, what);
  if (!g.reached) throw early?.status === "rejected" ? early.reason : new Error(`ended before ${what}`);
}

/** Runs to the end whatever it answers, so a refusal nobody has looked at yet is not an unhandled one. */
const settled = (p: Promise<unknown>): Promise<PromiseSettledResult<unknown>> => Promise.allSettled([p]).then(([r]) => r!);

const marked = (over: Record<string, unknown> = {}): Record<string, unknown> => ({
  id: "m", name: "Mine", archived: false, tool: "claude-code", mode: "chat", agentSessionId: CONVERSATION,
  leadTaskId: TASK, leadHandedOver: true, ...over,
});

const start = async (f: Fixture, id: string): Promise<void> => { await f.manager.start(id); };

describe("a session whose conversation cannot be continued is refused and keeps running", () => {
  const refused = async (f: Fixture, s: Mine): Promise<void> => {
    const runId = f.manager.hookRunId(s.id);
    await expect(handOver(f, s)).rejects.toMatchObject({ code: "HAND_OVER_NO_CONVERSATION" });
    expect(f.manager.handOverRefusal(s.id, s.folder)?.code).toBe("HAND_OVER_NO_CONVERSATION");
    untouched(f, s.id, runId);
  };

  test("it has reported none", async () => {
    const f = fixture();
    await refused(f, await mine(f, { conversation: false }));
  });

  test("the agent's store no longer holds it", async () => {
    const f = fixture();
    const s = await mine(f);
    f.conversations.delete(CONVERSATION);
    await refused(f, s);
  });

  describe("Claude, which looks only in the place named after the folder", () => {
    /** The Claude store of this test alone, and where it keeps the conversations of a folder. */
    const claudeStore = () => {
      const home = mkdtempSync(join(tmpdir(), "antgrid-claude-home-"));
      const before = process.env.CLAUDE_CONFIG_DIR;
      process.env.CLAUDE_CONFIG_DIR = home;
      cleanups.push(() => {
        if (before === undefined) delete process.env.CLAUDE_CONFIG_DIR;
        else process.env.CLAUDE_CONFIG_DIR = before;
        rmSync(home, { recursive: true, force: true });
      });
      return (folder: string): string => {
        const dir = join(home, "projects", resolve(folder).replace(/[^a-zA-Z0-9]/g, "-"));
        mkdirSync(dir, { recursive: true });
        const path = join(dir, `${CONVERSATION}.jsonl`);
        writeFileSync(path, "{}\n");
        return path;
      };
    };

    test("the recorded transcript is missing", async () => {
      claudeStore();
      const f = fixture({ realStore: true });
      await refused(f, await mine(f, { transcript: join(f.root, "gone.jsonl") }));
    });

    test("no transcript is recorded and there is no file", async () => {
      claudeStore();
      const f = fixture({ realStore: true });
      await refused(f, await mine(f));
    });

    test("the transcript belongs to a subfolder the chat does not run in", async () => {
      const keep = claudeStore();
      const f = fixture({ realStore: true });
      await refused(f, await mine(f, { transcript: keep(join(f.root, "packages", "app")) }));
    });

    test("one kept for the folder itself is accepted, recorded or not", async () => {
      const keep = claudeStore();
      const f = fixture({ realStore: true });
      const transcript = keep(f.root);
      const recorded = await mine(f, { transcript });
      const unrecorded = await mine(f);
      expect(f.manager.handOverRefusal(recorded.id, f.root)).toBeNull();
      expect(f.manager.handOverRefusal(unrecorded.id, f.root)).toBeNull();
    });
  });
});

describe("a session that is not free is refused", () => {
  const refused = async (f: Fixture, s: Mine): Promise<void> => {
    expect(f.manager.handOverRefusal(s.id, s.folder)?.code).toBe("HAND_OVER_SESSION_BUSY");
    await expect(handOver(f, s)).rejects.toMatchObject({ code: "HAND_OVER_SESSION_BUSY" });
    expect(f.order).not.toContain("record");
    expect(f.manager.get(s.id)!.leadHandedOver).toBeUndefined();
  };

  test("being deleted", async () => {
    const f = fixture();
    const s = await mine(f, { place: "copy" });
    const stopping = gate();
    f.hooks.stop = stopping.wait;
    const deleted = settled(Promise.resolve(f.manager.delete(s.id)));
    await until(() => stopping.reached, "the delete to stop it");
    await refused(f, s);
    stopping.open();
    await deleted;
  });

  test("a fork whose new conversation is not known yet, or that could not be migrated", async () => {
    const f = fixture({ saved: [
      { id: "fork", name: "Fork", archived: false, tool: "claude-code", conversationStart: "fork", forkSourceSessionId: "source", agentSessionId: CONVERSATION },
      { id: "unmigrated", name: "Fork", archived: false, tool: "claude-code", forkNativeMigrationError: true, agentSessionId: CONVERSATION },
    ] });
    f.conversations.add(CONVERSATION);
    for (const id of ["fork", "unmigrated"]) await refused(f, { id, folder: f.root });
  });

  test("its copy is still being set up", async () => {
    const f = fixture({ opts: { checkoutSetupPolicy: () => ({ declares: true, startAgent: "afterSetup" }), runCheckoutSetup: () => {} } });
    await refused(f, await mine(f, { place: "copy", running: false }));
  });

  test("its terminal is still being prepared", async () => {
    const preparing = gate();
    const f = fixture();
    const s = await mine(f, { running: false });
    const runtime = (f.manager as unknown as { opts: { agentRuntime: Record<string, unknown> } }).opts.agentRuntime;
    const prepare = runtime.prepareTerminal as (r: unknown) => unknown;
    runtime.prepareTerminal = async (r: unknown) => {
      await preparing.wait();
      return prepare(r);
    };
    const started = settled(Promise.resolve(f.manager.start(s.id)));
    await refused(f, s);
    preparing.open();
    await started;
  });

  test("a scheduled run is under way on it", async () => {
    const f = fixture();
    const run = await f.manager.prepareScheduledSession({
      scheduleId: "schedule", name: "Nightly", agentId: "claude-code", mode: "chat", approvalPolicy: "default", workspace: "shared",
    } as never, async () => {});
    const id = (run as unknown as { sessionId: string }).sessionId;
    f.conversations.add(CONVERSATION);
    f.manager.setAgentSession(id, CONVERSATION);
    await refused(f, { id, folder: f.root });
  });

  test("the project is closing", async () => {
    const f = fixture();
    const s = await mine(f);
    await f.manager.close();
    await refused(f, s);
  });
});

test("a session that is not the user's, not there, or not on an agent that can work for it is refused", async () => {
  const row = (id: string, over: Record<string, unknown>) =>
    ({ id, name: id, archived: false, tool: "claude-code", agentSessionId: CONVERSATION, ...over });
  const f = fixture({ saved: [
    row("lead", { role: "lead" }), row("worker", { leadTaskId: TASK }), row("handed over", { mode: "chat", leadTaskId: TASK, leadHandedOver: true }),
    row("archived", { archived: true }), row("custom", { command: "my-agent" }), row("terminal only", { tool: "kimi" }), row("unknown", { tool: "nope" }),
  ] });
  f.conversations.add(CONVERSATION);
  const codes = Object.fromEntries(["lead", "worker", "handed over", "archived", "nobody", "custom", "terminal only", "unknown"]
    .map((id) => [id, f.manager.handOverRefusal(id, f.root)?.code]));
  expect(codes).toEqual({
    lead: "HAND_OVER_TAKEN", worker: "HAND_OVER_TAKEN", "handed over": "HAND_OVER_TAKEN",
    archived: "HAND_OVER_NO_SESSION", nobody: "HAND_OVER_NO_SESSION",
    custom: "TOOL_NOT_WORKER_CAPABLE", "terminal only": "TOOL_NOT_WORKER_CAPABLE", unknown: "TOOL_NOT_WORKER_CAPABLE",
  });
});

describe("the restart", () => {
  test("a terminal session stops once and comes back once as a chat, marked on disk before it starts", async () => {
    const f = fixture();
    const s = await mine(f);
    let atRecord: Record<string, any> | undefined;
    await handOver(f, s, async () => { atRecord = saved(f, s.id); });
    expect(f.order).toEqual([`stop:${s.id}`, "record", `chat:${s.id}`]);
    expect(atRecord!.leadHandedOver).toBeUndefined();
    expect(atRecord!.mode).toBe("terminal");
    expect(f.chats[0]!.resumeId).toBe(CONVERSATION);
    expect(f.chats[0]!.initialPrompt).toBeUndefined();
    expect(f.chats[0]!.saved).toMatchObject({ mode: "chat", leadTaskId: TASK, leadHandedOver: true });
    expect(f.alive(s.id)).toEqual(["chat"]);
    expect(f.manager.get(s.id)).toMatchObject({ running: true, mode: "chat", leadTaskId: TASK, leadHandedOver: true });
  });

  test("a session already in chat restarts once", async () => {
    const f = fixture();
    const s = await mine(f, { mode: "chat" });
    await handOver(f, s);
    expect(f.order).toEqual([`stop:${s.id}`, "record", `chat:${s.id}`]);
    expect(f.chats[0]!.resumeId).toBe(CONVERSATION);
    expect(f.alive(s.id)).toEqual(["chat"]);
  });

  test("a stopped session is started", async () => {
    const f = fixture();
    const s = await mine(f, { running: false });
    await handOver(f, s);
    expect(f.order).toEqual(["record", `chat:${s.id}`]);
    expect(f.manager.get(s.id)).toMatchObject({ running: true, leadHandedOver: true });
  });

  test("a stop that never finishes leaves it the user's, with nothing recorded", async () => {
    const f = fixture({ opts: { teardownTimeoutMs: 20 } });
    const s = await mine(f);
    f.hooks.stop = () => new Promise(() => {});
    await expect(handOver(f, s)).rejects.toMatchObject({ code: "HAND_OVER_FAILED" });
    expect(f.order).toEqual([`stop:${s.id}`]);
    expect(f.manager.get(s.id)!.mode).toBe("terminal");
    isMine(f, s.id);
  });

  test("a record that cannot be written leaves it stopped, in its own mode", async () => {
    const f = fixture();
    const s = await mine(f);
    const cause = new Error("disk full");
    await expect(handOver(f, s, async () => { throw cause; })).rejects.toBe(cause);
    expect(f.order).toEqual([`stop:${s.id}`, "record"]);
    expect(f.manager.get(s.id)).toMatchObject({ running: false, mode: "terminal" });
    isMine(f, s.id);
  });

  test("one the user starts again while the worker is recorded stays theirs, running", async () => {
    const f = fixture();
    const s = await mine(f);
    await expect(handOver(f, s, () => start(f, s.id))).rejects.toMatchObject({ code: "HAND_OVER_SESSION_BUSY" });
    expect(f.alive(s.id)).toEqual(["terminal"]);
    isMine(f, s.id);
  });

  test("a conversation that disappears during the stop, or while the worker is recorded, is never started empty", async () => {
    for (const during of ["stop", "record"] as const) {
      const f = fixture();
      const s = await mine(f);
      const lose = (): void => { f.conversations.delete(CONVERSATION); };
      if (during === "stop") f.hooks.stop = lose;
      await expect(handOver(f, s, async () => { lose(); })).rejects.toMatchObject({ code: "HAND_OVER_NO_CONVERSATION" });
      expect(f.order).toEqual(during === "stop" ? [`stop:${s.id}`] : [`stop:${s.id}`, "record"]);
      expect(f.alive(s.id)).toEqual([]);
      expect(f.manager.get(s.id)!.mode).toBe("terminal");
      isMine(f, s.id);
    }
  });

  test("a start that fails leaves it stopped, in chat, with its conversation", async () => {
    const f = fixture();
    const s = await mine(f);
    f.hooks.chatStart = () => { throw new Error("no such thread"); };
    await expect(handOver(f, s)).rejects.toMatchObject({ code: "HAND_OVER_FAILED" });
    expect(f.chats).toHaveLength(1);
    expect(f.alive(s.id)).toEqual([]);
    expect(f.manager.get(s.id)).toMatchObject({ running: false, mode: "chat" });
    isMine(f, s.id);
  });
});

describe("a marked session starts only as the conversation it had", () => {
  test("with its conversation it does", async () => {
    const f = fixture({ saved: [marked()] });
    f.conversations.add(CONVERSATION);
    await start(f, "m");
    expect(f.chats.map((c) => c.resumeId)).toEqual([CONVERSATION]);
  });

  for (const [what, row, held] of [
    ["without a conversation id", marked({ agentSessionId: undefined }), true],
    ["when the agent's store lost it", marked(), false],
    ["in a terminal", marked({ mode: "terminal" }), true],
  ] as const) {
    test(`${what} it does not`, async () => {
      const f = fixture({ saved: [row] });
      if (held) f.conversations.add(CONVERSATION);
      await expect(start(f, "m")).rejects.toBeDefined();
      expect(f.order).toEqual([]);
      expect(f.manager.get("m")!.running).toBe(false);
    });
  }

  test("when the transcript Claude recorded is gone it does not", async () => {
    const f = fixture({ realStore: true, saved: [marked({ agentTranscriptPath: join(tmpdir(), "antgrid-none", "gone.jsonl") })] });
    await expect(start(f, "m")).rejects.toBeDefined();
    expect(f.order).toEqual([]);
  });

  test("a mark that was damaged on disk still counts, and one with no task does not", () => {
    for (const damaged of [false, null, 0, "yes", {}]) {
      const f = fixture({ saved: [marked({ leadHandedOver: damaged })] });
      expect(f.manager.get("m")).toMatchObject({ leadTaskId: TASK, leadHandedOver: true });
    }
    const lone = fixture({ saved: [marked({ leadTaskId: undefined })] });
    expect(lone.manager.get("m")!.leadHandedOver).toBeUndefined();
    const plain = fixture({ saved: [marked({ leadHandedOver: undefined })] });
    expect(plain.manager.get("m")!.leadHandedOver).toBeUndefined();
  });
});

test("a session on the project's own agent stays with that agent", async () => {
  const f = fixture({ saved: [{ id: "plain", name: "Mine", archived: false, agentSessionId: CONVERSATION }] });
  f.conversations.add(CONVERSATION);
  await handOver(f, { id: "plain", folder: f.root });
  await f.manager.releaseFromLead("plain", { restart: true });
  expect(f.chats.map((c) => [c.tool, c.resumeId])).toEqual([["claude-code", CONVERSATION], ["claude-code", CONVERSATION]]);
});

test("a session that follows its own copy's agent is checked and restarted as that agent", async () => {
  const f = fixture({ opts: { knownAgentSpec: (id) => (id === "main" ? undefined : { command: "codex", name: "codex" }) } });
  const s = await mine(f, { place: "copy", running: false, followsConfig: true });
  expect(f.manager.get(s.id)!.agentKey).toBe("codex");
  await handOver(f, s);
  expect(f.chats.map((c) => [c.tool, c.resumeId])).toEqual([["codex", CONVERSATION]]);
  expect(saved(f, s.id).tool).toBe("codex");
});

test("a chat with no agent of its own is handed over as the agent it runs, not the project's", async () => {
  const f = fixture();
  const s = await mine(f, { mode: "chat", followsConfig: true });
  await f.manager.stop(s.id);
  await f.manager.start(s.id);
  const ran = f.chats[0]!.tool;
  expect(ran).not.toBe("claude-code");
  await handOver(f, s);
  expect(f.chats).toHaveLength(2);
  expect(f.chats[1]).toMatchObject({ tool: ran, resumeId: CONVERSATION });
  expect(f.manager.get(s.id)!.agentKey).toBe(ran);
  expect(saved(f, s.id).tool).toBe(ran);
});

test("a project that is not open shows the mark too", async () => {
  const f = fixture({ saved: [marked()] });
  expect(await SessionManager.readPersisted(f.root, "p")).toMatchObject([{ leadTaskId: TASK, leadHandedOver: true }]);
});

test("with the orchestrator off every handed-over session is given back at once, and its own agents are left", () => {
  const f = fixture({ saved: [marked(), marked({ id: "worker", leadHandedOver: undefined })] });
  f.manager.releaseAllFromLead();
  const rows = Object.fromEntries(persisted(f.root).map((r) => [r.id, r]));
  expect(rows.m).toMatchObject({ agentSessionId: CONVERSATION, mode: "chat" });
  expect(rows.m!.leadTaskId).toBeUndefined();
  expect(rows.m!.leadHandedOver).toBeUndefined();
  expect(rows.worker!.leadTaskId).toBe(TASK);
});

test("the user's chat mode and permission setting come back unchanged", async () => {
  const f = fixture();
  const s = await mine(f, { mode: "chat", approvalPolicy: "bypass" });
  f.manager.setSessionConfig(s.id, "mode", "plan");
  f.manager.setSessionConfig(s.id, "model", "opus");
  await handOver(f, s);
  expect(f.chats[0]!.config).toEqual({ model: "opus" });
  f.manager.setSessionConfig(s.id, "mode", "acceptEdits");
  f.manager.setSessionConfig(s.id, "effort", "high");
  expect(saved(f, s.id).config).toEqual({ mode: "plan", model: "opus", effort: "high" });
  await f.manager.releaseFromLead(s.id, { restart: true });
  expect(f.chats[1]).toMatchObject({ resumeId: CONVERSATION, config: { mode: "plan", model: "opus", effort: "high" }, approvalPolicy: "bypass" });
  expect(f.alive(s.id)).toEqual(["chat"]);
  isMine(f, s.id);
});

describe("releaseFromLead", () => {
  test("a running session that is not handed over is left alone", async () => {
    const f = fixture();
    const s = await mine(f);
    const runId = f.manager.hookRunId(s.id);
    await f.manager.releaseFromLead(s.id, { restart: true });
    untouched(f, s.id, runId);
    await f.manager.releaseFromLead("nobody", { restart: true });
  });

  test("a stop that never finishes still gives it back, and does not start a second run", async () => {
    const f = fixture({ opts: { teardownTimeoutMs: 20 } });
    const s = await mine(f);
    await handOver(f, s);
    f.hooks.stop = () => new Promise(() => {});
    await f.manager.releaseFromLead(s.id, { restart: true });
    expect(f.chats).toHaveLength(1);
    isMine(f, s.id);
  });
});

describe("a hand over and another switch of the same session", () => {
  test("asked during a mode switch: refused, and the switch ends as it would have", async () => {
    const f = fixture();
    const s = await mine(f);
    const stopping = gate();
    f.hooks.stop = stopping.wait;
    const switched = f.manager.setMode(s.id, "chat");
    await until(() => stopping.reached, "the switch to stop it");
    await expect(handOver(f, s)).rejects.toMatchObject({ code: "HAND_OVER_SESSION_BUSY" });
    stopping.open();
    await switched;
    expect(f.order).toEqual([`stop:${s.id}`, `chat:${s.id}`]);
    expect(f.alive(s.id)).toEqual(["chat"]);
    isMine(f, s.id);
  });

  test("asked during a restart for Memory: refused, and the restart ends as it would have", async () => {
    cleanups.push(setMemoryLaunchGate(() => true));
    const f = fixture();
    f.withholdMemory();
    const s = await mine(f);
    const stopping = gate();
    f.hooks.stop = stopping.wait;
    const restarted = f.manager.restartForMemory(s.id);
    await until(() => stopping.reached, "the restart to stop it");
    await expect(handOver(f, s)).rejects.toMatchObject({ code: "HAND_OVER_SESSION_BUSY" });
    stopping.open();
    expect(await restarted).toBe(true);
    expect(f.order).toEqual([`stop:${s.id}`, `terminal:${s.id}`]);
    expect(f.alive(s.id)).toEqual(["terminal"]);
    isMine(f, s.id);
  });

  test("a switch to chat asked during the hand over's stop wins, with one run", async () => {
    const f = fixture();
    const s = await mine(f);
    const stopping = gate();
    f.hooks.stop = stopping.wait;
    const work = handOver(f, s);
    const taken = settled(work);
    await held(stopping, work, "the hand over to stop it");
    const switched = f.manager.setMode(s.id, "chat");
    stopping.open();
    expect(await taken).toMatchObject({ status: "rejected", reason: { code: "HAND_OVER_SESSION_BUSY" } });
    await switched;
    expect(f.chats).toHaveLength(1);
    expect(f.alive(s.id)).toEqual(["chat"]);
    isMine(f, s.id);
  });

  test("a switch to the terminal asked during the hand over's stop never leaves a marked session in one", async () => {
    const f = fixture();
    const s = await mine(f, { mode: "chat" });
    const stopping = gate();
    f.hooks.stop = stopping.wait;
    const work = handOver(f, s);
    const taken = settled(work);
    await held(stopping, work, "the hand over to stop it");
    const switched = settled(f.manager.setMode(s.id, "terminal"));
    stopping.open();
    await Promise.all([taken, switched]);
    const row = saved(f, s.id);
    expect(row.leadHandedOver === true && row.mode !== "chat").toBe(false);
    expect((await taken).status === "fulfilled").toBe(row.leadHandedOver === true);
    expect(f.alive(s.id).length).toBeLessThanOrEqual(1);
    expect(row.agentSessionId).toBe(CONVERSATION);
  });

  test("a handed-over session cannot be switched", async () => {
    const f = fixture();
    const s = await mine(f);
    await handOver(f, s);
    f.order.length = 0;
    await expect(f.manager.setMode(s.id, "terminal")).rejects.toBeDefined();
    expect(f.order).toEqual([]);
    expect(f.manager.get(s.id)).toMatchObject({ running: true, mode: "chat", leadHandedOver: true });
  });

  test("whoever waits for a switch to end hears that it did", async () => {
    const f = fixture();
    const s = await mine(f);
    const flipping: boolean[] = [];
    f.manager.onChange(() => flipping.push(f.manager.isFlipping(s.id)));
    await f.manager.setMode(s.id, "chat");
    expect(flipping).toContain(true);
    expect(flipping.at(-1)).toBe(false);
  });
});

describe("the conversation a resumed run reports", () => {
  const transcript = "C:/transcripts/mine.jsonl";
  const running = async (): Promise<Fixture> => {
    const f = fixture({ saved: [marked({ agentTranscriptPath: transcript })] });
    for (const id of [CONVERSATION, "other", "after-clear"]) f.conversations.add(id);
    await start(f, "m");
    return f;
  };

  test("another one stops the session and never replaces its own", async () => {
    const f = await running();
    // The second is a late report of the run that is being stopped.
    for (let i = 0; i < 2; i++) {
      expect(f.manager.setAgentSession("m", "other", "C:/transcripts/other.jsonl")).toBe(false);
      expect(saved(f, "m")).toMatchObject({ agentSessionId: CONVERSATION, agentTranscriptPath: transcript });
    }
    await until(() => f.alive("m").length === 0, "the session to stop");
    expect(f.manager.get("m")!.running).toBe(false);
  });

  test("its own is accepted, and a new one after that is the user's own fresh start", async () => {
    const f = await running();
    expect(f.manager.setAgentSession("m", CONVERSATION, transcript)).toBe(true);
    expect(f.manager.setAgentSession("m", "after-clear", "C:/transcripts/new.jsonl")).toBe(true);
    expect(saved(f, "m")).toMatchObject({ agentSessionId: "after-clear", agentTranscriptPath: "C:/transcripts/new.jsonl" });
    expect(f.alive("m")).toEqual(["chat"]);
  });
});

describe("given back or stopped while its start is under way", () => {
  const ways = {
    released: (f: Fixture, id: string) => f.manager.releaseFromLead(id, { restart: false }),
    stopped: async (f: Fixture, id: string) => { await f.manager.stop(id); },
  };

  for (const [way, end] of Object.entries(ways)) {
    test(`${way} while its copy is looked up: it never starts`, async () => {
      const f = fixture();
      const s = await mine(f, { place: "copy" });
      const looking = gate();
      f.hooks.checkout = looking.wait;
      const work = handOver(f, s);
      const taken = settled(work);
      await held(looking, work, "the copy to be looked up");
      await end(f, s.id);
      looking.open();
      expect((await taken).status).toBe("rejected");
      expect(f.chats).toEqual([]);
      expect(f.manager.get(s.id)!.running).toBe(false);
      isMine(f, s.id);
    });

    for (const outcome of ["open", "fail"] as const) {
      test(`${way} while the chat starts, which then ${outcome === "open" ? "succeeds" : "fails"}: it stays stopped`, async () => {
        const f = fixture();
        const s = await mine(f);
        const starting = gate();
        f.hooks.chatStart = starting.wait;
        const work = handOver(f, s);
        const taken = settled(work);
        await held(starting, work, "the chat to start");
        await end(f, s.id);
        starting[outcome]();
        expect((await taken).status).toBe("rejected");
        expect(f.chats).toHaveLength(1);
        expect(f.alive(s.id)).toEqual([]);
        expect(f.manager.get(s.id)!.running).toBe(false);
        isMine(f, s.id);
      });
    }
  }
});
