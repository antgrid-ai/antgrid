import { mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { logger } from "../logger";
import {
  captureStdout, modelwatch,
  type ModelCallContext, type ModelCallEvent, type ModelCallPhase,
} from "../modelwatch";
// Imported for its side effect — the module attaches the durable call log to the
// ring at import — and imported HERE rather than from an entry point because
// this file is the one function every model call on the machine passes through.
// The shipped bridge re-invokes its own executable under hidden subcommands, so
// an entry point is not a single place; the chokepoint is.
import "../modelwatch-log";
import { killChildTree, stripInheritedCertOverrides } from "../terminal-session";
import { stripParentClaudeSession } from "antgrid-agents/terminal-platform";
import { detectInstalledTools } from "../tool-detector";
import { AGENTS, agentSpec } from "../agent-runtime";
import {
  pickHeadlessFrom,
  type HeadlessImplementation as HeadlessCommand, type HeadlessNeed, type HeadlessReach,
  type HeadlessUsageCapture, type HeadlessUsageReading, type HeadlessUsageTokens,
} from "antgrid-agents/contracts";
import { createAgentRunScope } from "antgrid-agents/contracts";

const log = logger.child({ component: "headless" });

export async function executeHeadless(command: HeadlessCommand, prompt: string, model: string | undefined, opts: Parameters<typeof runHeadless>[1]): Promise<HeadlessResult | null> {
  if ("cmd" in command) return runHeadless(command.cmd(prompt, model), { ...opts, env: command.env, scratchEnv: command.scratchEnv, usage: command.usage });
  const scope = createAgentRunScope({ runId: crypto.randomUUID(), isCurrent: () => true, emit: () => {} });
  let timedOut = false;
  const timer = setTimeout(() => { timedOut = true; scope.cancel(new Error("Headless operation timed out")); }, opts.timeoutMs);
  try {
    const result = await scope.track(command.run({ prompt, model, cwd: opts.cwd, scope }));
    if (opts.call) noteCall(() => ({ ...opts.call!, phase: "end", usage: result.usage, actualModel: result.actualModel }));
    return { stdout: result.text, code: timedOut ? null : result.failed ? 1 : 0, timedOut, usage: result.usage, actualModel: result.actualModel, vendorFailed: result.failed };
  } catch (error) {
    log.warn({ error }, "Headless operation failed");
    return null;
  } finally {
    clearTimeout(timer);
    await scope.dispose();
  }
}

/** The tightest entry this agent declares that still satisfies `need`. */
export function pickHeadless(
  tool: string, need: HeadlessNeed,
): { reach: HeadlessReach; command: HeadlessCommand } | null {
  return pickHeadlessFrom(agentSpec(tool)?.headless, need);
}

/**
 * Which CLI actually runs a `need: "none"` call for a session of `tool`.
 *
 * The session's own agent when it declares a usable entry, else the first
 * INSTALLED agent that does. Borrowing is sound only for this need: the whole
 * job is inlined into the prompt and the spawn gets no repo access, no tools and
 * no transcript path, so nothing about it is specific to the agent whose work is
 * being done. It exists so a one-shot call does not depend on whether a
 * particular vendor's argv has been verified yet.
 *
 * Registry order decides the borrow, so it is stable across runs rather than
 * dependent on PATH order. Null = nothing on this machine can serve it —
 * including for a `tool` that is not a registry key at all, where borrowing
 * would be doing work on behalf of an agent we know nothing about.
 *
 * A `need: "repo"` call is NEVER borrowed. That need is the Handler's judge, and
 * `judgeCapable` gates the whole feature per tool: silently running another
 * vendor's agent there would arm a supervisor the user never chose, over a
 * working tree, on an account they did not pick.
 */
export function resolveHeadless(tool: string, need: HeadlessNeed, installedTools?: string[]):
  { tool: string; reach: HeadlessReach; command: HeadlessCommand } | null {
  const own = pickHeadless(tool, need);
  if (own) return { tool, ...own };
  if (need !== "none" || !agentSpec(tool)) return null;
  const installed = new Set(installedTools ?? detectInstalledTools().map((t) => t.tool));
  for (const key of Object.keys(AGENTS)) {
    if (!installed.has(key)) continue;
    const borrowed = pickHeadless(key, need);
    if (borrowed) return { tool: key, ...borrowed };
  }
  return null;
}

/**
 * The working directory for a `need: "none"` spawn: an empty, throwaway one.
 *
 * These CLIs write a session unconditionally — none of the shipped argvs is
 * `sealed`, and most have no ephemeral switch — but every resume surface worth
 * worrying about is scoped to the working directory (kimi's --continue says so
 * outright; agy's was measured). Running here rather than in the user's checkout
 * means a naming spawn can never surface in the picker they actually use.
 *
 * It is not a sandbox and must not be read as one: the agent keeps whatever
 * tools its argv allows. What changes is that there is nothing here to act on,
 * which is exactly right for a call whose whole input is already in the prompt.
 * Two things fall out for free — the agent finds no repo to read, and no
 * project-tier Antgrid hook config either, closing the one gap headlessEnv
 * cannot reach by unsetting ANTGRID_TERMINAL_ID.
 *
 * Never the checkout: a naming run has no use for the tree, and pointing it
 * there is what put these sessions in the user's own --continue.
 */
export function headlessScratchCwd(): string {
  const dir = join(tmpdir(), "antgrid-headless", "cwd");
  // Best effort: a spawn whose cwd does not exist fails, and that failure is
  // already the same null every other headless failure returns. Throwing here
  // would instead reject the caller's promise on a path that has nothing to do
  // with the model call.
  try { mkdirSync(dir, { recursive: true }); } catch { /* the spawn reports it */ }
  return dir;
}

/** How long a killed tree gets to release the stdout pipe before the reads are
 *  abandoned and the timeout is reported on its own. */
const ABANDON_GRACE_MS = 2_000;

/**
 * Stdout of a non-model CLI command (a config or catalog read), on exit 0.
 *
 * Spawned with the same env `runHeadless` builds, so it sees the config the
 * model call it informs will see — and never recorded to modelwatch, because
 * it asks no model anything. Undefined on any failure or timeout.
 */
export async function runHeadlessProbe(argv: string[], opts: {
  cwd: string; timeoutMs: number; env?: Record<string, string>; spawn?: typeof Bun.spawn;
}): Promise<string | undefined> {
  const spawn = opts.spawn ?? Bun.spawn;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    const proc = spawn(argv, { cwd: opts.cwd, stdout: "pipe", stderr: "ignore", env: headlessEnv(opts.env) });
    const timedOut = new Promise<undefined>((resolve) => {
      timer = setTimeout(() => {
        void killChildTree(proc);
        resolve(undefined);
      }, opts.timeoutMs);
    });
    const finished = Promise.all([new Response(proc.stdout).text(), proc.exited])
      .then(([stdout, code]) => (code === 0 ? stdout : undefined))
      // A read the timeout's tree kill breaks rejects after the race is over.
      .catch(() => undefined);
    return await Promise.race([finished, timedOut]);
  } catch {
    return undefined;
  } finally {
    clearTimeout(timer);
  }
}

