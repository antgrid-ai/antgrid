// Declaration only, and deliberately so: this module has no runtime imports,
// which is what lets `terminal-session.ts` read `ETX` from here. The reverse
// import cycles through `tool-detector` back into this directory and leaves
// the spec table below reading a constant still in its temporal dead zone.

import type { BridgeCommand, HookCommand } from "../hook-command";
import type { HookInvocation, HookPath, HookPost, HookStdoutProfile } from "./hook-posts";
import type { AbMessage } from "../protocol";
import type { HandoffEventsFn } from "./handoff/events";
import type { HandoffSnapshotFn } from "./handoff/types";
import type { StructuredDriver } from "../structured/structured-driver";
import type { TerminalLaunchRequest, PreparedTerminalLaunch } from "./terminal-launch";

/**
 * The provider-lifecycle subset of the lifecycle events a chat driver can raise:
 * the terminal is already bound by the factory, and a driver never reports a
 * blocking prompt this way.
 *
 * Deliberately a driver dep rather than a wire frame: opencode re-reports its
 * limit on every retry attempt, and one `agent:error` per attempt would flood
 * the app transcript with noise about a wait it is already handling.
 */
export interface DriverLifecycleEvent {
  event: "limit_hit" | "limit_cleared" | "turn_failed";
  resetsAt?: number;
  errorClass?: string;
  selfResuming?: boolean;
}

/** Built-in IDs only; extension registries accept trusted, host-registered string IDs. */
export type AgentKey =
  | "claude-code"
  | "codex"
  | "opencode"
  | "cursor-agent"
  | "github-copilot"
  | "antigravity"
  | "kilo"
  | "kimi"
  | "mistral-vibe";

/**
 * Inputs to a spec's `env`. `abDir` is passed in rather than resolved inside
 * because SessionManager launches against its own storeDir, which is not always
 * the process-wide `resolveAbDir()`.
 */
export interface LaunchEnvCtx {
  abDir: string;
}

/** An agent's own on-disk updater state, when it keeps one (codex's
 *  ~/.codex/version.json). Two things we can read for free: a `latest_version`
 *  hint that lets detection work offline, and the `dismissed_version` the user
 *  already declined in the agent's own UI, which we honor rather than re-ask. */
export interface AgentUpdateState {
  latest_version?: string;
  dismissed_version?: string | null;
}

/** How an agent updates itself in place — the whole per-agent surface of the
 *  update path, which is otherwise agent-agnostic (see src/update/). */
export interface CliAgentUpdate {
  /** npm package whose dist-tags.latest is the "latest" authority. */
  npmPackage: string;
  /** PATH binary name to resolve (realpath) for --version and the updater.
   *  Not always the registry key: claude-code's binary is `claude`. */
  command: string;
  /** argv for the CLI's own self-updater (codex/claude `update`, opencode
   *  `upgrade` — the divergence this field exists to record). A function gets
   *  the installed version (null when unreadable), for a CLI whose updater
   *  takes different arguments across its own major versions. */
  updateArgs: string[] | ((installed: string | null) => string[]);
  /** Reads this agent's updater state. Absent = no such file, and detection
   *  runs npm-only with app-side dismissal. */
  readState?: () => AgentUpdateState | null;
}

export interface AgentUpdateOperation {
  check(scope: import("../run-scope").AgentRunScope): Promise<{ installed: string; latest: string } | null>;
  apply(scope: import("../run-scope").AgentRunScope): Promise<{ exitCode: number; output: string }>;
}
export type AgentUpdate = CliAgentUpdate | AgentUpdateOperation;

/** Inputs a hook profile needs to turn one invocation into loopback API posts.
 *  `terminalId` is absent whenever the agent's plugin host dropped our env.
 *  `readStdin` is injected rather than read from `process.stdin` so a profile
 *  stays testable, and so an agent that takes its payload on argv can decline to
 *  drain a pipe it knows is empty. */
export interface HookPostCtx {
  port: number;
  terminalId?: string;
  readStdin: () => Promise<string>;
}

/** Additive argv/env for one spawn of an agent, produced by its hook profile's
 *  `inject`. */
export interface LaunchAugmentation {
  args: string[];
  env: Record<string, string>;
  /** False when a filesystem-backed integration could not be installed, so the
   * caller keeps OSC notifications enabled for this spawn. */
  notificationsInjected?: boolean;
  observation?: TerminalObservationAvailability;
  /** The MCP profile went in without the Memory server because Memory was
   * off, so a relaunch after it is turned on would add it. Unset when the
   * profile failed soft: a relaunch would not fix that. */
  memoryWithheld?: true;
}

export interface TerminalObservationAvailability {
  notifications: boolean;
  titles: boolean;
  handler: boolean;
  turnStart: boolean;
  turnEnd: boolean;
  hookAlive: boolean;
}

/** Inputs to a hook profile's `inject`, one per spawn. `cursorDir` overrides the
 *  machine-global `~/.cursor` that only cursor-agent writes into. `hookCommand`
 *  is the rendered `bridge hook` invocation to bake into the agent's own config;
 *  it is passed in rather than resolved per agent so one spawn cannot mix a
 *  compiled and a dev-mode command. */
export interface HookInjectCtx {
  mode?: "terminal" | "chat";
  abDir: string;
  cursorDir?: string;
  /** Isolates Kimi's user-level hook config in tests. */
  kimiHome?: string;
  /** Isolates Vibe's user-level hook config in tests. */
  vibeHome?: string;
  /** Overrides the machine-global `~/.gemini/config` that only antigravity
   *  writes into. Test seam, same role as `cursorDir`. */
  geminiConfigDir?: string;
  hookCommand: HookCommand;
  /** True only when the MCP profile (run first) really registered the memory
   *  server for this launch. */
  memoryRegistered?: boolean;
}

/** Inputs to an MCP profile's `inject`, one per spawn. `mcpCommand` is the
 *  rendered `bridge mcp` invocation to bake into the agent's own MCP config; it
 *  is passed in for the same reason `HookInjectCtx.hookCommand` is — one spawn
 *  must not be able to mix a compiled and a dev-mode self-invocation, and the
 *  augmenter derives both from a single decision.
 *
 *  Deliberately carries no `apiPort` or `terminalId`: the server resolves its
 *  own session from `ANTGRID_API_PORT`/`ANTGRID_TERMINAL_ID` in the environment
 *  the bridge stamps on every PTY after launch prep, so the values do not exist
 *  yet at injection time. A profile makes them reach the server by inheritance,
 *  by the agent expanding them in the entry, or by name-forwarding (codex and
 *  cursor strip the MCP child's environment) — never by baking them in — and
 *  one injected entry then serves every terminal on the machine. */
