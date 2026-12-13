import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { createMessage } from "../../bridge/src/protocol";
import type { RelayClient } from "../helpers/relay-client";
import { streamSnapshot } from "./stream";
import { apiPort, busCall, type BusCall } from "./session-bus";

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
