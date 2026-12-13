// Proof runs execute the task's allowed commands, exactly as the user wrote
// them, in a copy the bridge manages. The Lead's rules defend against being
// steered by text; the code a test command executes is trusted like the user's
// own test run: it runs as the user, outside any agent sandbox. So the runner
// pins an explicit shell argv, strips Antgrid's and the agent's variables from
// the environment, refuses any directory it did not create, kills the whole
// process tree on timeout or shutdown, and fails a run that changed git hooks
// or config.
//
// The runner never reads or writes the Lead store: the service reads the task
// facts under its lock, passes them in, and owns claims, commits and events.

import { createHash } from "node:crypto";
import * as childProcess from "node:child_process";
import type { ChildProcess } from "node:child_process";
import { cpSync, existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, rmSync, statSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { parse as parseYaml } from "yaml";
import { AGENTS } from "antgrid-agents/builtins";
import { stripAnsi } from "../ansi";
import { AbConfigSchema, resolveVariables, type ResolveContext } from "../config";
import { logger } from "../logger";
import { killChildTree, killProcessTree, processGroupSpawn } from "../terminal-session";
import { createKillOnCloseJob } from "../win32-process";
import { DEFAULT_SETUP_TIMEOUT_MS, planCopy } from "../worktrees/checkout-setup";
import { pathBelow } from "../worktrees/path-guard";
import { commandsEqual } from "./command-match";
import {
  COMMAND_MAX,
  LeadEvidenceSchema,
  LeadRefusal,
  PROOF_TAIL_CHARS,
  PROOF_TIMEOUT_MS,
  type LeadEvidence,
  type LeadGit,
  type LeadGoal,
  type LeadTask,
} from "./contracts";
import { isCleanTree, revParse } from "./git-integrate";

const log = logger.child({ component: "lead" });

export type ProofShell = "bash" | "powershell" | "sh";

const BASH_MISSING_EXIT = 127;
const UNREADABLE = "unreadable";
const SUMMARY_MAX = 60;
const LINE_MAX = 120;

export function proofShellFor(
  tool: string,
  platform: NodeJS.Platform = process.platform,
  spec: (id: string) => { leadWorkerShell?: "bash" } | undefined = (id) =>
    (AGENTS as Record<string, { leadWorkerShell?: "bash" } | undefined>)[id],
): ProofShell {
  if (spec(tool)?.leadWorkerShell === "bash") return "bash";
  return platform === "win32" ? "powershell" : "sh";
}

/** The allowed command goes in as one argument, never concatenated or templated. */
export function proofArgv(shell: ProofShell, command: string, bashPath?: string): string[] {
  switch (shell) {
    case "bash":
      return [bashPath as string, "-c", command];
    case "powershell":
      return ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", command];
    case "sh":
      return ["/bin/sh", "-c", command];
  }
}

/** Never a bare `bash` from PATH on Windows: that is usually WSL's launcher,
 *  which runs in another filesystem. */
export function resolveGitBash(
  env: NodeJS.ProcessEnv = process.env,
  which: (bin: string) => string | null = (bin) => Bun.which(bin),
  platform: NodeJS.Platform = process.platform,
): string | null {
  if (platform !== "win32") return existsSync("/bin/bash") ? "/bin/bash" : which("bash");
  const configured = env.CLAUDE_CODE_GIT_BASH_PATH;
  if (configured && isFile(configured)) return configured;
  const gitExe = which("git");
  if (!gitExe) return null;
  const candidates = [join(dirname(dirname(gitExe)), "bin", "bash.exe"), join(dirname(gitExe), "bash.exe")];
  return candidates.find(isFile) ?? null;
}

function isFile(path: string): boolean {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

/** The proof sees no Lead secret, run id or API port. Matching is
 *  case-insensitive because Windows environment keys are. */
export function scrubbedEnv(env: NodeJS.ProcessEnv = process.env): NodeJS.ProcessEnv {
  const out: NodeJS.ProcessEnv = {};
  for (const [key, value] of Object.entries(env)) {
    if (/^ANTGRID_/i.test(key) || /^CLAUDE/i.test(key)) continue;
    out[key] = value;
  }
  return out;
}

function canonical(path: string): string {
  try {
    return realpathSync.native(path);
  } catch {
    return resolve(path);
  }
}

function listFilesSorted(root: string): string[] {
  const out: string[] = [];
  const walk = (dir: string, prefix: string): void => {
    let entries: import("node:fs").Dirent[];
    try {
      entries = readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
      if (entry.isDirectory()) walk(join(dir, entry.name), rel);
      else out.push(rel);
    }
  };
  walk(root, "");
  return out.sort();
}

/**
 * A digest of everything that makes git run foreign code: the hooks, the
 * shared config and this worktree's config. A before/after pair of
 * "unreadable" never counts as unchanged, so a copy that cannot be read is
 * never vouched for.
 */
export async function hashGitSettings(git: LeadGit, checkoutPath: string): Promise<string> {
  const commonRun = await git(checkoutPath, ["rev-parse", "--git-common-dir"]);
  const dirRun = await git(checkoutPath, ["rev-parse", "--git-dir"]);
  if (commonRun.exitCode !== 0 || dirRun.exitCode !== 0) return UNREADABLE;
  const common = resolve(checkoutPath, commonRun.stdout.trim());
  const gitDir = resolve(checkoutPath, dirRun.stdout.trim());

  const hash = createHash("sha256");
  const feed = (label: string, file: string): void => {
    let bytes: Buffer | string;
    try {
      bytes = readFileSync(file);
    } catch {
      bytes = "<missing>";
    }
    hash.update(label);
    hash.update("\0");
    hash.update(bytes);
    hash.update("\0");
  };
  const hooks = join(common, "hooks");
  for (const rel of listFilesSorted(hooks)) feed(`hooks/${rel}`, join(hooks, rel));
  feed("config", join(common, "config"));
  feed("config.worktree", join(gitDir, "config.worktree"));
  return hash.digest("hex");
}

/** Bun's and Flutter's summary lines, nothing else: any other runner has no summary. */
export function summarizeTestOutput(tail: string): string | undefined {
  const number = new Intl.NumberFormat("en-US");
  const bun = /(\d+) pass\b[\s\S]*?(\d+) fail\b/.exec(tail);
  let text: string | undefined;
  if (bun) {
    text = `${number.format(Number(bun[1]))} pass, ${number.format(Number(bun[2]))} fail`;
  } else {
    let last: RegExpExecArray | null = null;
    const flutter = /\+(\d+)(?: -(\d+))?: (?:All tests passed|Some tests failed)/g;
    for (let m = flutter.exec(tail); m; m = flutter.exec(tail)) last = m;
    if (last) text = `${number.format(Number(last[1]))} pass, ${number.format(Number(last[2] ?? 0))} fail`;
  }
  return text !== undefined && text.length <= SUMMARY_MAX ? text : undefined;
}

export function proofLine(evidence: readonly LeadEvidence[]): string {
  const short = evidence[0]?.sha.slice(0, 7) ?? "";
  const withSummary = evidence.every((row) => row.summary);
  const full = evidence
    .map((row) => (withSummary ? `${row.command} → ${row.summary} · ${short}` : `${row.command} passed · ${short}`))
    .join(" · ");
  if (full.length <= LINE_MAX) return full;
  const cut = full.lastIndexOf(" · ", LINE_MAX);
  return cut > 0 ? full.slice(0, cut) : full.slice(0, LINE_MAX);
}

export function isFresh(evidence: LeadEvidence, currentTip: string | null): boolean {
  return evidence.cleanTree && evidence.exitCode === 0 && currentTip !== null && evidence.sha === currentTip;
}

function safeSegment(value: string): string {
  return value.replace(/[^A-Za-z0-9._-]/g, "_");
}

export function verifyCopyPath(abDir: string, projectId: string, taskId: string, sha: string): string {
  const root = join(abDir, "lead-verify");
  const path = join(root, safeSegment(projectId), `${safeSegment(taskId)}-${sha.slice(0, 8)}`);
  if (!pathBelow(root, path)) throw new LeadRefusal("INTERNAL", "The final check's copy path is outside its folder.");
  return path;
}

// ---------------------------------------------------------------------------
// Spawning
// ---------------------------------------------------------------------------

/** How long the pipes may stay open after the leader exits before they are cut. */
const STDIO_GRACE_MS = 2000;

/** Live proof children, so shutdown can kill what a restart would orphan. */
export class ProofChildren {
  private readonly live = new Set<ChildProcess>();

  track(proc: ChildProcess): () => void {
    this.live.add(proc);
    return () => {
      this.live.delete(proc);
    };
  }

  liveCount(): number {
    return this.live.size;
  }

  async killAll(): Promise<void> {
    const procs = [...this.live];
    this.live.clear();
    await Promise.all(procs.map((proc) => killChildTree(proc)));
  }
}

export type CommandRunner = (
  argv: string[],
  opts: { cwd: string; env: NodeJS.ProcessEnv; timeoutMs: number; children: ProofChildren },
) => Promise<{ exitCode: number | null; tail: string }>;

export const runArgv: CommandRunner = (argv, { cwd, env, timeoutMs, children }) =>
  new Promise((done) => {
    const [file, ...rest] = argv;
    let buffer = "";
    let timedOut = false;
    let settled = false;
    let untrack: (() => void) | undefined;
    let job: ReturnType<typeof createKillOnCloseJob> = null;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let graceTimer: ReturnType<typeof setTimeout> | undefined;
    let leaderPid: number | undefined;
    let exited = false;

    const settle = (result: { exitCode: number | null; tail: string }): void => {
      if (settled) return;
      settled = true;
      if (timer) clearTimeout(timer);
      if (graceTimer) clearTimeout(graceTimer);
      untrack?.();
      // Nothing a proof starts may outlive it: the job ends the rest of the
      // tree on Windows, and the leader's process group does elsewhere.
      job?.close();
      if (process.platform !== "win32" && leaderPid !== undefined) void killProcessTree(leaderPid);
      done(result);
    };

    let proc: ChildProcess;
    try {
      proc = childProcess.spawn(file, rest, {
        cwd,
        env,
        stdio: ["ignore", "pipe", "pipe"],
        windowsHide: true,
        ...processGroupSpawn(),
      });
    } catch (err) {
      settle({ exitCode: null, tail: `Error: ${(err as Error).message}` });
      return;
    }

    if (process.platform === "win32" && proc.pid !== undefined) {
      job = createKillOnCloseJob();
      if (job === null) log.debug("proof child runs without a kill-on-close job");
      else if (!job.assign(proc.pid)) {
        job.close();
        job = null;
      }
    }
    leaderPid = proc.pid;
    untrack = children.track(proc);

    const append = (chunk: Buffer | string): void => {
      buffer += chunk.toString();
      if (buffer.length > PROOF_TAIL_CHARS * 4) buffer = buffer.slice(-PROOF_TAIL_CHARS * 2);
    };
    proc.stdout?.on("data", append);
    proc.stderr?.on("data", append);

    const finish = (code: number | null): void =>
      settle({ exitCode: timedOut ? null : code, tail: stripAnsi(buffer).slice(-PROOF_TAIL_CHARS) });

    // A grandchild that outlives the shell keeps the inherited pipes open, so
    // 'close' may never fire; after the leader is gone the pipes are cut and
    // the run settles without waiting for them.
    const settleAfterGrace = (code: number | null): void => {
      if (graceTimer || settled) return;
      graceTimer = setTimeout(() => {
        proc.stdout?.destroy();
        proc.stderr?.destroy();
        finish(code);
      }, STDIO_GRACE_MS);
    };

    timer = setTimeout(() => {
      // A leader that exited just before the deadline is already settling
      // through the grace; its own exit code stands.
      if (exited) return;
      timedOut = true;
      void killChildTree(proc);
      // taskkill follows live parent links only; the job reaches orphans.
      job?.close();
      job = null;
      settleAfterGrace(null);
    }, timeoutMs);

    proc.on("error", (err) => settle({ exitCode: null, tail: `Error: ${err.message}` }));
    proc.on("exit", (code) => {
      exited = true;
      settleAfterGrace(code);
    });
    proc.on("close", (code) => finish(code ?? null));
  });

// ---------------------------------------------------------------------------
// Proof run
// ---------------------------------------------------------------------------

export interface ProofDeps {
  abDir: string;
  projectId: string;
  repoPath: string;
  git: LeadGit;
  now(): number;
  newId(): string;
  children: ProofChildren;
  withProjectLock<T>(fn: () => Promise<T>): Promise<T>;
  run?: CommandRunner;
  timeoutMs?: number;
  gitBash?: () => string | null;
  /** The environment the child inherits before scrubbing; tests inject one. */
  env?: NodeJS.ProcessEnv;
}

export interface ProofTarget {
  task: LeadTask;
  goal: LeadGoal;
  workerId: string;
  tool: string;
  checkoutPath: string;
  branch: string;
}

function bashMissingTail(): string {
  return process.platform === "win32" ? "Git Bash was not found." : "bash was not found.";
}

function shellBinary(shell: ProofShell, deps: ProofDeps): { bashPath?: string } | null {
  if (shell !== "bash") return {};
  const path = (deps.gitBash ?? (() => resolveGitBash()))();
  return path ? { bashPath: path } : null;
}

export async function runProof(
  deps: ProofDeps,
  args: { taskId: string; goalId: string; workerId: string; runId: string },
  target: ProofTarget,
): Promise<{ evidence: LeadEvidence[]; settingsChanged: boolean }> {
  const { task, goal } = target;
  const commands = goal.proof.kind === "commands" ? goal.proof.commands : [];
  const entries = commands.map((wanted) => {
    const entry = task.allowedCommands.find((allowed) => commandsEqual(allowed.command, wanted));
    if (!entry) {
      throw new LeadRefusal("PROOF_MISSING", `"${wanted}" is not in the task's allowed commands, so Antgrid will not run it.`);
    }
    return entry;
  });

  const cwd = canonical(target.checkoutPath);
  if (!existsSync(cwd) || !pathBelow(canonical(join(deps.abDir, "wt")), cwd)) {
    throw new LeadRefusal(
      "PROOF_MISSING",
      "This agent works in your project folder, so Antgrid cannot rerun its proof. Use a report goal.",
    );
  }

  const shell = proofShellFor(target.tool);
  const resolved = shellBinary(shell, deps);

  const shaBefore = await revParse(deps.git, cwd, "HEAD");
  if (shaBefore === null) throw new LeadRefusal("PROOF_MISSING", "The agent's copy has no commit.");
  const cleanBefore = await isCleanTree(deps.git, cwd);
  const settingsBefore = await hashGitSettings(deps.git, cwd);

  const started = deps.now();
  log.info({ taskId: args.taskId, goalId: args.goalId, runId: args.runId, commands: entries.length, shell }, "lead_proof_started");

  const runner = deps.run ?? runArgv;
  const results: { command: string; exitCode: number | null; tail: string; startedAt: number; finishedAt: number }[] = [];
  for (const entry of entries) {
    const startedAt = deps.now();
    let outcome: { exitCode: number | null; tail: string };
    if (resolved === null) {
      outcome = { exitCode: BASH_MISSING_EXIT, tail: bashMissingTail() };
    } else {
      outcome = await runner(proofArgv(shell, entry.command, resolved.bashPath), {
        cwd,
        env: scrubbedEnv(deps.env),
        timeoutMs: deps.timeoutMs ?? PROOF_TIMEOUT_MS,
        children: deps.children,
      });
    }
    results.push({ command: entry.command, ...outcome, startedAt, finishedAt: deps.now() });
  }

  const shaAfter = await revParse(deps.git, cwd, "HEAD");
  const cleanAfter = await isCleanTree(deps.git, cwd);
  const settingsAfter = await hashGitSettings(deps.git, cwd);
  const settingsChanged = !(settingsBefore === settingsAfter && settingsBefore !== UNREADABLE);
  const cleanTree = cleanBefore && cleanAfter && shaBefore === shaAfter && !settingsChanged;

  const evidence = results.map((result) =>
    LeadEvidenceSchema.parse({
      id: deps.newId(),
      taskId: args.taskId,
      goalId: args.goalId,
      kind: "proof",
      workerId: args.workerId,
      branch: target.branch,
      sha: shaBefore,
      cleanTree,
      command: result.command,
      exitCode: result.exitCode,
      outputTail: result.tail,
      shell,
      summary: summarizeTestOutput(result.tail),
      startedAt: result.startedAt,
      finishedAt: result.finishedAt,
    }),
  );

  log.info(
    {
      runId: args.runId,
      exitCodes: results.map((result) => result.exitCode),
      timedOut: results.some((result) => result.exitCode === null),
      settingsChanged,
      ms: deps.now() - started,
    },
    "lead_proof_finished",
  );
  return { evidence, settingsChanged };
}

// ---------------------------------------------------------------------------
// Final check
// ---------------------------------------------------------------------------

/** The check's copy could not be made: the merge stands and the user is asked,
 *  because a failure to look is not a failure of the code. */
export class FinalCheckBlocked extends Error {
  constructor(readonly reason: string) {
    super(reason);
    this.name = "FinalCheckBlocked";
  }
}

export interface FinalCheckPlan {
  commands: { command: string; shell: ProofShell }[];
  preMergeBaseSha: string;
}

async function removeCopy(deps: Pick<ProofDeps, "repoPath" | "git">, path: string): Promise<boolean> {
  await deps.git(deps.repoPath, ["worktree", "remove", "--force", "--force", path]);
  if (existsSync(path)) {
    try {
      rmSync(path, { recursive: true, force: true });
    } catch (err) {
      log.warn({ code: (err as NodeJS.ErrnoException).code }, "lead_verify_copy_remove_failed");
    }
  }
  return !existsSync(path);
}

/** Setup comes from the base as it was before the merge: the merged tree's
 *  antgrid.yaml is worker-written, and reading it would run a step nobody allowed. */
async function readSetup(deps: ProofDeps, plan: FinalCheckPlan) {
  const shown = await deps.git(deps.repoPath, ["show", `${plan.preMergeBaseSha}:antgrid.yaml`]);
  if (shown.exitCode !== 0) return null;
  let parsed: unknown;
  try {
    parsed = parseYaml(shown.stdout);
  } catch {
    log.warn({ issues: 1 }, "lead_final_check_config_unreadable");
    return null;
  }
  if (parsed === null || parsed === undefined) return null;
  const result = AbConfigSchema.safeParse(parsed);
  if (!result.success) {
    log.warn({ issues: result.error.issues.length }, "lead_final_check_config_unreadable");
    return null;
  }
  return result.data.worktree?.setup ?? null;
}

export async function runFinalCheck(
  deps: ProofDeps,
  args: { taskId: string; base: string; sha: string },
  plan: FinalCheckPlan,
): Promise<LeadEvidence[]> {
  if (plan.commands.length === 0) return [];
  const path = verifyCopyPath(deps.abDir, deps.projectId, args.taskId, args.sha);
  const runner = deps.run ?? runArgv;
  const timeoutMs = deps.timeoutMs ?? PROOF_TIMEOUT_MS;

  try {
    await deps.withProjectLock(async () => {
      if (existsSync(path)) {
        const gone = await removeCopy(deps, path);
        await deps.git(deps.repoPath, ["worktree", "prune"]);
        if (!gone) throw new FinalCheckBlocked("A file in the previous check's copy is still in use.");
      }
      try {
        mkdirSync(dirname(path), { recursive: true });
      } catch {
        throw new FinalCheckBlocked("Git could not create the check's copy.");
      }
      const added = await deps.git(deps.repoPath, ["worktree", "add", "--detach", path, args.sha]);
      if (added.exitCode !== 0) throw new FinalCheckBlocked("Git could not create the check's copy.");
    });

    const rows: LeadEvidence[] = [];
    const row = async (
      command: string,
      shell: ProofShell,
      outcome: { exitCode: number | null; tail: string },
      startedAt: number,
    ): Promise<LeadEvidence> =>
      LeadEvidenceSchema.parse({
        id: deps.newId(),
        taskId: args.taskId,
        kind: "final_check",
        branch: args.base,
        sha: args.sha,
        cleanTree: await isCleanTree(deps.git, path),
        command,
        exitCode: outcome.exitCode,
        outputTail: outcome.tail,
        shell,
        summary: summarizeTestOutput(outcome.tail),
        startedAt,
        finishedAt: deps.now(),
      });

    const setup = await readSetup(deps, plan);
    const setupShell = plan.commands[0].shell;
    const setupBash = shellBinary(setupShell, deps);
    if (setup && setup.steps.length > 0) {
      const budgetEnd = deps.now() + (setup.timeoutMs ?? DEFAULT_SETUP_TIMEOUT_MS);
      const ctx: ResolveContext = { projectPath: deps.repoPath, checkoutPath: path, baseBranch: args.base };
      for (const step of setup.steps) {
        const startedAt = deps.now();
        let failure: { exitCode: number | null; tail: string } | null = null;
        if (step.copy) {
          try {
            for (const entry of step.copy) {
              const pair = planCopy(entry, ctx, step.name, deps.repoPath, path);
              if (existsSync(pair.from)) cpSync(pair.from, pair.to, { recursive: true });
            }
          } catch (err) {
            failure = { exitCode: 1, tail: `Error: ${(err as Error).message}`.slice(-PROOF_TAIL_CHARS) };
          }
        } else if (step.run) {
          const workingDir = step.workingDir ? resolve(path, resolveVariables(step.workingDir, ctx)) : path;
          if (workingDir !== path && !pathBelow(path, workingDir)) {
            failure = { exitCode: 1, tail: `Error: workingDir for step "${step.name}" escapes the copy` };
          } else if (setupBash === null) {
            failure = { exitCode: BASH_MISSING_EXIT, tail: bashMissingTail() };
          } else {
            const stepEnv = Object.fromEntries(
              Object.entries(step.env ?? {}).map(([key, value]) => [key, resolveVariables(value, ctx)]),
            );
            const outcome = await runner(proofArgv(setupShell, resolveVariables(step.run, ctx), setupBash.bashPath), {
              cwd: workingDir,
              env: { ...scrubbedEnv(deps.env), ...stepEnv },
              timeoutMs: Math.max(1, budgetEnd - deps.now()),
              children: deps.children,
            });
            if (outcome.exitCode !== 0) failure = outcome;
          }
        }
        if (failure) {
          rows.push(await row(`setup: ${step.name}`.slice(0, COMMAND_MAX), setupShell, failure, startedAt));
          return rows;
        }
      }
    }

    for (const planned of plan.commands) {
      const startedAt = deps.now();
      const resolved = shellBinary(planned.shell, deps);
      const outcome =
        resolved === null
          ? { exitCode: BASH_MISSING_EXIT, tail: bashMissingTail() }
          : await runner(proofArgv(planned.shell, planned.command, resolved.bashPath), {
              cwd: path,
              env: scrubbedEnv(deps.env),
              timeoutMs,
              children: deps.children,
            });
      rows.push(await row(planned.command, planned.shell, outcome, startedAt));
    }
    return rows;
  } finally {
    await deps
      .withProjectLock(async () => {
        if (!(await removeCopy(deps, path))) log.warn({ taskId: args.taskId }, "lead_verify_copy_left_behind");
        await deps.git(deps.repoPath, ["worktree", "prune"]);
      })
      .catch((err) => log.warn({ taskId: args.taskId, err: (err as Error).message }, "lead_verify_copy_cleanup_failed"));
  }
}

/** Startup cleanup of copies a crash or a locked file left behind. */
export async function sweepVerifyCopies(
  deps: Pick<ProofDeps, "abDir" | "projectId" | "repoPath" | "git" | "withProjectLock">,
): Promise<void> {
  const root = join(deps.abDir, "lead-verify", safeSegment(deps.projectId));
  let names: string[];
  try {
    names = readdirSync(root);
  } catch {
    return;
  }
  if (names.length === 0) return;
  await deps.withProjectLock(async () => {
    for (const name of names) await removeCopy(deps, join(root, name));
    await deps.git(deps.repoPath, ["worktree", "prune"]);
  });
}
