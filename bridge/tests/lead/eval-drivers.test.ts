import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { AgentOutputEventSchema } from "antgrid-agents/contracts";
import type { AbMessage } from "../../src/protocol";
import {
  evalLeadScriptPath, ScriptedLeadDriver, ScriptedWorkerDriver, scriptedLeadDriverFor,
  type LeadEvalScript,
} from "../../src/lead/eval-drivers";

const dirs: string[] = [];
const servers: Array<{ stop(force?: boolean): void }> = [];
const tmp = () => {
  const d = mkdtempSync(join(tmpdir(), "antgrid-eval-drivers-"));
  dirs.push(d);
  return d;
};

afterEach(() => {
  for (const s of servers.splice(0)) s.stop(true);
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

function script(sinkDir: string, over: Partial<LeadEvalScript> = {}): LeadEvalScript {
  return { lead: [], worker: { sinkDir, onPrompt: [] }, ...over };
}

function toolServer(answer: (name: string, args: unknown) => Record<string, unknown>) {
  const calls: Array<{ name: string; args: unknown }> = [];
  const server = Bun.serve({
    port: 0,
    fetch: async (req) => {
      const body = (await req.json()) as { name: string; args: unknown };
      calls.push({ name: body.name, args: body.args });
      return Response.json({ ok: true, result: answer(body.name, body.args) });
    },
  });
  servers.push(server);
  return { calls, port: server.port! };
}

const leadEnv = (port: number) => ({
  args: [] as string[],
  env: { ANTGRID_API_PORT: String(port), ANTGRID_TERMINAL_ID: "lead-1", ANTGRID_LEAD_SECRET: "s" },
});

const lines = (path: string) => readFileSync(path, "utf8").trim().split("\n").map((l) => JSON.parse(l));

describe("eval drivers", () => {
  test("script path needs the eval flag", () => {
    expect(evalLeadScriptPath({ ANTGRID_TEST_LEAD_SCRIPT: "/x.json" })).toBeUndefined();
    expect(evalLeadScriptPath({ ANTGRID_EVAL_TEST: "1", ANTGRID_TEST_LEAD_SCRIPT: "/x.json" })).toBe("/x.json");
    expect(scriptedLeadDriverFor("s", () => {}, undefined, { kind: "worker", checkoutPath: "/c" })).toBeUndefined();
  });

  test("lead rules substitute captured and saved variables", async () => {
    const sink = tmp();
    const srv = toolServer((name) => (name === "create_task" ? { task: { id: "T-9" } } : {}));
    const driver = new ScriptedLeadDriver("lead-1", () => {}, script(sink, {
      lead: [{
        on: "build (\\w+)", capture: { what: 1 }, reply: "done", once: true,
        calls: [
          { tool: "create_task", args: { title: "${what}" }, save: { id: "task.id" } },
          { tool: "report", args: { taskId: "${id}", note: "${what}" } },
        ],
      }],
    }), () => leadEnv(srv.port));
    await driver.start();
    await driver.prompt("please build widgets");
    expect(srv.calls).toEqual([
      { name: "create_task", args: { title: "widgets" } },
      { name: "report", args: { taskId: "T-9", note: "widgets" } },
    ]);
    const recorded = lines(join(sink, "lead-calls.jsonl"));
    expect(recorded[0].result).toEqual({ ok: true, result: { task: { id: "T-9" } } });
  });

  test("each lead start records the credentials the tool route was given", async () => {
    const sink = tmp();
    const driver = new ScriptedLeadDriver("lead-1", () => {}, script(sink), () => leadEnv(4242));
    await driver.start();
    expect(lines(join(sink, "lead-env.jsonl"))).toEqual([{ terminalId: "lead-1", port: "4242", secret: "s" }]);
  });

  test("a once rule fires once", async () => {
    const sink = tmp();
    const srv = toolServer(() => ({}));
    const driver = new ScriptedLeadDriver("lead-1", () => {}, script(sink, {
      lead: [{ on: "go", calls: [{ tool: "ping", args: {} }], reply: "OK.", once: true }],
    }), () => leadEnv(srv.port));
    await driver.start();
    await driver.prompt("go");
    await driver.prompt("go");
    expect(srv.calls).toHaveLength(1);
  });

  test("worker writes are confined to its copy", async () => {
    const sink = tmp();
    const checkout = tmp();
    const worker = new ScriptedWorkerDriver("w1", () => {}, script(sink, {
      worker: {
        sinkDir: sink,
        onPrompt: [
          { on: "ok", actions: [{ write: { path: "sub/a.txt", content: "hi" } }], reply: "r" },
          { on: "bad", actions: [{ write: { path: "../escape.txt", content: "no" } }], reply: "r" },
        ],
      },
    }), checkout);
    await worker.prompt("ok");
    expect(readFileSync(join(checkout, "sub", "a.txt"), "utf8")).toBe("hi");
    await expect(worker.prompt("bad")).rejects.toThrow(/escapes/);
    expect(existsSync(join(checkout, "..", "escape.txt"))).toBe(false);
  });

  test("worker logs every prompt before acting", async () => {
    const sink = tmp();
    const worker = new ScriptedWorkerDriver("w1", () => {}, script(sink, {
      worker: { sinkDir: sink, onPrompt: [{ on: "boom", actions: [{ write: { path: "../x", content: "" } }], reply: "r" }] },
    }), tmp());
    await worker.prompt("first");
    await worker.prompt("boom").catch(() => {});
    expect(readFileSync(join(sink, "worker-w1.log"), "utf8")).toBe("first\n---\nboom\n---\n");
  });

  test("a plan action emits a plan item before the reply and the turn end", async () => {
    const sink = tmp();
    const sent: AbMessage[] = [];
    const entries = [{ text: "Fix it", status: "running" as const }];
    const worker = new ScriptedWorkerDriver("w1", (m) => sent.push(m), script(sink, {
      worker: { sinkDir: sink, onPrompt: [{ on: "go", actions: [{ plan: entries }], reply: "done" }] },
    }), tmp());
    await worker.prompt("go");
    const kinds = sent.map((m) => (m.type === "agent:item-updated" || m.type === "agent:item-added" ? `${m.type}:${m.item.kind}` : m.type));
    const plan = kinds.indexOf("agent:item-updated:plan");
    expect(plan).toBeGreaterThan(-1);
    expect(plan).toBeLessThan(kinds.lastIndexOf("agent:turn-end"));
    const frame = sent.find((m) => m.type === "agent:item-updated" && m.item.kind === "plan") as Extract<AbMessage, { type: "agent:item-updated" }>;
    expect(frame.item).toMatchObject({ kind: "plan", entries });
  });

  test("a prompt reaches the worker's snapshot as a user message but is never forwarded", async () => {
    const sink = tmp();
    const sent: AbMessage[] = [];
    const worker = new ScriptedWorkerDriver("w1", (m) => sent.push(m), script(sink), tmp());
    await worker.prompt("hello there");
    expect(sent.some((m) => m.type === "agent:item-added" && m.item.kind === "message" && m.item.role === "user")).toBe(false);
    const snapshot = JSON.stringify((worker as unknown as { frames: AbMessage[] }).frames);
    expect(snapshot).toContain("hello there");
  });

  test("the lead logs each prompt it receives with a separator", async () => {
    const sink = tmp();
    const driver = new ScriptedLeadDriver("lead-1", () => {}, script(sink), () => leadEnv(1));
    await driver.start();
    await driver.prompt("one");
    await driver.prompt("two");
    expect(readFileSync(join(sink, "lead-prompts.log"), "utf8")).toBe("one\n---\ntwo\n---\n");
  });

  test("a failing rule ends the lead's turn as an error without any call", async () => {
    const sink = tmp();
    const srv = toolServer(() => ({}));
    const sent: AbMessage[] = [];
    const driver = new ScriptedLeadDriver("lead-1", (m) => sent.push(m), script(sink, {
      lead: [{ on: "go", calls: [{ tool: "ping", args: {} }], reply: "OK.", once: true, fail: { category: "rate_limited", message: "limit" } }],
    }), () => leadEnv(srv.port));
    await driver.start();
    await driver.prompt("go");
    expect(srv.calls).toHaveLength(0);
    const end = sent.find((m) => m.type === "agent:turn-end") as Extract<AbMessage, { type: "agent:turn-end" }>;
    expect(end.stopReason).toBe("error");
    expect(end.error?.category).toBe("rate_limited");
  });

  test("a worker ask emits a permission request and records the answer", async () => {
    const sink = tmp();
    const sent: AbMessage[] = [];
    const worker = new ScriptedWorkerDriver("w1", (m) => sent.push(m), script(sink, {
      worker: {
        sinkDir: sink,
        onPrompt: [{ on: "run", actions: [{ ask: { command: "npm test", offerAlways: false } }], reply: "r" }],
      },
    }), tmp());
    const turn = worker.prompt("run");
    const req = await (async () => {
      for (let i = 0; i < 100; i++) {
        const m = sent.find((x) => x.type === "agent:permission-request");
        if (m) return m as Extract<AbMessage, { type: "agent:permission-request" }>;
        await new Promise((r) => setTimeout(r, 10));
      }
      throw new Error("no permission request");
    })();
    expect(req.command).toBe("npm test");
    expect(req.commandExact).toBe(true);
    expect(req.options.map((o) => o.kind)).toEqual(["allow_once", "reject"]);
    const file = join(sink, "worker-w1-permissions.jsonl");
    expect(lines(file)).toEqual([{ command: "npm test", optionKind: "pending" }]);
    worker.resolvePermission(req.permissionId, "allow_once");
    await turn;
    expect(lines(file).at(-1)).toEqual({ command: "npm test", optionKind: "allow_once" });
  });

  test("events parse as agent output", async () => {
    const sink = tmp();
    const sent: AbMessage[] = [];
    const worker = new ScriptedWorkerDriver("w1", (m) => sent.push(m), script(sink), tmp());
    await worker.prompt("hello");
    const srv = toolServer(() => ({}));
    const lead = new ScriptedLeadDriver("lead-1", (m) => sent.push(m), script(sink), () => leadEnv(srv.port));
    await lead.start();
    await lead.prompt("hello");
    expect(sent.map((m) => m.type)).toEqual([
      "agent:turn-start", "agent:item-added", "agent:turn-end",
      "agent:turn-start", "agent:item-added", "agent:turn-end",
    ]);
    for (const m of sent) expect(AgentOutputEventSchema.safeParse(m).success).toBe(true);
  });

  describe("worker questions", () => {
    const questionScript = (sink: string) => script(sink, {
      worker: {
        sinkDir: sink,
        onPrompt: [{
          on: "ask",
          actions: [{ question: { prompt: "Keep it?", kind: "single_select", options: ["Keep", "Remove"] } }],
          reply: "r",
        }],
      },
    });
    const waitFor = async (sent: AbMessage[], type: string) => {
      for (let i = 0; i < 100; i++) {
        const m = sent.find((x) => x.type === type);
        if (m) return m;
        await new Promise((r) => setTimeout(r, 10));
      }
      throw new Error(`no ${type}`);
    };

    test("a question action emits agent:question with index ids", async () => {
      const sink = tmp();
      const sent: AbMessage[] = [];
      const worker = new ScriptedWorkerDriver("w1", (m) => sent.push(m), questionScript(sink), tmp());
      const turn = worker.prompt("ask");
      const q = await waitFor(sent, "agent:question") as Extract<AbMessage, { type: "agent:question" }>;
      expect(q.questionId).toBe("scripted-q-w1-1");
      expect(q.prompt).toBe("Keep it?");
      expect(q.kind).toBe("single_select");
      expect(q.options).toEqual([{ id: "0", label: "Keep" }, { id: "1", label: "Remove" }]);
      expect(lines(join(sink, "worker-w1-questions.jsonl"))).toEqual([{ prompt: "Keep it?", answer: "pending" }]);
      worker.resolveQuestion(q.questionId, "0");
      await turn;
      expect(sent.map((m) => m.type)).toEqual([
        "agent:turn-start", "agent:question", "agent:request-retracted", "agent:item-added", "agent:turn-end",
      ]);
      for (const m of sent) expect(AgentOutputEventSchema.safeParse(m).success).toBe(true);
    });

    test("resolveQuestion retracts before it records the answer", async () => {
      const sink = tmp();
      const sent: AbMessage[] = [];
      const file = join(sink, "worker-w1-questions.jsonl");
      let recordedAtRetraction: unknown[] = [];
      const worker = new ScriptedWorkerDriver("w1", (m) => {
        sent.push(m);
        if (m.type === "agent:request-retracted") recordedAtRetraction = lines(file);
      }, questionScript(sink), tmp());
      const turn = worker.prompt("ask");
      const q = await waitFor(sent, "agent:question") as Extract<AbMessage, { type: "agent:question" }>;
      worker.resolveQuestion(q.questionId, "1");
      await turn;
      const retracted = sent.find((m) => m.type === "agent:request-retracted") as any;
      expect(retracted.questionId).toBe(q.questionId);
      expect(recordedAtRetraction).toEqual([{ prompt: "Keep it?", answer: "pending" }]);
      expect(lines(file).at(-1)).toEqual({ prompt: "Keep it?", answer: "1" });
    });

    test("cancel records a null answer", async () => {
      const sink = tmp();
      const sent: AbMessage[] = [];
      const worker = new ScriptedWorkerDriver("w1", (m) => sent.push(m), questionScript(sink), tmp());
      const turn = worker.prompt("ask");
      await waitFor(sent, "agent:question");
      expect(await worker.cancel()).toBe(true);
      await turn;
      expect(sent.some((m) => m.type === "agent:request-retracted")).toBe(true);
      expect(lines(join(sink, "worker-w1-questions.jsonl")).at(-1)).toEqual({ prompt: "Keep it?", answer: null });
    });
  });
});