export interface McpInjectCtx {
  abDir: string;
  mcpCommand: BridgeCommand;
  memoryMcpCommand?: BridgeCommand;
}

export interface McpProfile {
  /** Points this agent at the bridge's own MCP server for one spawn: the argv
   *  it needs plus whatever config file has to exist on disk first. Same
   *  fail-open contract as `HookProfile.inject` — a throw costs the tools, never
   *  the spawn. */
  inject: (ctx: McpInjectCtx) => LaunchAugmentation;
}

/** Launch facts of the project's Lead. */
export interface DriverLeadProfile {
  instructions: string;
  mcp: {
    /** The bridge's own `mcp` subcommand; the `lead` profile is chosen by ANTGRID_MCP_PROFILE in the env. */
    command: BridgeCommand;
    toolNames: readonly string[];
    /** Only the Lead-only config-file transport reads it; the bridge always fills it. */
    claudeConfigPath?: string;
  };
  /** The Memory server's command, set only when Memory is on for this launch. The Lead renders it from here
   *  because the shared MCP config also carries the session-bus server, which the Lead must never load. */
  memory?: { command: BridgeCommand };
  onReadOnlyViolation: (detail: string) => void;
}

/** auto: the vendor's own checker decides most commands. default: the vendor's own default, which asks the user before edits and commands. full: commands run without asking. The bridge judges none of them. */
export type WorkerPermissionMode = "auto" | "default" | "full";

/** Launch facts of a lead-made worker. Each driver renders only what its vendor needs. */
export interface DriverWorkerProfile {
  /** How freely the worker runs commands. Absent means "default", the strictest, so a profile that omits it fails safe. */
  mode?: WorkerPermissionMode;
  checkoutPath: string;
  /** Absent for a worker running in the user's own project folder, which has no worktree git paths of its own to open up. */
  gitRoots?: { common: string; worktreeId: string; branchFamily: string };
}

export interface DriverExit {
  /** Null for a death by signal or when the code is unknown. */
  exitCode: number | null;
}

/**
 * Everything a chat driver needs that StructuredAgentManager does not carry:
 * the project it runs in, and the bridge-side sinks it writes back into. The
 * sinks are pre-bound to this session so a driver never has to know its own slot
 * id twice. `chatAugment` is a thunk because calling it materializes plugin
 * files on disk — a driver that needs no title injection must not pay for one.
 */
export interface DriverCtx {
  scope: import("../run-scope").AgentRunScope<import("../protocol").AgentOutputEvent>;
  sessionId: string;
  send: (m: AbMessage) => void;
  projectPath: string;
  projectId: string;
  approvalPolicy: ApprovalPolicy;
  chatAugment: () => { args: string[]; env: Record<string, string> };
  /** Memory guidance for this run, `undefined` unless the last `chatAugment`
   *  registered the Memory server and Memory is on, unpaused and answers in
   *  time. Same gate as the hook path, so a driver that injects guidance itself
   *  honours a pause the way terminal agents do. Call after `chatAugment`. */
  memoryGuidance?: () => Promise<string | undefined>;
  /** Set only for the project's current Lead row; selects the read-only profile. */
  lead?: DriverLeadProfile;
  /** Set for every lead-made worker. Its mode comes from the Lead, never from `approvalPolicy`. */
  worker?: DriverWorkerProfile;
  /** Persist the agent-native resume id for this slot (overwrite-latest). */
  onAgentSession: (agentSessionId: string) => void;
  /** Report that the provider stopped serving this session (limit or outage) so
   *  the session's observer parks instead of going silent. Optional: a driver with no
   *  structured signal for it changes nothing by leaving it unused. */
  onLifecycle?: (evt: DriverLifecycleEvent) => void;
  /** The backend's own process ended after start() resolved, without dispose(). The host marks the slot stopped. Never called after dispose(), after a Lead read-only stop, or for a process that dies before start() resolves (start() rejects instead). */
  onExited?: (exit: DriverExit) => void;
  /** Fire the advisory "a newer <tool> exists" nudge for this start. */
  emitUpdateCheck: () => void;
}

export type ApprovalPolicy = "default" | "bypass";

export interface AgentApprovalPolicy {
  terminal?: true;
  chat?: true;
  risk: "bypasses-approvals" | "bypasses-approvals-and-sandbox";
}

/**
 * Constructs the driver synchronously without acquiring a provider process.
 * Startup acquires resources only after the host owns the disposal handle;
 * a failed start must leave every acquired resource reachable by dispose().
 */
export type SpecDriverFactory = (ctx: DriverCtx) => StructuredDriver;

/** Inputs to a spec's `transcript`. `codexHome` / `opencodeDbPath` are test
 *  seams; production omits both and each reader falls back to the real home. */
export interface TranscriptOpts {
  maxMsgs: number;
  transcriptPath?: string;
  agentSessionId?: string;
  codexHome?: string;
  opencodeDbPath?: string;
}

/** The bridge-owned source material an agent adapter may snapshot for a fork
 * handoff. Neither field is ever client supplied. */
export interface ForkHandoffOpts extends TranscriptOpts {
  projectPath: string;
  terminalTranscript?: string;
}

/** Required fork contract for every registry agent. The adapter owns the
 * provider-specific read and the normalized handoff shape. */
export interface AgentForkSupport {
  decodeLegacyArgs?: (args: readonly string[]) => string | undefined;
  /** `native-fork` means a terminal launch can ask the provider to clone a
   * concrete native session. The handoff remains the safe fallback when that
   * native id was never observed. */
  kind: "native-fork" | "native-transcript" | "terminal-transcript";
  /** The provider's native fork stays bound to the source conversation's
   * working directory, so resumed in another checkout it would run against the
   * source's tree. A fork into a new workspace takes the handoff instead. */
  nativeForkKeepsWorkspace?: true;
  /** Copies the provider's own transcript into `opts.outDir`. Required so a new
   * agent cannot ship without deciding; an agent with no readable store
   * resolves `undefined` and the bridge hands off the terminal scrollback. */
  snapshot: HandoffSnapshotFn;
  /** Normalizes the snapshot in `dir` into events for the excerpt. Required so
   * an agent cannot ship a snapshot nothing can summarize; an agent with no
   * parser of its own uses the scrollback one. */
  events: HandoffEventsFn;
}