export interface HeadlessResult {
  /**
   * What the process actually wrote, verbatim — including a vendor's usage
   * envelope when one was asked for, rather than the answer unwrapped out of it.
   *
   * Decided deliberately, because the alternative is tempting: unwrapping here
   * would mean no caller could ever forget to. What it would cost is that
   * nobody could see what the CLI really said — a debugging session would be
   * reading our reconstruction — and `stdoutChars` and the "no output" diagnosis
   * would both describe a string the process never emitted. The unwrap belongs
   * with the parse instead, where the caller knows what shape of answer it
   * wants, and it is one shared function so there is one place to get right
   * (`unwrapEnvelope` in ./usage-envelope.ts). The ring's captured text is the
   * one exception and states its own reason at the record site: it is read by a
   * human under the label "answer".
   */
  stdout: string;
  /** Exit code, or null when the process was killed at the timeout. */
  code: number | null;
  timedOut: boolean;
  /** Vendor-reported cost of this call, when the command declared a usage
   *  descriptor and the envelope parsed. Absent otherwise, always. */
  usage?: HeadlessUsageTokens;
  /** What the vendor says answered, which may not be what was asked for. */
  actualModel?: string;
  /** The envelope's own verdict that the run failed — see
   *  `HeadlessUsageReading.failed`. Absent is not "it succeeded": it is every
   *  case where no envelope said either way. */
  vendorFailed?: boolean;
}

