import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { expect } from "bun:test";
import { setupTestEnv, type TestEnv } from "../helpers/harness";
import { initDevelopmentRepo, leadRequest, postLeadToolAs, readSink, waitLeadState, waitSink } from "./lead";

export interface LeadRig {
  env: TestEnv;
  sink: string;
  projectId: string;
}

export interface RecordedCall {
  tool: string;
  args: any;
  result: { ok: boolean; result?: any; error?: { code: string; message: string } };
}

/** The scripted Lead's calls, in order, with what the route answered each. */
export const leadCalls = (r: LeadRig): RecordedCall[] => readSink(r.sink, "lead-calls.jsonl") as RecordedCall[];

/** The refusal a call got, or undefined when it was accepted. */
export const refusalOf = (c: RecordedCall | undefined): string | undefined =>
  c === undefined ? "never called" : c.result.ok ? undefined : c.result.error?.code;

/** Everything the scripted Lead was told, as the driver logged it. */
export const leadPromptLog = (r: LeadRig): string => readSink(r.sink, "lead-prompts.log") as string;

export const workerLog = (r: LeadRig, sessionId: string): string => readSink(r.sink, `worker-${sessionId}.log`) as string;

/** What the failure message should show about a stuck wait: every call and its answer, and the end of the Lead's prompts. */
export const diagnostics = (r: LeadRig): string => JSON.stringify({
  calls: leadCalls(r).map((c) => [c.tool, c.result?.ok === false ? c.result.error : "ok"]),
  prompts: leadPromptLog(r).slice(-2500),
});

/** Waits for a state, naming the Lead's calls when it never comes. */
export async function waitState(r: LeadRig, pred: (s: any) => boolean, timeoutMs = 40_000): Promise<any> {
  try {
    return await waitLeadState(r.env.app, pred, timeoutMs);
  } catch (err) {
    throw new Error(`${(err as Error).message}; ${diagnostics(r)}`);
  }
}

export async function waitCall(
  r: LeadRig,
  pred: (c: RecordedCall) => boolean,
  timeoutMs = 40_000,
): Promise<RecordedCall> {
  const all = await waitSink<RecordedCall[]>(r.sink, "lead-calls.jsonl", (l) => l.some(pred), timeoutMs);
  return all.find(pred)!;
}

/** Scripted rigs, each torn down after its test. Call `teardown` from an `afterEach`. */
export function leadRigs(prefix: string) {
  const cleanups: Array<() => void | Promise<void>> = [];
  return {
    async boot(
      script: (sink: string) => Record<string, unknown>,
      prepare: (dir: string, abDir: string) => Promise<void> = initDevelopmentRepo,
      extraEnv: Record<string, string> = {},
    ): Promise<LeadRig> {
      const sink = mkdtempSync(join(tmpdir(), `antgrid-${prefix}-`));
      const scriptPath = join(sink, "script.json");
      writeFileSync(scriptPath, JSON.stringify(script(sink)));
      const env = await setupTestEnv({
        fixtureName: "basic",
        env: { ANTGRID_TEST_LEAD_SCRIPT: scriptPath, ANTGRID_EVAL_SINK: join(sink, "sink.txt"), ...extraEnv },
        prepareProject: prepare,
      });
      cleanups.push(async () => {
        await env.teardown();
        try { rmSync(sink, { recursive: true, force: true }); } catch { /* handles on Windows */ }
      });
      return { env, sink, projectId: env.projectId };
    },
    async teardown(): Promise<void> {
      for (const c of cleanups.splice(0).reverse()) await c();
    },
  };
}

export async function openLead(r: LeadRig): Promise<string> {
  expect((await leadRequest(r.env.app, r.projectId, { kind: "open", tool: "claude-code" })).ok).toBe(true);
  const state = await waitLeadState(r.env.app, (s) => s.lead?.status === "running");
  return state.lead.sessionId as string;
}

export async function say(r: LeadRig, text: string): Promise<void> {
  expect((await leadRequest(r.env.app, r.projectId, { kind: "say", text })).ok).toBe(true);
}

/** A call to the Lead's tool route as the running Lead, for an eval that plays the Lead itself. */
export async function leadTool(r: LeadRig, name: string, args: unknown): Promise<any> {
  const lines = await waitSink<any[]>(r.sink, "lead-env.jsonl", (l) => l.length >= 1);
  const last = lines.at(-1);
  return (await postLeadToolAs(r.env.abDir, last.terminalId, last.secret, name, args, last.port)).body;
}

export async function git(cwd: string, args: string[]): Promise<string> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
  const [out, err] = await Promise.all([new Response(proc.stdout).text(), new Response(proc.stderr).text()]);
  if ((await proc.exited) !== 0) throw new Error(`git ${args.join(" ")}: ${err}`);
  return out.trim();
}