/** Inputs to a spec's `resolveTitle`. The `*Home` fields are test seams. */
export interface TitleArgs {
  sessionId: string;
  transcriptPath?: string;
  codexHome?: string;
  copilotHome?: string;
  antigravityHome?: string;
}

/** Inputs to a spec's `resumable`. The `*Home` fields are test seams. */
export interface ResumableArgs {
  agentSessionId: string;
  transcriptPath?: string;
  /** Where the resume will run, for a store that keeps conversations per directory. */
  cwd?: string;
  codexHome?: string;
  copilotHome?: string;
}

/**
 * A title read from an agent's own store, tagged with how good it actually is.
 *
 * `kind` is load-bearing, not description, and there are deliberately only two
 * values a resolver may report:
 *
 *   "manual"        — a name the USER typed at the agent (Claude's
 *                     `custom-title`, agy's `/rename`). Their intent, so it
 *                     outranks the one we generate.
 *   "first-message" — an echo of the opening prompt. Better than "Session 3"
 *                     and nothing else; it is what we generate a title to
 *                     REPLACE, and the caller keeps it only until ours lands.
 *
 * There is no value for a title the AGENT generated for itself. Reading those
 * made naming depend on whether a given agent happens to name conversations,
 * how good its names are, and when it writes them — which differed per agent
 * and left the sessions of agents that never name (codex's CLI, every
 * headless/SDK run) echoing the opening prompt forever. Antgrid names sessions
 * itself now, uniformly, from the first user message (see ./title-generate.ts).
 * A resolver that finds an agent-written name must drop it, not report it.
 */
export interface ResolvedTitle {
  title: string;
  kind: "manual" | "first-message";
}

/**
 * How far a headless spawn of an agent's CLI may reach.
 *
 * It describes the ARGV, not the agent: one CLI has a different shape per reach
 * (claude denies write tools for a naming run and allows read tools for a
 * judge), so an agent declares one entry per reach it has a verified command
 * for. Ordered tightest-first — {@link pickHeadless} relies on that.
 *
 *   "sealed"     — no tools at all; everything the model may use is in the prompt.
 *   "readonly"   — the argv provably restricts the tool to reads.
 *   "transcript" — the restriction is config-level and unverified, so the spawn
 *                  is never handed a transcript path it could act on.
 */
export const HEADLESS_REACHES = ["sealed", "readonly", "transcript"] as const;
export type HeadlessReach = (typeof HEADLESS_REACHES)[number];

/**
 * One verified non-interactive invocation of an agent's CLI: a prompt in, the
 * model's answer on stdout, nothing persisted.
 *
 * Its own type because the runner may execute one agent's command for ANOTHER
 * agent's work — see resolveHeadless in ./headless.ts.
 */
export interface HeadlessCommand {
  cmd: (prompt: string, model?: string) => string[];
  /** Merged over the bridge's environment for this spawn ONLY — never for a
   *  terminal session, which is the spec-level `env`. */
  env?: Record<string, string>;
  /**
   * Env vars to point at a private, empty directory that lives exactly as long
   * as the spawn — the runner creates one, sets every name here to it, and
   * deletes it afterwards (see runHeadless).
   *
   * For a CLI with no ephemeral switch, whose state therefore has to be
   * redirected rather than turned off. A fixed path under the temp dir is not
   * enough: it is the AGENT's store, so it keeps every session it is ever
   * pointed at — one measured copilot run left ~51KB of session-state plus a
   * 352KB uncheckpointed WAL, in a directory Windows never reclaims. Per-spawn
   * makes the ceiling one call rather than the machine's lifetime.
   *
   * Only for state that is safe to lose: a var carrying CREDENTIALS must never
   * be listed, or every spawn starts signed out (COPILOT_HOME is listable
   * precisely because copilot's auth is not under it — measured; vibe's home is
   * the counter-example).
   */
  scratchEnv?: string[];
  /**
   * HOW this argv keeps the run out of the user's own history. Stated rather
   * than assumed because nothing else can check it: no passing test can tell a
   * spawn that persisted a session from one that did not, and every run that
   * does shows up in the user's own `--resume` picker forever.
   *
   *   "flag"            — an explicit off switch, argv or env (claude's
   *                       --no-session-persistence, codex's --ephemeral).
   *   "ephemeral-store" — `env` or `scratchEnv` points the agent's store
   *                       somewhere disposable (opencode's OPENCODE_DB=:memory:,
   *                       copilot's per-spawn COPILOT_HOME).
   *   "stateless"       — the CLI writes no history in this mode at all.
   *
   * An agent whose CLI offers none of the three gets no entry at that reach:
   * absence costs a borrowed spawn, a wrong claim costs the user's history.
   */
  noHistory: "flag" | "ephemeral-store" | "stateless";
  /**
   * How this argv is asked for what the call actually cost, and how to read the
   * answer. Absent = nobody has run this CLI's usage flag and captured what it
   * emits, so the call is spawned exactly as it is today and its record carries
   * timings and no numbers.
   *
   * Absence is the default and costs nothing, which is the same rule the rest of
   * this record is under: a usage descriptor written from a vendor's docs rather
   * than from a capture would put invented numbers on the machine's own spend
   * ledger, and there is nothing downstream that could tell them from measured
   * ones. Add an entry only from a real run of the installed binary — see
   * ./usage-envelope.ts, where each reader's paths are annotated with what they
   * were measured at.
   */
  usage?: HeadlessUsageCapture;
}

export interface HeadlessOperation {
  noHistory: "ephemeral-store" | "stateless";
  run(request: { prompt: string; model?: string; cwd: string; scope: import("../run-scope").AgentRunScope }): Promise<{
    text: string;
    failed?: boolean;
    usage?: HeadlessUsageTokens;
    actualModel?: string;
  }>;
}

export type HeadlessImplementation = HeadlessCommand | HeadlessOperation;

/** The vendor-tagged numbers, as the recorder holds them. Aliased off the event
 *  rather than restated so a field added there cannot go unread here. */