/**
 * One spawn of an agent CLI, no retry.
 *
 * Returns whatever was captured even on a non-zero exit or a timeout, and the
 * caller decides: a judge parses partial output because a CLI may write a whole
 * answer and merely linger on exit, while a caller that would accept any short
 * line has to reject a failed run (a refusal like "Invalid API key · Please run
 * /login" is six words and parses as a perfectly good title). Null = the spawn
 * itself failed.
 */
export async function runHeadless(
  cmd: string[],
  opts: {
    cwd: string;
    timeoutMs: number;
    spawn?: typeof Bun.spawn;
    env?: Record<string, string>;
    /** Env vars to point at a directory created for this spawn and deleted
     *  after it — see HeadlessCommand.scratchEnv. */
    scratchEnv?: string[];
    /** How to ask this CLI what the call cost — see
     *  HeadlessCommand.usage. Absent leaves the argv and the output exactly as
     *  they are without it. */
    usage?: HeadlessUsageCapture;
    /**
     * Why this call is being made, for the modelwatch record. Everything in it
     * is the caller's word because none of it is knowable here: this function
     * is handed an argv and a budget and nothing about who wants the answer.
     *
     * Optional by design rather than by omission. A caller that supplies none
     * is not recorded and behaves exactly as it did before the recorder
     * existed, which is what keeps the parameter additive instead of a second
     * thing every existing call site has to get right.
     */
    call?: ModelCallContext;
  },
): Promise<HeadlessResult | null> {
  const spawn = opts.spawn ?? Bun.spawn;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let abandonTimer: ReturnType<typeof setTimeout> | undefined;
  // Hoisted out of the try only so the catch below can report it: that path is
  // reached both by a spawn that never ran and by a stdout read the timeout's
  // tree kill broke, and only this flag tells the two apart.
  let timedOut = false;
  const scratch = makeScratchHome(opts.scratchEnv);
  const capture = usageCaptureEnabled() ? opts.usage : undefined;
  // Named before the spawn because the vendor is told where to write it, and
  // outside the scratch home on purpose: measured, copilot honours an absolute
  // path anywhere, so owning the file here means reading it can never race the
  // scratch home's disposal.
  const usageFile = capture?.from === "side-file" ? usageFilePath() : undefined;
  const argv = withUsageArgs(cmd, capture, usageFile);
  const call = opts.call;
  // The argv is never recorded, here or anywhere downstream: the prompt is one
  // of its elements, so `cmd` verbatim would put the whole prompt in the ring
  // past both capture arms. `cmd[0]` is the only part that is safe to name, and
  // the caller already names it as `actualTool`.
  if (call) noteCall(() => callEvent(call, "start", {
    promptChars: call.promptChars, prompt: call.prompt,
  }));
  // Started here rather than at the top so `wallMs` measures the child and not
  // the scratch-home setup that precedes it.
  const startedAt = Date.now();
  try {
    const proc = spawn(argv, {
      cwd: opts.cwd, stdout: "pipe", stderr: "ignore",
      env: headlessEnv({ ...opts.env, ...scratch?.env }),
    });
    // Resolves only if the timeout fires AND the tree kill fails to end the
    // reads below. Nothing here is racing the happy path: on it, this promise
    // is simply never settled and both awaits win outright.
    const abandoned = new Promise<null>((resolve) => {
      timer = setTimeout(() => {
        timedOut = true;
        // The TREE, not the handle. Every one of these argvs is reached through
        // a launcher script, so the handle is a `cmd.exe`/`sh` wrapper and the
        // real agent is its child holding the inherited stdout pipe: killing
        // the wrapper alone leaves that pipe open, `proc.stdout` never reaches
        // EOF, and this call never settles. The judge awaits it with no outer
        // deadline of its own, so that hang wedges a supervised session in
        // "handling" for the life of the process.
        void killChildTree(proc);
        // POSIX cannot reach past the direct child (Bun.spawn starts no process
        // group), so the kill above is a best effort there and this is the
        // backstop that makes the budget an actual bound.
        abandonTimer = setTimeout(() => resolve(null), ABANDON_GRACE_MS);
      }, opts.timeoutMs);
    });
    const stdout = await Promise.race([
      new Response(proc.stdout).text(), abandoned.then(() => ""),
    ]);
    const code = await Promise.race([proc.exited, abandoned]);
    const result: HeadlessResult = { stdout, code: timedOut ? null : code, timedOut };
    const reading = readUsage(capture, usageFile, stdout);
    // Assigned only when there is something to say, so a command that declares
    // no descriptor — and a run whose envelope did not parse — returns the same
    // object it always did rather than one carrying three empty fields.
    if (reading?.usage) result.usage = reading.usage;
    if (reading?.actualModel) result.actualModel = reading.actualModel;
    if (reading?.failed) result.vendorFailed = true;
    // `opts.timeoutMs` rather than the context's own budget: what makes a record
    // readable is the bound THIS attempt was actually held to, and a caller
    // splitting one budget across retries hands the second spawn what is left.
    if (call) noteCall(() => callEvent(call, "end", {
      wallMs: Date.now() - startedAt,
      exitCode: result.code, timedOut: result.timedOut, budgetMs: opts.timeoutMs,
      // The count measures the CHANNEL and the captured text is the ANSWER, and
      // under a stdout-rewriting flag those are two different strings. Capturing
      // the envelope instead would put roughly 1800 characters of session ids,
      // per-model tallies and subagent counters under a column that says
      // "answer", and push the reply itself past the capture cap. A recognised
      // envelope that carried no answer falls back to the raw output, which is
      // then the only thing there is to look at.
      stdoutChars: result.stdout.length,
      stdout: captureStdout(reading?.text ?? result.stdout),
      usage: reading?.usage, actualModel: reading?.actualModel, apiMs: reading?.apiMs,
    }));
    return result;
  } catch (err) {
    // The one leg the caller cannot name for itself: upstream this null is the
    // same value as an unparseable answer, so a machine where the CLI is not on
    // PATH at all looks identical to one whose judge talks nonsense. `timedOut`
    // separates a spawn that never started from a read the tree kill cut short.
    if (call) noteCall(() => callEvent(call, "end", {
      wallMs: Date.now() - startedAt,
      exitCode: null, timedOut, budgetMs: opts.timeoutMs,
      stdoutChars: 0, outcome: "spawn-failed", outcomeDetail: spawnErrorCode(err),
    }));
    return null;
  } finally {
    // Must be `finally`, not a tail call: killing the process mid-read rejects
    // the stdout read, and an un-cleared timer then stays armed for the full
    // budget holding the dead process alive.
    clearTimeout(timer);
    clearTimeout(abandonTimer);
    scratch?.dispose();
    // The vendor writes this one; nothing else will ever remove it.
    if (usageFile) { try { rmSync(usageFile, { force: true }); } catch { /* leaked */ } }
  }
}

