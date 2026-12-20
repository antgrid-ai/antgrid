import { CodexDriver, type CodexEndpoint } from "./chat-backend";
import { isAbsolute, join } from "node:path";
import { spawnCodex } from "./spawn";
import { codexLeadMcpArgs } from "./mcp";
import type { StructuredDriver } from "../../structured/structured-driver";
import type { DriverCtx, DriverWorkerProfile } from "../types";

// Chat spawns take only the top-level notify=[...] program and the MCP
// overrides from augmentAgentLaunch, not its hooks.* args. app-server does
// accept those hooks (checked on 0.167.1, 0.169.0 and 0.171.0-alpha.7), but a
// chat slot is fed by the in-process driver tap and drops hook posts for it
// (onHandlerEvent in agent-core.ts), so passing them would only add hook spawns.
export function codexChatAugmentArgs(augArgs: string[]): string[] {
  const args: string[] = [];
  for (let i = 0; i < augArgs.length - 1; i++) {
    if (augArgs[i] !== "-c") continue;
    const setting = augArgs[++i]!;
    if (setting.startsWith("notify=") || setting.startsWith("mcp_servers.")) {
      args.push("-c", setting);
    }
  }
  return args;
}

// Unified exec (exec_command/write_stdin with persistent background sessions)
// is default-ON everywhere EXCEPT Windows builds (codex features/src/lib.rs:
// `default_enabled: !cfg!(windows)`). Background-task tracking depends on it,
// so force it on explicitly — a no-op where it's already the default. Uses the
// top-level scalar key (safest for app-server's -c parser).
export function codexUnifiedExecArgs(): string[] {
  return ["-c", "experimental_use_unified_exec_tool=true"];
}

/** The narrow git paths a linked-worktree commit writes. Never the common dir itself:
 *  its hooks and config run code the next time anyone runs git in the project. */
export function codexWorkerWritableRoots(roots: DriverWorkerProfile["gitRoots"]): string[] {
  // A worker in the project folder commits nothing, so it gets only the sandbox's own workspace root.
  if (roots === undefined) return [];
  // A relative or escaping root would widen the sandbox.
  if (!isAbsolute(roots.common)) throw new Error("worker git roots must be absolute");
  const family = roots.branchFamily.split("/");
  if (
    !roots.worktreeId || /[\\/]/.test(roots.worktreeId) || roots.worktreeId.includes("..")
    || family.some((seg) => seg === "" || seg === "." || seg === "..")
  ) throw new Error("unsafe worker git roots");
  return [
    join(roots.common, "objects"),
    join(roots.common, "worktrees", roots.worktreeId),
    join(roots.common, "refs", "heads", ...family),
    join(roots.common, "logs", "refs", "heads", ...family),
  ];
}

// `exited` is optional so a test double without a real process stays valid.
type CodexProcess = { endpoint: CodexEndpoint; failureDiagnosis: Promise<string | null>; kill: () => Promise<void>; exited?: Promise<number> };

export function createDriver(
  ctx: DriverCtx,
  spawn: (opts: Parameters<typeof spawnCodex>[0]) => CodexProcess = spawnCodex,
): StructuredDriver {
  let spawned: CodexProcess | undefined;
  let closed = false;
  const registrations: Array<(endpoint: CodexEndpoint) => void> = [];
  const endpoint: CodexEndpoint = {
    request: (method, params) => {
      if (closed || !spawned) return Promise.reject(new Error("Codex backend is not running"));
      return spawned.endpoint.request(method, params);
    },
    notify: (method, params) => {
      if (!closed && spawned) spawned.endpoint.notify(method, params);
    },
    onNotification: (method, handler) => { registrations.push((ep) => ep.onNotification(method, handler)); },
    onRequest: (method, handler) => { registrations.push((ep) => ep.onRequest(method, handler)); },
    onClose: (handler) => { registrations.push((ep) => ep.onClose(handler)); },
    dispose: () => { closed = true; spawned?.endpoint.dispose(); },
  };
  // Assigned in start(), after the driver is built; only read from inside it.
  let guidance: Promise<string | undefined> | undefined;
  const driver = new CodexDriver({
    onAgentSession: ctx.onAgentSession,
    onExited: ctx.onExited,
    sessionId: ctx.sessionId,
    endpoint,
    sendMessage: ctx.send,
    cwd: ctx.projectPath,
    // failureDiagnosis settles only when the codex process is gone; if
    // start failed while the process somehow lives on, give up quickly
    // and let the original error surface instead of hanging startChat.
    diagnoseStartFailure: () =>
      spawned ? Promise.race([spawned.failureDiagnosis, Bun.sleep(1_500).then(() => null)]) : Promise.resolve(null),
    memoryGuidance: () => guidance ?? Promise.resolve(undefined),
    lead: ctx.lead ? { instructions: ctx.lead.instructions, onReadOnlyViolation: ctx.lead.onReadOnlyViolation } : undefined,
    worker: ctx.worker
      ? { writableRoots: codexWorkerWritableRoots(ctx.worker.gitRoots), ...(ctx.worker.gitRoots ? { gitCommonDir: ctx.worker.gitRoots.common } : {}), mode: ctx.worker.mode ?? "default" }
      : undefined,
  });
  // Tie the spawned process lifetime to the driver's dispose. dispose
  // resolves only once codex has fully exited (spawned.kill awaits
  // proc.exited) so the manager can serialize a stop→start handoff — codex's
  // global ~/.codex sqlite lock must be released before a restart spawns.
  const origDispose = driver.dispose.bind(driver);
  let disposal: Promise<void> | undefined;
  driver.dispose = () => disposal ??= (async () => {
    try { await origDispose(); }
    finally { closed = true; await spawned?.kill(); }
  })();
  const start = driver.start.bind(driver);
  let starting: Promise<void> | undefined;
  const owned: StructuredDriver = driver;
  owned.start = (resumeId, signal) => {
    if (closed || disposal) return Promise.reject(new Error("Codex backend is disposed"));
    if (signal?.aborted) return Promise.reject(signal.reason);
    return starting ??= (async () => {
      const chatAug = ctx.chatAugment();
      // Started before the spawn so Memory's status read overlaps codex startup.
      // The Lead's Memory server carries its own usage notes.
      guidance = ctx.lead ? undefined : ctx.memoryGuidance?.();
      // The Lead's argv is rendered here from its own profile and ignores the
      // augmentation, so no session-bus or notify entry can reach it; its Memory
      // server comes from the profile. A worker's mode is set by its thread and turn params, never by the bypass argv.
      const args = ctx.lead
        ? ["app-server", ...codexUnifiedExecArgs(), ...codexLeadMcpArgs(ctx.lead.mcp, ctx.lead.memory)]
        : [
          "app-server", ...codexUnifiedExecArgs(),
          ...(ctx.approvalPolicy === "bypass" && !ctx.worker
            ? ["-c", 'approval_policy="never"', "-c", 'sandbox_mode="danger-full-access"']
            : []),
          ...codexChatAugmentArgs(chatAug.args),
        ];
      spawned = spawn({
        cwd: ctx.projectPath,
        args,
        env: chatAug.env,
      });
      void spawned.exited?.then((code) => driver.processExited(code), () => driver.processExited(null));
      for (const register of registrations) register(spawned.endpoint);
      ctx.emitUpdateCheck();
      return start(resumeId);
    })();
  };
  return driver;
}