export interface HeadlessUsageTokens {
    inputTokens?: number;
    cacheReadTokens?: number;
    cacheWriteTokens?: number;
    outputTokens?: number;
    /** Tokens the model spent thinking. Whether they are ALSO counted in
     *  `outputTokens` is the vendor's choice and differs between them —
     *  claude reports thinking as a breakdown of its output, codex and
     *  opencode as a sibling of theirs — so the two are never added together.
     *  Each reader states which it is at the path it reads. */
    reasoningTokens?: number;
    money?: { unit: string; amount: number };
    numTurns?: number;
    permissionDenials?: number;
    /** How many models the vendor billed for this ONE call, when it billed more
     *  than one. Present because the counts above are then their SUM while
     *  `actualModel` can name only one of them: a measured claude call reported
     *  901 input tokens of which the named model spent 2, the rest going to a
     *  background model the caller never asked for. Absent means one model, or
     *  a vendor that does not break its usage down by model at all. */
    modelsBilled?: number;
  }

/**
 * What one vendor's envelope yielded.
 *
 * Every field is optional and independently so. The vendors report different
 * subsets — codex has no cost and no model name anywhere in its stream, opencode
 * suppresses the model outright under its json flag — and each one's FAILED run
 * drops fields its successful run carries rather than zeroing them: claude's
 * error envelope has no timing fields, copilot's has no `tokenDetails` and no
 * `currentModel` key at all.
 */
export interface HeadlessUsageReading {
  /**
   * The assistant's own answer, lifted out of the envelope — set only where the
   * flag REWROTE stdout, and unset when the envelope carried no answer at all,
   * which hands the caller back the raw output it already had.
   *
   * It is what the existing parsers must be given in place of that raw output,
   * and neither of them degrades gracefully without it. A title comes off the
   * LAST non-empty line, which under an envelope is the wrapper: too long for
   * the length check, so every title silently becomes null. A judge's decision
   * is found by scanning for the first parseable `{…}`, which is now the
   * envelope itself — it parses, fails the schema, and the real answer inside a
   * JSON string is never reached, so the judge burns its retry and fail-closed
   * escalates on a run whose answer was correct and present.
   */
  text?: string;
  usage?: HeadlessUsageTokens;
  /** What the VENDOR says ran, which is the only way to know: a claude envelope
   *  has no scalar model field, and the requested one is what the caller already
   *  knew. Absent where the CLI never reports one. */
  actualModel?: string;
  /** Vendor-reported model time, which separates the API call from process
   *  startup — see `ModelCallEvent.apiMs`. */
  apiMs?: number;
  /**
   * The run failed by the envelope's own account, whatever it exited with.
   *
   * The field the length heuristics were standing in for: a refusal short enough
   * to pass for a title ("Invalid API key · Please run /login") is six words and
   * clears every check `parseTitleFromOutput` makes. Where a vendor states its
   * own verdict, that guess becomes a check.
   */
  failed?: boolean;
}

/**
 * Where a vendor's usage envelope arrives, and what it costs to ask for it.
 *
 * Two shapes rather than one because the difference is not cosmetic. A
 * "side-file" flag is free: stdout was byte-identical to a run without it, so
 * nothing downstream changes. A "stdout" flag REWRITES the channel every caller
 * parses, so declaring one without the unwrapper in the same change silently
 * breaks session naming — measured on all three of the
 * CLIs that have one.
 */
export type HeadlessUsageCapture =
  | {
    from: "stdout";
    /**
     * The argv with this vendor's flag placed where the run that measured the
     * envelope put it. A function rather than a list to append, because the
     * position is part of what was verified: claude's prompt must stay ahead of
     * its variadic `--allowedTools` while the flag goes after it, and codex and
     * opencode take their prompt as the LAST element, so a flag appended past
     * it has never been run.
     */
    argv: (cmd: readonly string[]) => string[];
    read: (stdout: string) => HeadlessUsageReading | null;
  }
  | {
    from: "side-file";
    /** As above, plus the path the runner picked for the file. It need not be
     *  inside `scratchEnv`'s directory — measured: copilot writes wherever it is
     *  pointed — so the runner owns the file's lifetime rather than racing the
     *  scratch home's disposal. */
    argv: (cmd: readonly string[], path: string) => string[];
    read: (contents: string) => HeadlessUsageReading | null;
  };

/**
 * What the CALLER needs from a headless spawn, which is not the same question
 * as what an argv permits (see {@link HeadlessReach}).
 *
 *   "none" — everything the model may use is inlined into the prompt, so the
 *            tightest available entry wins.
 *   "repo" — reading the working tree IS the work, so a sealed argv cannot
 *            serve it however much tighter it would be.
 */
export type HeadlessNeed = "none" | "repo";

const REACHES_FOR: Record<HeadlessNeed, readonly HeadlessReach[]> = {
  none: HEADLESS_REACHES,
  repo: HEADLESS_REACHES.filter((r) => r !== "sealed"),
};

/**
 * The tightest declared entry that still satisfies `need`, or null.
 *
 * Pure and spec-shaped (it takes the map, not a tool name) so ./registry.ts can
 * answer from it without importing ./headless.ts, which imports the registry
 * back.
 */
export function pickHeadlessFrom(
  declared: AgentSpec["headless"], need: HeadlessNeed,
): { reach: HeadlessReach; command: HeadlessImplementation } | null {
  if (!declared) return null;
  for (const reach of REACHES_FOR[need]) {
    const command = declared[reach];
    if (command) return { reach, command };
  }
  return null;
}