/**
 * The argv with the command's usage flags in it, or the argv untouched.
 *
 * The whole augmentation is inside the guard, not just the call: a descriptor
 * that throws while building the argv must cost the numbers, never the call.
 * That is the same rule the record sites are under, one step earlier — here it
 * is the SPAWN itself that would be lost.
 */
function withUsageArgs(
  cmd: string[], capture: HeadlessUsageCapture | undefined, file: string | undefined,
): string[] {
  if (!capture) return cmd;
  try {
    const argv = capture.from === "side-file"
      ? capture.argv(cmd, file ?? "")
      : capture.argv(cmd);
    // An empty argv would spawn nothing at all, which is the one failure this
    // must not be able to cause.
    return argv.length > 0 ? argv : cmd;
  } catch {
    return cmd;
  }
}

/**
 * What the vendor said this call cost, or nothing.
 *
 * Nothing is the answer for every way this can go wrong — no descriptor, a side
 * file the CLI never wrote, an envelope in a shape nobody measured, a reader
 * that throws — and they are deliberately not distinguished. A caller cannot act
 * on the difference, and the property that matters is the one they share: the
 * call still returns its stdout and the record still carries its timings.
 */
function readUsage(
  capture: HeadlessUsageCapture | undefined, file: string | undefined, stdout: string,
): HeadlessUsageReading | null {
  if (!capture) return null;
  try {
    if (capture.from === "stdout") return capture.read(stdout);
    if (!file) return null;
    return capture.read(readFileSync(file, "utf8"));
  } catch {
    return null;
  }
}

