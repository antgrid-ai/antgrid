import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { createDecipheriv, hkdfSync } from "node:crypto";
import { deriveSharedSecret } from "../../bridge/src/key-exchange";
import { createMessage } from "../../bridge/src/protocol";
import { waitForHostFile } from "../helpers/harness";
import { LocalTestClient } from "../helpers/local-client";
import type { RelayClient } from "../helpers/relay-client";
import { streamSnapshot } from "./stream";
import { apiPort, busCall, postJson, type BusCall } from "./session-bus";

async function git(cwd: string, args: string[]): Promise<void> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "ignore", stderr: "pipe" });
  if ((await proc.exited) !== 0) throw new Error(await new Response(proc.stderr).text());
}

/**
 * The eval fixture is a plain folder; a lead's workers need a repository with
 * a `development` branch to base their copies on. Line-ending conversion is
 * off so a scripted worker's file reads back byte for byte.
 */
export async function initDevelopmentRepo(dir: string): Promise<void> {
  await git(dir, ["init"]);
  await git(dir, ["config", "core.autocrlf", "false"]);
  await git(dir, ["config", "user.email", "eval@antgrid.local"]);
  await git(dir, ["config", "user.name", "Antgrid Eval"]);
  await git(dir, ["checkout", "-b", "development"]);
  await git(dir, ["add", "."]);
  await git(dir, ["commit", "-m", "initial"]);
}

/** The stream each client last drove a lead request on, so a wait needs no stream argument. */
const currentStream = new WeakMap<RelayClient, string>();

/** One `lead:request` on a project stream, answered on its own requestId. */
export async function leadRequest(
  app: RelayClient,
  projectId: string,
  action: Record<string, unknown>,
  timeoutMs = 20_000,
): Promise<{ ok: boolean; result?: Record<string, any>; error?: { code: string; message: string; detail?: Record<string, unknown> } }> {
  currentStream.set(app, projectId);
  const requestId = crypto.randomUUID();
  const answer = app.waitFor(
    (m: any) => m._streamId === projectId && m.type === "lead:result" && m.requestId === requestId,
    timeoutMs,
  );
  app.sendOnStream(projectId, createMessage("lead:request", { requestId, action } as never));
  return answer;
}

/**
 * The first `lead:state` that satisfies `pred`, polled from the project's state
 * snapshot. A live push is not awaited: states coalesce, so the one a test
 * waits for can already have been replaced by the time it listens.
 */
export async function waitLeadState(
  app: RelayClient,
  pred: (state: any) => boolean,
  timeoutMs = 20_000,
  projectId?: string,
): Promise<any> {
  const stream = projectId ?? currentStream.get(app);
  if (!stream) throw new Error("waitLeadState needs a stream; call leadRequest or pass projectId first");
  const deadline = Date.now() + timeoutMs;
  let last: any;
  for (;;) {
    app.drainQueued("lead:state");
    const frames = await streamSnapshot(app, stream, 5_000);
    last = frames.filter((f: any) => f.type === "lead:state").at(-1);
    if (last && pred(last)) return last;
    if (Date.now() >= deadline) {
      throw new Error(`lead state never satisfied the wait; last: ${JSON.stringify(last ?? null).slice(0, 1500)}`);
    }
    await Bun.sleep(250);
  }
}

export async function waitLeadNotice(app: RelayClient, kind: string, timeoutMs = 20_000): Promise<any> {
  return app.waitFor((m: any) => m.type === "lead:notice" && m.notice?.kind === kind, timeoutMs);
}

/** A sink file a scripted driver wrote, as lines of JSON when it ends in `.jsonl`, else text. Absent reads as empty. */
export function readSink(dir: string, file: string): any[] | string {
  const path = join(dir, file);
  if (!existsSync(path)) return file.endsWith(".jsonl") ? [] : "";
  const text = readFileSync(path, "utf8");
  return file.endsWith(".jsonl")
    ? text.split("\n").filter((l) => l.length > 0).map((l) => JSON.parse(l))
    : text;
}

/** The newest recorded call of one tool by the scripted Lead: its args and what the route answered. */
export function getLeadToolResult(
  dir: string,
  tool: string,
): { args: any; result: { ok: boolean; result?: any; error?: { code: string; message: string } } } | undefined {
  const calls = readSink(dir, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
  return calls.filter((c) => c.tool === tool).at(-1);
}

/** Every text the scripted Lead was handed, oldest first, as the driver logged it. */
export function leadPrompts(dir: string): string[] {
  const log = readSink(dir, "lead-prompts.log") as string;
  return log.split("\n---\n").filter((p) => p.length > 0);
}

/** Poll a sink file until `pred` holds over its contents. */
export async function waitSink<T extends any[] | string>(
  dir: string,
  file: string,
  pred: (content: T) => boolean,
  timeoutMs = 20_000,
): Promise<T> {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    const content = readSink(dir, file) as T;
    if (pred(content)) return content;
    if (Date.now() >= deadline) throw new Error(`${file} never satisfied the wait; last: ${JSON.stringify(content).slice(0, 400)}`);
    await Bun.sleep(100);
  }
}