export interface HookProfile {
  observation: Readonly<TerminalObservationAvailability>;
  /** Installs this agent's callback channel for one spawn: the argv/env it needs
   *  plus whatever config or plugin file has to exist on disk first. Required,
   *  not optional — an agent that declares hook events but injects nothing has
   *  declared events nothing will ever fire. */
  inject: (ctx: HookInjectCtx) => LaunchAugmentation;
  /** Events this agent is allowed to dispatch. An event outside this list is
   *  dropped before any payload is read — the allowlist is the trust boundary
   *  for `bridge hook <name> <event>`, which any local process can invoke.
   *  Empty when the injected integration posts to the loopback API from inside
   *  the agent's own runtime instead of shelling out to `bridge hook`. */
  events: readonly string[];
  /** Turns one allowlisted invocation into the loopback posts it implies. Called
   *  only after the event passed `events`, so it never re-checks. */
  toPosts: (invocation: HookInvocation, ctx: HookPostCtx) => Promise<HookPost[]>;
  /** Opt-in model-visible output. Requires injected live caller identity;
   * notification-only hooks never echo loopback response bodies. */
  stdout?: HookStdoutProfile;
  /**
   * Every loopback path this agent's INSTALLED INTEGRATION can POST — whether
   * through `bridge hook` (this profile's `toPosts`) or from inside the agent's
   * own runtime (opencode's in-process plugin, which posts /session-title,
   * /notify and /handler-event and shells out to nothing).
   *
   * Scoped to the integration, not to `toPosts`, because the two questions
   * nothing else can answer from outside are integration-level: does the
   * bridge ever hear from this agent's TERMINAL sessions (`/handler-event`),
   * and do the agent's hooks answer the hook-channel probe (`/hook-alive`,
   * whose absence after a submit the terminal treats as a dead integration).
   *
   * Over-declaring a path only claims a capability nothing exercises; omitting
   * one silently gates a feature off. Keep it in step with `toPosts` and with
   * the corresponding files under `packages/antgrid-agents/assets/`.
   */
  posts: readonly HookPath[];
  /**
   * Which turn boundaries this agent's hook events actually report. The
   * keystroke turn-start inference (work-status.ts's `userReply({submitted})`)
   * is legal ONLY for a session that reports ENDS but no START: the inferred
   * turn is then guaranteed a closer and cannot wedge on "working".
   *
   * One object, not two arrays, so a profile cannot declare an end without
   * having considered whether it also has a start. Lives beside the `events`
   * list it names, so an agent whose events change cannot silently disagree
   * with the gate.
   *
   * "Boundary", not "notification": copilot's `agent-stop` files no
   * notification, and claude's `stop-failure` posts a turn-end notify on the
   * fatal classes only. What matters is whether a turn would be closed.
   */
  turnBoundaryEvents: { start: readonly string[]; end: readonly string[] };
  /**
   * True when this agent's START hook is real but lands too late to show work
   * the moment the user submits, so a submitted prompt line opens the turn
   * provisionally and the hook confirms it (work-status.ts's `provisionalTurns`).
   * Needs a non-empty `turnBoundaryEvents.start`: the confirmation is what lets
   * the bridge take back an Enter the agent swallowed.
   */
  provisionalTurnStart?: boolean;
  /**
   * True when this agent's plugin host may drop our environment, so a hook
   * invocation that arrives with no ANTGRID_API_PORT falls back to reading
   * `<ANTGRID_DIR>/api.port`. Copilot's plugin host does.
   *
   * Absent is a TRUST BOUNDARY, not an oversight. cursor-agent's hooks are
   * machine-global (`~/.cursor/hooks.json`), so every unrelated cursor-agent run
   * on the box invokes `bridge hook`; the missing ANTGRID_API_PORT is the only
   * thing that makes those runs a no-op (see agents/cursor-agent/hooks.ts's
   * note on why machine-global is safe). A universal port-file fallback would
   * hand the loopback API to any local process that can spell `bridge hook`.
   */
  portFileFallback?: true;
}

/** Optional helpers for adapters implemented by a command-line executable. */
export interface AgentCliSpec {
  approvalBypassArgs?: readonly string[];
  nativeForkArgs?: (agentSessionId: string) => string[];
  /** PATH binary name. Detection resolves this per PATH entry. */
  bin: string;
  /**
   * Default argv prepended whenever we launch this tool by registry key (not on
   * the custom-command or antgrid.yaml fallback paths). Used to coerce an agent
   * into emitting terminal notifications our scanner can see, without asking the
   * user to edit their own config.
   */
  args?: string[];
  /** Argv appended to the base launch args to resume a specific agent-native
   *  conversation. `[]` = no verified resume-by-id support (fresh start). */
  resume?: (agentSessionId: string) => string[];
  /**
   * True when this agent's resume argv is a SUBCOMMAND (`codex resume <uuid>`)
   * rather than a switch, so it must be appended AFTER the user's raw `args`
   * string. Absent = a switch, which goes ahead of raw args so a user-supplied
   * `--` boundary cannot swallow it.
   *
   * Deliberately separate from `resume` rather than folded into it: `resume`
   * returns the tokens, this says where in the folded shell line they land, and
   * only ONE call site (the args-folding branch of SessionManager.start) is
   * positional at all.
   */
  resumeIsSubcommand?: true;
  /** Argv appended LAST so the interactive TUI opens with a prompt already
   *  submitted. `[]` = no VERIFIED interactive form; see initial-prompt.ts for
   *  why an unverified `--` separator is worse than the misparse it guards. */
  initialPrompt?: (prompt: string) => string[];
  /** Extra launch environment, applied only on the registry-key launch path.
   *  Either a generated config file the agent needs in order to notify, or a
   *  behaviour switch the bridge must pin for every spawn. Absent = neither. */
  env?: (ctx: LaunchEnvCtx) => Record<string, string>;
}

/** What `AgentSpec.resolveNamingModel` may ask of the host. `run` and
 *  `readText` answer undefined on any failure rather than throwing. */
export interface NamingModelProbe {
  /** Stdout of the agent's binary run with these arguments, on exit 0. */
  run(args: string[]): Promise<string | undefined>;
  readText(path: string): Promise<string | undefined>;
  /** The naming spawn's binary, cwd, env overrides and spawner, for a resolver
   *  that has to hold the agent's server rather than run one-shot commands. */
  launch: { command: string; cwd: string; env?: Record<string, string>; spawn?: typeof Bun.spawn };
}