/** A path for one spawn's usage file. Never reused: two calls in flight against
 *  one path would have the second read the first's numbers. */
function usageFilePath(): string {
  return join(tmpdir(), `antgrid-headless-usage-${crypto.randomUUID()}.json`);
}

/**
 * `ANTGRID_MODELWATCH_USAGE=0` spawns every CLI with the argv it had before any
 * of this existed.
 *
 * The one hazard a descriptor cannot parse its way out of: each flag was
 * verified against the version installed on the machine it was measured on, and
 * a CLI that does not recognise its own flag exits before it reaches the prompt.
 * That is the observer breaking the observed, and the switch is what a user
 * whose vendor moved underneath them can reach without a new build. Read per
 * spawn, like the log's own switch, so it applies to a running host.
 */
function usageCaptureEnabled(): boolean {
  return process.env.ANTGRID_MODELWATCH_USAGE !== "0";
}

/**
 * Build and record one model-call event, or do neither.
 *
 * The event is BUILT inside the guard, not merely recorded inside it: the
 * capture helpers run during the build, and they are the part a future arm or
 * redaction rule will grow. `Modelwatch.push` already swallows a subscriber's
 * throw, which is not the hazard here — every call to this sits inside
 * `runHeadless`'s own try, whose catch means "the spawn failed" and answers
 * null, so an unguarded throw would report a model call that ran perfectly as
 * one that never happened. In the catch block itself it would escape and reject
 * the caller's promise outright. The observer must never break the observed.
 */
function noteCall(build: () => Omit<ModelCallEvent, "seq" | "at">): void {
  try {
    modelwatch.record(build());
  } catch { /* an observer must never fail a spawn */ }
}

/** The attribution every record of this call carries, plus whatever this phase
 *  adds. Copied through from the caller rather than derived, because nothing
 *  about the ids, the tools, the reach or the requested model is visible from
 *  an argv. */
function callEvent(
  call: ModelCallContext, phase: ModelCallPhase, extra: Partial<ModelCallEvent>,
): Omit<ModelCallEvent, "seq" | "at"> {
  return {
    callId: call.callId, phase, purpose: call.purpose, attempt: call.attempt,
    requestedTool: call.requestedTool, actualTool: call.actualTool, reach: call.reach,
    requestedModel: call.requestedModel,
    terminalId: call.terminalId, conversationId: call.conversationId, projectId: call.projectId,
    ...extra,
  };
}