/** Calls `/lead/tool` as the given terminal. Named apart from the MCP profile's `postLeadTool`, which reads its credentials from an environment. */
export async function postLeadToolAs(
  abDir: string,
  terminalId: string,
  secret: string,
  name: string,
  args: unknown,
  port?: string,
): Promise<{ status: number; body: any }> {
  const p = port ?? (await apiPort(abDir));
  const res = await fetch(`http://127.0.0.1:${p}/lead/tool?terminalId=${encodeURIComponent(terminalId)}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ secret, name, args }),
  });
  return { status: res.status, body: await res.json() };
}

/** A `/session-bus/*`-style route call as a named session and run. */
export function busCallAs(
  abDir: string,
  path: string,
  terminalId: string,
  runId: string,
  body?: unknown,
): Promise<BusCall> {
  return busCall(abDir, path, { terminalId, runId, ...(body === undefined ? {} : { body }) });
}

/** Any other loopback route as a named session, answered with its status and parsed body. */
export async function loopbackAs(
  abDir: string,
  method: "GET" | "POST",
  path: string,
  terminalId: string,
  runId: string,
  body?: unknown,
): Promise<{ status: number; body: any }> {
  const port = await apiPort(abDir);
  const params = new URLSearchParams({ terminalId, runId });
  const res = await fetch(`http://127.0.0.1:${port}${path}?${params}`, {
    method,
    ...(method === "POST" ? { headers: { "content-type": "application/json" }, body: JSON.stringify(body ?? {}) } : {}),
  });
  const text = await res.text();
  try { return { status: res.status, body: JSON.parse(text) }; } catch { return { status: res.status, body: text }; }
}

/** Opens a push sealed by the bridge (bridge/src/push/seal.ts) with the registered X25519 private key. */
export function openSealedPush(delivery: { epk: string; box: string }, privateKey: Buffer): Record<string, unknown> {
  const epk = Buffer.from(delivery.epk, "base64");
  const key = Buffer.from(hkdfSync("sha256", deriveSharedSecret(privateKey, epk), epk, "antgrid-push-v1", 32));
  const raw = Buffer.from(delivery.box, "base64");
  const decipher = createDecipheriv("aes-256-gcm", key, raw.subarray(0, 12));
  decipher.setAuthTag(raw.subarray(raw.length - 16));
  const opened = Buffer.concat([decipher.update(raw.subarray(12, raw.length - 16)), decipher.final()]).toString("utf8");
  return JSON.parse(opened) as Record<string, unknown>;
}

/** A loopback owner over a warm project, as the desktop app connects. */
export async function connectLoopbackOwner(abDir: string, projectId: string): Promise<LocalTestClient> {
  const host = await waitForHostFile(abDir, 15_000);
  const started = await postJson(
    `http://127.0.0.1:${host.controlPort}/control`,
    { id: `lead-local-${crypto.randomUUID()}`, type: "project:start", projectId },
    host.token,
  ) as { ok?: boolean; connect?: { port: number; token: string } };
  if (!started.ok || !started.connect) throw new Error(`project:start failed: ${JSON.stringify(started)}`);
  const client = new LocalTestClient();
  await client.connect(started.connect);
  return client;
}

/** Sends a lead:request from a loopback owner and waits for its lead:result. */
export function localLeadRequest(
  client: LocalTestClient,
  action: Record<string, unknown>,
  timeoutMs = 15_000,
): Promise<{ ok: boolean; result?: any; error?: { code: string; message: string } }> {
  const requestId = crypto.randomUUID();
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      off();
      reject(new Error(`no lead:result for ${JSON.stringify(action).slice(0, 200)}`));
    }, timeoutMs);
    const off = client.on((m: any) => {
      if (m.type !== "lead:result" || m.requestId !== requestId) return;
      clearTimeout(timer);
      off();
      resolve(m);
    });
    client.send(createMessage("lead:request", { requestId, action } as never));
  });
}

/**
 * Answers a worker's question inside its own session, as the session screen
 * does. Sent on the project stream; the bridge resolves the card from it.
 */
export function answerQuestionInSession(
  app: RelayClient,
  projectId: string,
  sessionId: string,
  questionId: string,
  answer: string | string[],
): void {
  app.sendOnStream(projectId, createMessage("agent:question-resolve", { sessionId, questionId, answer } as never));
}