export interface AgentSpec {
  /** Whether this agent can run as a read-only Lead. Absent means it has no read-only mode. */
  lead?: { capable: true } | { capable: false; reason: "not_yet" | "no_read_only" };
  /** The Lead may start this agent as a worker. */
  leadWorker?: true;
  /** The vendor chat mode a lead worker runs in for each worker mode; read by the bridge's set-config guard. */
  leadWorkerChatModes?: Readonly<Record<WorkerPermissionMode, string>>;
  /** The shell this agent runs commands in when it is not the platform's own
   * (PowerShell on Windows, sh elsewhere); a Lead reruns proof in the same one. */
  leadWorkerShell?: "bash";
  cli?: AgentCliSpec;
  conversations?: { terminal?: readonly ("fresh" | "resume" | "fork")[]; chat?: readonly ("fresh" | "resume")[] };
  platformIntegration?: {
    matches(command: string): boolean;
    windowsShell?: boolean;
    prepare(env: Record<string, string>): void;
  };
  discover?: (context: { path?: string; signal?: AbortSignal }) => Promise<import("../runtime").AgentDiscovery>;
  observation?: Readonly<TerminalObservationAvailability>;
  inferTurnStart?: boolean;
  /** The CLI reports its turn and attention states as OSC 7501 program status
   *  once the terminal answers its probe. The bridge turns those reports into
   *  turn and notification signals for this agent. Set to true only where no
   *  hook already reports the same facts, or each would fire twice.
   *  `"prompts-end"` is for an agent whose hooks report a prompt but not its
   *  answer: only the end of its blocked state is used, to clear the prompt. */
  programStatus?: true | "prompts-end";
  prepareTerminal?: (request: TerminalLaunchRequest) => PreparedTerminalLaunch | Promise<PreparedTerminalLaunch>;
  discoveryPaths?: () => string[];
  normalizeTerminalNotification?: (notice: { title?: string; body?: string }) => { type: "permission_request"; message: string };
  /** True for a terminal notification this agent's hooks also report. The bridge
   *  drops it while those hooks work, so one prompt raises one alert. */
  repeatsHookNotification?: (notice: { title?: string; body?: string }) => boolean;
  observeTitles?: (onTitle: (nativeId: string, title: string, kind: ResolvedTitle["kind"]) => void) => { stop(): void };
  /** Display name for agent pickers. Travels to the app on the tools
   *  advertisement so a newly-added agent shows with a proper name without
   *  needing an app release. */
  label: string;
  /** Official CLI installation guide, exposed to clients before installation. */
  installUrl?: string;
  /** Explicit per-mode support. An empty object means bypass is unsupported. */
  approvalPolicies: { bypass?: AgentApprovalPolicy };
  /** True when a session launched with the default policy stops to ask before
   *  running tools. The scheduler's approval ceiling reads it: a caller that is
   *  gated can never cause an ungated run. Only an explicit `false` counts as
   *  ungated; a third-party adapter that omits it is treated as gated, and the
   *  built-in registry makes it mandatory per agent so a new agent cannot take
   *  either answer by omission. */
  defaultApprovalGated?: boolean;
  /** The chat permission modes this agent offers when they are a fixed list. The
   *  scheduler reads `gated` to decide whether a chat schedule pinned to a mode
   *  still prompts. Agents whose modes are discovered at runtime omit it, and a
   *  mode the list does not name counts as ungated. */
  chatPermissionModes?: readonly { id: string; name: string; description?: string; gated: boolean }[];
  /**
   * Name this agent identifies itself by in `bridge hook <name> <event>` and in
   * the `agent` field of its loopback posts. Deliberately NOT `AgentKey`: the
   * value is baked into on-disk hook configs and into codex's `trusted_hash`
   * (hashed over the rendered command string), so renaming it silently
   * un-trusts hooks in every already-configured install.
   *
   * null = the agent never posts under a name of its own. opencode has a name
   * despite having no `bridge hook` events: its in-process JS plugin POSTs to
   * the loopback API directly with `agent: "opencode"`, so title dispatch still
   * has to resolve that name back to a registry key.
   */
  hookName: string | null;
  hookDir: string | null;
  /** Where this agent's notifications come from. "plugin" = injected hook/plugin
   *  POSTs to /notify (richer, intent-aware) and the OSC scanner is suppressed
   *  for its terminals; "osc" = rely on the terminal OSC scanner. */
  notificationSource: "plugin" | "osc";
  /** Where this agent's session NAME comes from. "structured" = a hook/plugin
   *  correlates the terminal to an on-disk session file (or, for opencode,
   *  pushes the title inline) and the OSC-2 title scanner is suppressed for its
   *  terminals; "osc" = rely on the terminal's OSC-0/2 window-title escapes.
   *  Deliberately NOT the same set as notificationSource: cursor-agent has
   *  plugin notifications but no structured title source (there is no
   *  agents/cursor-agent/title.ts), so gating its OSC title would kill auto-naming;
   *  github-copilot has a structured title source (materializeCopilotPlugin's
   *  sessionStart hook) while its own OSC notifications still pass. See
   *  [[two-perspawn-injection-systems-separate]]-style split — these are
   *  independently-toggled signals, not one flag. */
  titleSource: "structured" | "osc";
  /** True when the agent's OSC-2 terminal title is NOT a usable session name —
   *  antigravity's `agy` publishes its own EXECUTABLE PATH as the title, which
   *  would otherwise auto-name the session `C:\...\agy.EXE`. For these the namer
   *  uses `label` until the plugin hook supplies the real conversation title.
   *  Most agents (claude → "Claude Code", cursor → "Cursor Agent") publish a good
   *  name here and leave this unset. */
  oscTitleUnusable?: boolean;
  /** Strips the turn-state decoration an agent adds to its OSC title, so the
   *  session name does not change with every state. An empty result is chrome,
   *  not a name. */
  normalizeOscTitle?: (raw: string) => string;
  /**
   * True when a launch through the antgrid.yaml DEFAULT spec (`agent.command`,
   * no per-session `tool`) still gets this agent's hook injection AND resume
   * argv. One field, not two, because `SessionManager.start()` and
   * `resumeToolFor()` must answer it identically — they diverged silently once.
   *
   * Absent = that path launches the configured command bare. Not a degradation:
   * no other agent's default-spec launch has ever been verified, and widening it
   * changes the argv of every existing antgrid.yaml spawn — claude would gain
   * `--plugin-dir`, codex a `-c hooks.state={…}` block whose trusted_hash is
   * computed for the interactive TUI, not for whatever binary `agent.command`
   * names.
   */
  augmentsDefaultSpec?: true;
  /** Every registered agent must explicitly say how it supplies fork context. */
  fork: AgentForkSupport;
  /** How this agent updates itself in place. The registry key is the `tool` id
   *  the update path keys by, so it is not restated here.
   *  Absent = the agent ships no self-updater (github-copilot is IDE-bound). */
  update?: AgentUpdate;
  hooks?: HookProfile;
  /**
   * Points this agent at the Antgrid MCP server for every spawn the bridge
   * starts, so a bridge-started session has the tools with no `antgrid setup`
   * ever run on the machine.
   *
   * Absent = this agent gets no MCP server, and that is the honest answer
   * rather than a default. The mechanism is per-agent and per-spawn (a flag, an
   * env-carried config or a plugin dir; each profile's `mcp.ts` says which and
   * against what version it was measured). An agent whose only carrier is a
   * MACHINE-GLOBAL config file gets no profile: an unrelated run of that agent
   * would hold a live `antgrid_run_command` against whichever core started
   * last, with no missing-env no-op to defuse it the way an absent
   * `HookProfile.portFileFallback` defuses cursor-agent's global hooks. Add an
   * entry only after measuring the agent's own MCP config against a real
   * binary.
   *
   * Every profile merges into the user's own servers rather than replacing
   * them, keeps command and args as separate fields (the binary path may hold
   * spaces), and never places its config inside a `--plugin-dir` tree the
   * agent's hook profile already passes, where it would register twice.
   */
  mcp?: McpProfile;
  /**
   * Reads the notification body for this agent's `/notify` posts out of the
   * transcript path the post carried. Absent = the agent carries its final
   * message inline on the post (codex's Stop hook does) or carries no
   * transcript at all, and compose.ts falls back to the type label.
   *
   * Takes a path, not the whole post: the caller has already decided the post
   * carried no inline message, and the path is the only thing this can read.
   */
  notifyBodyFromTranscript?: (transcriptPath: string) => Promise<string | null>;
  /**
   * A pure predicate over one parsed JSONL record from this agent's own
   * transcript, answering whether that record marks a turn as manually
   * interrupted by the user. Measured against Claude Code 2.1.284 and Codex
   * 0.156.1: neither fires ANY hook on Esc/Ctrl+C, mid-tool or mid-generation,
   * so a keystroke alone cannot tell a real interrupt from an Esc that merely
   * closed a picker, a dialog or a task view — the transcript is the only
   * place either CLI records which one happened. Claude 2.1.337 and Codex (measured on 0.167.1 and later) added an
   * Interrupt hook; this stays the fallback for older CLIs.
   *
   * Takes and returns nothing but the one already-parsed record: the bridge
   * owns seeking to a byte offset and splitting whole appended lines, so this
   * stays pure and cheap enough to run on every line without re-reading
   * anything from disk itself.
   *
   * Absent = this agent's transcript carries no verified interrupt marker
   * (every agent but claude and codex) — a lone Esc/Ctrl+C on such a session
   * has nothing to confirm against, so the bridge closes nothing on the key
   * alone and leaves the turn for its next Stop, tool completion or the decay
   * clock to settle.
   */
  transcriptInterrupt?: (record: unknown) => boolean;
  /** Presence is what makes a tool chat-capable; there is no separate list. */
  driver?: SpecDriverFactory;
  /**
   * How this agent is asked to exit before its PTY is swept, when the platform
   * default is not what it answers to.
   *
   * The one field here that REFINES rather than declares. `headless`'s "absence
   * is the honest answer" rule exists because a guessed argv can do damage; a
   * guessed soft ask cannot, because the escalation that follows it is
   * unconditional — a wrong entry costs the grace period and nothing else. So
   * every agent is asked with the platform default (SIGTERM to the process
   * group; one Ctrl-C into the ConPTY), and this narrows that for the agents
   * somebody has actually timed. Add an entry only from a measured run: an
   * invented keystroke count is latency on every stop of that agent.
   */
  gracefulExit?: GracefulExitAsk;
  /**
   * Text that, on screen, means this agent is showing a startup prompt only
   * the user may answer: folder trust, first-run setup.
   *
   * These screens enable bracketed paste and paint like a composer, so the
   * bridge cannot tell them from one by modes alone, and every one of them
   * reads Enter as a choice. A submit written into one picks the highlighted
   * option, which is trust (saved, for some agents) or exit, and the prompt is
   * lost. While one of them is on the visible screen the bridge holds every
   * submit, past its readiness timeout, until the user has answered.
   *
   * Measured text only, each matched as a substring of one rendered row, so
   * keep it short enough not to wrap at phone width. Plain strings rather
   * than patterns because the registry freezes specs into plain data.
   */
  startupPrompts?: readonly string[];
  /**
   * How long a submitted line's CR waits behind the line, per platform, where
   * this agent needs longer than the bridge's default `SUBMIT_CR_GAP_MS`.
   *
   * An agent that guesses at pastes from input timing reads a line typed in one
   * burst as a paste and swallows an Enter that follows it too closely, leaving
   * the prompt unsent in the composer. A longer gap costs latency on every
   * submit, so add an entry only from a measured run on that platform.
   */
  submitGapMs?: Readonly<Partial<Record<NodeJS.Platform, number>>>;
  /**
   * Verified non-interactive invocations of this agent's CLI, keyed by how far
   * each one may reach (see {@link HeadlessReach}). One capability, several
   * consumers: naming a session (./headless.ts via ./title-generate.ts) and
   * every future one-shot model call belong here rather than growing a
   * near-identical field per caller.
   *
   * The reach a caller needs is what selects the entry: naming wants the
   * TIGHTEST entry available; the conversation is inlined into the prompt, so
   * it needs no repo access at all.
   *
   * Every entry must also hold NO WRITES: the model is asked for text and given
   * no transcript path, so deny tools where a flag can and rely on
   * non-interactive permission denial where it can't. Its no-history half is
   * declared per entry — see {@link HeadlessCommand.noHistory}.
   *
   * A missing reach = no argv VERIFIED against the real CLI at that reach. For
   * naming that is not "this agent cannot be named": the prompt carries its own
   * context, so ./headless.ts borrows another installed agent's command rather
   * than guessing this one's flags. Add an entry only after running it.
   */
  headless?: Partial<Record<HeadlessReach, HeadlessImplementation>>;
  /**
   * The cheap model a NAMING call should ask this vendor's CLI for, when the
   * caller supplies none of its own.
   *
   * A property of the VENDOR, not of a reach: unlike `headless`, which is keyed
   * per {@link HeadlessReach} because an argv's shape differs by how far it may
   * reach, the set of models an account can name is one fact about the CLI
   * regardless of which entry serves the call. Keying it under `headless` would
   * duplicate the same string across every reach an agent declares, and drift
   * the moment only one of them was re-verified.
   *
   * Absence is the honest answer, never a default, exactly as `headless` itself
   * documents: the set of models an ACCOUNT can reach is account-specific, not a
   * vendor constant, and a wrong string is not a no-op — it 404s or exits 1
   * before any API call, turning every title for that vendor into a permanent
   * failure. Add an entry only from a real run of `picked.command.cmd(prompt,
   * model)` against the installed CLI, on this exact argv shape, with the VENDOR
   * ITSELF naming the model that served the call — the usage envelope where one
   * carries the name, and otherwise the CLI's own banner or run log (neither
   * codex's nor opencode's JSON stream names a model, so theirs must be read out
   * of band; see `readCodexUsage` and `readOpencodeUsage` in
   * ./usage-envelope.ts). Exit 0 is not that evidence: a
   * vendor that silently falls back to its default on an unrecognised string
   * would pass it. Pair the run with a negative control — a nonsense model on
   * the same argv — proving the CLI rejects what it cannot serve.
   *
   * Escape hatch, for the account this was never measured on:
   * `ANTGRID_NAMING_MODEL=0` (./title-generate.ts) drops the flag machine-wide
   * without a new build.
   *
   * Read by `generateTitleFromContext` (./title-generate.ts) off `picked.tool` —
   * the agent that ACTUALLY SERVES a borrowed naming call — never off the
   * session's own `tool`: naming borrows across vendors, and a Claude model name
   * handed to codex fails the call outright.
   */
  cheapNamingModel?: string;
  /**
   * Asks the installed CLI which model to name with, for a vendor where no
   * fixed `cheapNamingModel` can be right: a multi-provider front end (opencode)
   * reaches whatever providers this user configured, so any one slug fails
   * outright for every user without that provider. Takes precedence over
   * `cheapNamingModel`; undefined sends no `--model`, leaving the CLI on its
   * own default.
   *
   * Read off the serving agent, like `cheapNamingModel`, and subject to the
   * same `ANTGRID_NAMING_MODEL=0` switch. The probe runs that agent's binary
   * with the naming spawn's own env and cwd, so it resolves the same config the
   * naming call will.
   */
  resolveNamingModel?: (probe: NamingModelProbe) => Promise<string | undefined>;
  /**
   * This vendor charges a whole billing unit per headless call, however small
   * the call is.
   *
   * Declared so a session name is not bought at that price. Naming is one spawn
   * per conversation asking for six words, and where the unit is a REQUEST
   * rather than a token it costs exactly what the largest call of the day
   * costs; `generateTitleFromContext` (./title-generate.ts) refuses the spawn
   * and the session keeps its first-message name instead.
   *
   * Read off `picked.tool` — the agent that ACTUALLY SERVES the call — never
   * off the session's own `tool`, for the same reason `cheapNamingModel` is:
   * naming borrows across vendors, so the account billed is the serving one.
   *
   * Absence is the honest answer rather than a default, and the bar is a real
   * run whose usage envelope reports a per-call unit. A token-billed vendor
   * must NOT be listed: a title there costs a fraction of a cent, and refusing
   * it would trade a good name for nothing.
   */
  billsPerCall?: true;
  /** Returns messages AND, only when the source is a followable file, its path.
   *  Never synthesize a path: a "transcript"-tier judge has no verified
   *  read-only restriction, so it gets no file hint it could not follow. */
  transcript?: (opts: TranscriptOpts) => Promise<{ msgs: string[]; transcriptPath?: string }>;
  /** Can this stored id still be resumed? Three answers, and `false` vs `null`
   *  is load-bearing: `false` ONLY when the agent POSITIVELY confirms it does
   *  not hold this conversation, `null` when its store could not be read at all
   *  (missing/locked/schema drift). Collapsing the two costs a real
   *  conversation on every locked DB, and callers that refuse a resume act on
   *  `false` alone. Absent = this agent has no store-existence check (the honest
   *  answer, not a default); callers treat absence as resumable. */
  resumable?: (args: ResumableArgs) => boolean | null;
  /** Does a POSITIVE `resumable: false` predict that the CLI will refuse this
   *  id too? Set it only where the store `resumable` reads is the SAME one the
   *  resume flag consults. Codex qualifies: `codex resume <id-its-thread-store-
   *  lacks>` prints "Resuming session…" and exits 1 (measured on 0.153.4).
   *  Copilot does not — its sessions outlive the local index, so a miss there is
   *  a stale index rather than a refusal, and acting on one would throw away a
   *  resume the CLI would have honored. Absent = a miss is never acted on. */
  sessionStoreIsAuthoritative?: true;
  /** Is this de-styled startup output the CLI refusing its resume id? Allow for
   *  a narrow terminal wrapping the phrase. The CLI's own words are a positive
   *  verdict where a store miss is not, so a match releases the id and the
   *  session starts fresh in place. Absent = a refused resume is never
   *  recovered. */
  isResumeRefusal?: (output: string) => boolean;
  /** Reads the name for this agent's session that is NOT one the agent chose
   *  for itself, tagged `manual` vs `first-message` (see ResolvedTitle — the tag
   *  drives whether we spend a model call). Absent = the agent has neither on
   *  disk: opencode and cursor-agent store no rename of their own that we read.
   */
  resolveTitle?: (args: TitleArgs) => Promise<ResolvedTitle | null>;
}

/** Ctrl-C, as a terminal delivers it. */
export const ETX = "\x03";

/**
 * How one agent is asked to leave, when the platform default is not what that
 * agent answers to. Every field REFINES the default rather than gating it: the
 * sweep that follows the ask is unconditional, so a wrong guess costs latency
 * and never correctness — which is why this is the one capability record whose
 * absence is legitimately a default rather than the "nobody has measured this"
 * silence `AgentSpec.headless` requires.
 */
export interface GracefulExitAsk {
  /** POSIX. Sent to the process GROUP. */
  readonly signal?: NodeJS.Signals;
  /** Windows. Written into the ConPTY input, in order. */
  readonly keystrokes?: readonly string[];
  /** Delay between keystrokes. */
  readonly gapMs?: number;
  /** Shortens the caller's budget for this agent; it can never lengthen it —
   *  a longer measured need is a reason to move `AGENT_GRACE_MS`
   *  (`terminal-session.ts`) and re-check the delete arithmetic documented
   *  there. */
  readonly graceMs?: number;
}