/**
 * A failed spawn's error CODE, never its message.
 *
 * The message is the runtime's text rather than ours, and it is free to quote
 * the command it could not run — which is the argv, whose tail is the prompt.
 * A code (`ENOENT`, `EACCES`) answers the same question and cannot carry one.
 */
function spawnErrorCode(err: unknown): string | undefined {
  const code = (err as { code?: unknown } | null | undefined)?.code;
  return typeof code === "string" ? code : undefined;
}

/**
 * A private directory for one spawn's redirected state, or null when the
 * command asked for none.
 *
 * Deleted on the way out, which is the whole point: these vars exist because
 * the CLI has no ephemeral switch, and a fixed path would accumulate a session
 * per call in a temp dir the OS does not reclaim on Windows.
 */
function makeScratchHome(vars?: string[]):
  { env: Record<string, string>; dispose: () => void } | null {
  if (!vars?.length) return null;
  let dir: string;
  try {
    dir = mkdtempSync(join(tmpdir(), "antgrid-headless-"));
  } catch (err) {
    // Falling through to the inherited value would run the spawn against the
    // user's REAL agent home and write a session into their history, which is
    // the one outcome these entries exist to prevent.
    log.warn("no scratch home for a headless spawn: %s", err);
    return null;
  }
  return {
    env: Object.fromEntries(vars.map((name) => [name, dir])),
    dispose: () => {
      // A spawn that outlived its kill still holds its store open, and Windows
      // refuses to unlink an open file. One leaked directory on the timeout
      // path beats throwing from a `finally` that owes the caller a result.
      try { rmSync(dir, { recursive: true, force: true }); } catch { /* leaked */ }
    },
  };
}

/**
 * The environment a headless spawn runs under.
 *
 * Bun.spawn's `env` REPLACES rather than merges, so this starts from the
 * bridge's own environment — the agent's auth lives there and PATH with it —
 * and edits three things out:
 *
 *   - the inherited TLS/proxy overrides every other agent spawn in the tree
 *     strips, because one inherited from the bridge's launcher breaks the
 *     agent's outbound TLS (see agents/claude-code/spawn.ts).
 *   - ANTGRID_TERMINAL_ID, stripped rather than merely left unset. agy and
 *     opencode install their Antgrid hooks GLOBALLY, so this spawn fires them
 *     too; both no-op without that variable, which is the only thing keeping a
 *     one-shot call from posting /session-title and /notify for a conversation
 *     that does not exist (`antgrid-agents/assets/antigravity/post-title.js`).
 *     It does NOT silence the project-tier hooks the integration installer writes —
 *     those resolve the port from `$ANTGRID_DIR/api.port` when the env is
 *     absent, so a call made inside a project that has them still fires one
 *     (`antgrid-agents/assets/hooks/on-stop`).
 *   - PWD, the bridge's own launch folder whenever a shell started it. Kilo's
 *     `run` takes its project from `$PWD` before the spawn cwd, so an inherited
 *     one names the wrong project: its config and instructions load and the
 *     model the naming probe resolved for this project is not the one used.
 */
function headlessEnv(overrides?: Record<string, string>): Record<string, string> {
  const { ANTGRID_TERMINAL_ID: _drop, PWD: _pwd, ...inherited } = process.env;
  const env = stripInheritedCertOverrides(stripParentClaudeSession(inherited) as Record<string, string>);
  return overrides ? { ...env, ...overrides } : env;
}

/** Logs a borrow once per call site that takes one, so a machine naming
 *  everything with one vendor's CLI is visible in the log rather than only in
 *  that vendor's bill. */
export function logBorrow(need: HeadlessNeed, requested: string, actual: string): void {
  if (requested === actual) return;
  log.info("running a %s call for %s with %s (no verified headless argv for %s)",
    need, requested, actual, requested);
}
