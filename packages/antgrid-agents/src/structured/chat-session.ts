// The half of a chat driver that is not about any one agent: turns, prompts,
// retraction, capabilities, config picks, item emission and transcript
// containment. Every `agent:*` frame a chat session puts on the wire is built
// here, so the three backends can only disagree about what their provider says,
// never about what the app receives.
//
// A backend subclasses this and fills in the abstract half — boot, prompt
// delivery, interrupt, compact, revert, discovery and transcript re-derivation
// — reaching the shared machinery through the protected members below. It is a
// base class rather than a collaborator object because the two halves share
// state (the live turn id, the current selection, the disposed flag) that a
// message-passing seam would have to re-expose accessor by accessor.

import { createMessage, createTranscriptReplay, type AbMessage, type AgentBackgroundTask, type AgentError, type AgentItem } from "../protocol";
import { resolveConfigPick, type ConfigPick } from "./set-config";
import type { AgentUsageBreakdown } from "./normalize";
import type { PromptOrigin, StructuredDriver } from "./structured-driver";
import { logger } from "../host";

const log = logger.child({ component: "chat-session" });

/** Static facts the shared machinery branches on. Each exists because the
 *  backends genuinely disagree about it; none is a preference. */
export interface ChatSessionProfile {
  /**
   * Who names turns. "session" mints `turn-<n>` inside prompt() (claude,
   * opencode); "backend" means the provider names the turn and the backend
   * opens it from its own event (codex's turn/started).
   */
  turnSource: "session" | "backend";
  /**
   * True when an item frame carries only the CHANGED fields and the session
   * must merge it over the cached item (claude's tool_use → tool_result
   * completion). False when the backend's mapper builds the whole item every
   * time (codex, opencode).
   */
  mergeItems: boolean;
  /**
   * False when a transcript snapshot taken mid-turn cannot be trusted, so the
   * session answers [] while a turn is open. opencode's history carries no
   * per-turn status to filter by; codex filters by status and claude reads a
   * settled file, so both are true.
   */
  snapshotDuringTurn: boolean;
  /**
   * What the backend's interrupt actually stops. "turn" backends refuse a
   * cancel with no live turn outright. "session" (opencode) aborts the whole
   * session, so it must still fire when the turn bookkeeping says nothing is
   * running — the abort is the only thing that stops work the session lost
   * track of — and it reports back whether a turn was in fact open.
   */
  interruptScope: "turn" | "session";
}

/** A retraction handle over a set of prompts a backend must withdraw together
 *  (codex answers one RPC for a whole `questions[]` batch, and codex may
 *  withdraw that RPC on its own via serverRequest/resolved). */
export interface PromptGroup {
  retract(): void;
}

class PromptGroupImpl implements PromptGroup {
  readonly ids = new Set<string>();
  done = false;
  constructor(private readonly fire: (g: PromptGroupImpl) => void) {}
  retract(): void {
    this.fire(this);
  }
}

interface Pending<V> {
  /** `note` is the user's reason with a permission reject; never set for a question. */
  answer: (value: V | null, note?: string) => void;
  /** The prompt as it went to the app, re-served by [liveFrames] to a client
   *  that was away when it was raised. */
  frame: AbMessage;
  group?: PromptGroupImpl;
  /** Option labels indexed by the synthetic id the app echoes back. */
  labels?: readonly string[];
  /** Collapse a multi-value answer to its first element before translating.
   *  Set by backends that never raise a multi_select, so an array arriving from
   *  a client that thinks otherwise degrades to one answer instead of a list the
   *  provider cannot take. */
  single?: boolean;
}

/** What a driver may put in an agent:usage frame: the mapper-shared breakdown
 *  plus the two counters only some providers report. */
type UsageBreakdown = AgentUsageBreakdown & { cacheWriteTokens?: number; costUsd?: number };

export type CapModel = { id: string; name: string; efforts?: string[]; defaultEffort?: string; provider?: string };
export type CapMode = { id: string; name: string; description?: string };
export type CapCommand = { id: string; name: string; description?: string; argHint?: string };

/** The previous selection, handed to `applySelection` so a backend whose
 *  provider REJECTS a pick can roll the optimistic write back per axis — a
 *  single combined undo would clobber an axis the rejection never touched. */
export interface SelectionSnapshot {
  model?: string;
  mode?: string;
  effort?: string;
  modelExplicit: boolean;
  effortExplicit: boolean;
}

export interface ChatSessionOpts {
  sessionId: string;
  sendMessage: (m: AbMessage) => void;
  onAgentSession?: (id: string) => void;
  /** The backend's process ended on its own after start() resolved. */
  onExited?: (exit: { exitCode: number | null }) => void;
}

/** A permission prompt as a backend describes it. `permissionId` is supplied
 *  only by a backend whose provider names the prompt itself (opencode); every
 *  other backend lets the session mint one. */
export interface PermissionRequest {
  permissionId?: string;
  itemId?: string;
  title: string;
  reason?: string;
  command?: string;
  commandExact?: boolean;
  /** The shell `command` is written for; cd paths and backslashes mean different things in each. */
  commandShell?: "posix" | "powershell";
  cwd?: string;
  detail?: string;
  options: ReadonlyArray<{ optionId: string; label: string; kind: "allow_once" | "allow_always" | "reject" }>;
}

export interface QuestionRequest {
  questionId?: string;
  itemId?: string;
  kind: "text" | "single_select" | "multi_select";
  prompt: string;
  isSecret?: boolean;
  required?: boolean;
  options?: ReadonlyArray<{ id: string; label: string; description?: string }>;
}

export abstract class ChatSession implements StructuredDriver {
  private readonly onAgentSession?: (id: string) => void;
  private readonly onExited?: (exit: { exitCode: number | null }) => void;
  protected readonly sessionId: string;
  protected readonly send: (m: AbMessage) => void;
  protected abstract readonly profile: ChatSessionProfile;

  // --- turn lifecycle ---
  protected activeTurnId: string | null = null;
  /** The newest turn that ended, for a frame that arrives between turns: the
   *  app never closes or moves a turn named "", so an item sent there stays
   *  above every later message. */
  protected lastTurnId: string | null = null;
  /** How many turns this session has minted. Protected because claude keys its
   *  compaction marker off it when the SDK's chunk carries no uuid. */
  protected turnCounter = 0;
  /** True once cancel() ran; cleared at every turn boundary so a cancel whose
   *  turn-end never arrived cannot mislabel the next turn. */
  protected cancelRequested = false;
  /** Set by dispose(); every async continuation must check it before emitting. */
  protected disposed = false;
  private disposal?: Promise<void>;
  private started = false;
  private settleStart!: () => void;
  /** Resolves once start() has returned or thrown. */
  protected readonly startSettled = new Promise<void>((resolve) => { this.settleStart = resolve; });
  private ended = false;
  private endedReason?: string;
  private hasBackgroundTasks = false;

  // --- items ---
  /** itemId first-sighting tracker: first → item-added, later → item-updated.
   *  Holds the turn each item was sent under. */
  private seenItems = new Map<string, string>();
  /** Last full item per id, for backends whose frames are partial (mergeItems). */
  private itemCache = new Map<string, Record<string, unknown>>();

  // --- prompts ---
  private pendingApprovals = new Map<string, Pending<string>>();
  private pendingQuestions = new Map<string, Pending<string | string[]>>();
  private approvalCounter = 0;
  private questionCounter = 0;
  /** The last session-level agent:usage, re-served by [liveFrames]: the meter
   *  is latest-wins and otherwise stays stale until the next turn reports. */
  private lastUsage?: AbMessage;

  // --- capabilities + selection ---
  protected capModels: CapModel[] = [];
  protected capModes: CapMode[] = [];
  protected capCommands: CapCommand[] = [];
  protected selModel?: string;
  protected selMode?: string;
  protected selEffort?: string;
  /** The user pinned this axis — blocks a backend's own default seeding and,
   *  for claude, the system:init reconciliation. */
  protected modelExplicit = false;
  protected effortExplicit = false;
  protected capsDiscovered = false;
  /** Picks that arrived before discovery populated the lists (a resumed session
   *  replays yesterday's pickers to the app instantly, while discovery is still
   *  in flight). Queued and validated once discovery lands, instead of being
   *  silently rejected against empty lists. */
  private pendingConfig: Array<{ key: string; value: string }> = [];
  private openConfigGate!: () => void;
  private readonly configGate = new Promise<void>((resolve) => { this.openConfigGate = resolve; });
  private readonly inflightPicks = new Set<Promise<void>>();
  /** Newest in-flight pick per axis, so a slow rejection can tell whether it
   *  still owns the selection it wants to roll back. */
  private pickSeq = new Map<string, number>();

  constructor(opts: ChatSessionOpts) {
    this.onAgentSession = opts.onAgentSession;
    this.onExited = opts.onExited;
    this.sessionId = opts.sessionId;
    this.send = (message) => {
      if (!this.disposed) opts.sendMessage(message);
    };
  }

  // ==========================================================================
  // The per-agent half.
  // ==========================================================================

  /** Boot the backend; return its native session id, or "" when the id only
   *  arrives asynchronously (claude reports it on system:init). */
  protected abstract startBackend(resumeId?: string): Promise<string>;
  /** Deliver one user turn. For turnSource "session" the turn is already open. */
  protected abstract sendPrompt(text: string, commandId?: string, origin?: PromptOrigin): Promise<void>;
  /** Stop the live turn. The session has already validated the turnId and
   *  recorded the cancel intent. */
  protected abstract interrupt(turnId: string): Promise<void>;
  /** Re-derive the completed-turn transcript. The session owns the mid-turn
   *  guard and the error containment. */
  protected abstract transcriptSnapshot(): Promise<AbMessage[]>;
  protected abstract disposeBackend(): void | Promise<void>;

  abstract compact(): Promise<void>;
  /** Whether [revert] can cut the conversation back. An adapter answers true
   *  only if its files stay untouched, which is what the app promises. */
  protected abstract get canRevert(): boolean;
  abstract revert(target: { turnId?: string; itemId?: string; messageId?: string; partId?: string }): Promise<void>;

  /** Runs before the compact/turn-open handling of prompt(): claude refuses a
   *  prompt before start(), opencode lazily creates its session. */
  protected preparePrompt(): void | Promise<void> {}
  /** Backend-owned per-turn state to drop at a turn boundary (codex's reasoning
   *  channel claims, opencode's message roles). */
  protected clearTurnState(): void {}
  /** The model to advertise when the user has pinned none — opencode tracks one
   *  off the last assistant message. Absent for backends that don't. */
  protected liveModelId(): string | undefined {
    return undefined;
  }
  /** Veto beyond resolveConfigPick — opencode rejects a model id with no "/". */
  protected validateSelection(_pick: ConfigPick): boolean {
    return true;
  }
  /** Push a validated selection to the provider. The optimistic write has
   *  already happened; `prev` is what to restore if the provider refuses. */
  protected applySelection(_pick: ConfigPick, _prev: SelectionSnapshot): void {}
  /** Answer for a questionId the session has no pending entry for. opencode
   *  replies anyway (its ids are the provider's own, and a retracted prompt the
   *  user still answered is worth forwarding); every other backend drops it. */
  protected resolveUnknownQuestion(_questionId: string, _answer: string | string[]): void {}

  // ==========================================================================
  // StructuredDriver
  // ==========================================================================

  async start(resumeId?: string): Promise<void> {
    if (this.disposed) throw new Error("Agent session is disposed");
    // Advertise an empty, not-ready catalog immediately so the app renders a
    // loading state for this session before the backend has booted at all —
    // claude's SDK does not even spawn its subprocess until the first prompt.
    this.emitCapabilities();
    let id: string;
    try {
      id = await this.startBackend(resumeId);
      if (this.ended) throw new Error(this.endedReason ?? "The agent's process has ended.");
      this.started = true;
    } finally {
      this.settleStart();
    }
    if (id && !this.disposed) this.onAgentSession?.(id);
  }

  async prompt(text: string, commandId?: string, origin?: PromptOrigin): Promise<void> {
    if (this.disposed) throw new Error("Agent session is disposed");
    if (this.ended) throw new Error("The agent's process has ended. Start the session again.");
    await this.preparePrompt();
    if (this.disposed) throw new Error("Agent session is disposed");
    // compact drives its own lifecycle (same contract as agent:session-action).
    if (commandId === "builtin:compact") return this.compact();
    if (this.profile.turnSource === "session") this.openTurn();
    return this.sendPrompt(text, commandId, origin);
  }

  async cancel(turnId?: string): Promise<boolean> {
    const turnScoped = this.profile.interruptScope === "turn";
    if (turnScoped) {
      if (!this.activeTurnId) return false;
      // A turnId naming anything but the live turn comes from a client whose
      // turn-end was lost: interrupting would stop a turn the user never asked
      // to stop. Refuse, so the manager answers that phantom with its own
      // turn-end (returning true would suppress it and strand the turn open
      // forever). Absent turnId = cancel whatever is live.
      if (turnId && turnId !== this.activeTurnId) return false;
    } else {
      if (!this.interruptReady()) return false;
      // Same refusal, but gated on activeTurnId too: a turnId arriving with
      // nothing running still falls through to the abort-regardless path.
      if (turnId && this.activeTurnId && turnId !== this.activeTurnId) return false;
    }
    this.cancelRequested = true;
    await this.interrupt(this.activeTurnId ?? "");
    // A turn-scoped interrupt proved a live turn in the guard above and its
    // backend closes that turn, so the answer is true even when the backend's
    // own turn-end landed while the interrupt was still in flight — reading
    // activeTurnId here would report false and have the manager answer with a
    // SECOND, synthetic turn-end for a turn already closed. Only the
    // session-scoped abort reports from activeTurnId: it resolves whether or
    // not a turn was running, and its turn-end comes from the provider's
    // resulting idle event, which arrives only if one was.
    return turnScoped || this.activeTurnId !== null;
  }

  setConfig(key: string, value: unknown): void {
    if (typeof value !== "string") return;
    if (!this.capsDiscovered) {
      this.pendingConfig.push({ key, value });
      return;
    }
    if (this.applyConfig(key, value)) this.emitCapabilities();
  }

  liveTurnId(): string | null {
    return this.activeTurnId;
  }

  liveFrames(): AbMessage[] {
    return [
      ...[...this.pendingApprovals.values()].map((p) => p.frame),
      ...[...this.pendingQuestions.values()].map((p) => p.frame),
      ...(this.lastUsage ? [this.lastUsage] : []),
    ];
  }

  async getTranscriptSnapshot(): Promise<AbMessage[]> {
    if (!this.profile.snapshotDuringTurn && this.activeTurnId !== null) return [];
    try {
      return await this.transcriptSnapshot();
    } catch (err) {
      log.warn("transcript snapshot failed for session %s: %s", this.sessionId, err);
      return [];
    }
  }

  /** This session's slash commands, or undefined when no catalog is available.
   *  Empty is NEVER surfaced as empty: an empty list means any of "discovery
   *  threw", "discovery hasn't landed yet" and "this agent has no commands", and
   *  a supervisor told it holds the complete set on that basis would refuse
   *  every command the agent really has. Deliberately NOT gated on
   *  `capsDiscovered` — that flag opens on the MODEL list, and claude ingests
   *  commands outside it, so gating here would drop a catalog that exists.
   *
   *  `builtin:*` entries are excluded because invoking one sends the agent no
   *  turn at all: `prompt()` above short-circuits `builtin:compact` into
   *  `compact()`, and codex's `sendPrompt` intercepts `builtin:review` the same
   *  way — a supervisor that injected one would then wait for a turn end nothing
   *  raises. Every backend appends `builtin:compact` unconditionally at the end
   *  of ingest, so without this filter a session with no real commands would
   *  claim a complete catalog of one. */
  commandCatalog(): CapCommand[] | undefined {
    const promptable = this.capCommands.filter((c) => !c.id.startsWith("builtin:"));
    return promptable.length ? promptable : undefined;
  }

  // An answer retracts the prompt too: only the client that answered knows it
  // is gone, and every other client � plus a reconnect snapshot read before
  // the answer landed � would otherwise keep a card nothing clears. Sent before
  // the backend hears the answer, so the card leaves ahead of what follows it.
  resolvePermission(permissionId: string, optionId: string, note?: string): void {
    const pending = this.pendingApprovals.get(permissionId);
    if (!pending) return;
    this.pendingApprovals.delete(permissionId);
    this.settleGroup(permissionId, pending.group);
    this.send(createMessage("agent:request-retracted", { sessionId: this.sessionId, permissionId }));
    const options = (pending.frame as { options?: ReadonlyArray<{ optionId: string; kind: string }> }).options ?? [];
    const rejects = options.find((o) => o.optionId === optionId)?.kind === "reject";
    const reason = rejects ? note?.trim() : undefined;
    pending.answer(optionId, reason ? reason : undefined);
  }

  resolveQuestion(questionId: string, answer: string | string[]): void {
    const pending = this.pendingQuestions.get(questionId);
    if (!pending) return this.resolveUnknownQuestion(questionId, answer);
    this.pendingQuestions.delete(questionId);
    this.settleGroup(questionId, pending.group);
    this.send(createMessage("agent:request-retracted", { sessionId: this.sessionId, questionId }));
    pending.answer(translateAnswer(answer, pending));
  }

  dispose(): Promise<void> {
    if (this.disposal) return this.disposal;
    let resolve!: () => void;
    let reject!: (error: unknown) => void;
    this.disposal = new Promise<void>((yes, no) => { resolve = yes; reject = no; });
    // Withdraw anything still on screen BEFORE the disposed flag goes up, so a
    // prompt torn down mid-turn (LRU eviction, focus disposal) doesn't wedge.
    try { this.retractAllPending(); } catch { /* Delivery cannot prevent backend cleanup. */ }
    try { if (this.hasBackgroundTasks) this.emitBackgroundTasks([]); } catch { /* Delivery cannot prevent backend cleanup. */ }
    this.disposed = true;
    try {
      Promise.resolve(this.disposeBackend()).then(resolve, reject);
    } catch (error) {
      reject(error);
    }
    return this.disposal;
  }

  // ==========================================================================
  // Turns
  // ==========================================================================

  /** Open a turn and emit agent:turn-start. Pass `turnId` when the provider
   *  named it (turnSource "backend"); omit to mint `turn-<n>`. A backend whose
   *  event carried no id gets a null active turn and a turn-start naming "",
   *  which is what the app already receives today. */
  protected openTurn(turnId?: string | null): void {
    this.activeTurnId = turnId === undefined ? `turn-${this.turnCounter++}` : turnId;
    // Each new turn starts clean: a cancel whose turn-end never arrived must
    // not bleed a stale intent into this one.
    this.cancelRequested = false;
    this.send(createMessage("agent:turn-start", {
      sessionId: this.sessionId,
      turnId: this.activeTurnId ?? "",
    }));
  }

  /** Emit agent:turn-end and run the turn-boundary teardown. `turnId` overrides
   *  the open one (codex's turn/completed carries its own). */
  protected closeTurn(o: { stopReason: "end_turn" | "cancelled" | "error"; error?: AgentError; turnId?: string }): void {
    this.send(createMessage("agent:turn-end", {
      sessionId: this.sessionId,
      turnId: o.turnId ?? this.activeTurnId ?? "",
      stopReason: o.stopReason,
      ...(o.error ? { error: o.error } : {}),
    }));
    this.endTurn();
  }

  /** Turn-boundary teardown without a turn-end frame — for a reset that ends the
   *  turn by discarding it (opencode's revert) rather than by finishing it. */
  protected endTurn(): void {
    this.lastTurnId = this.activeTurnId ?? this.lastTurnId;
    this.activeTurnId = null;
    const cancelled = this.cancelRequested;
    this.cancelRequested = false;
    // Per-turn item state is only meaningful within a turn; clearing it keeps
    // these maps bounded across a long session and lets an item id reused next
    // turn re-emit item-added as a first sighting.
    this.seenItems.clear();
    this.itemCache.clear();
    this.clearTurnState();
    this.retractAllPending(cancelled ? undefined : (itemId) => this.promptOutlivesTurn(itemId));
  }

  /** Whether the permission asked for [itemId] is still waited on once the turn
   *  ends, as for a call made by work that runs on in the background. */
  protected promptOutlivesTurn(_itemId: string): boolean {
    return false;
  }

  /** Whether a session-scoped interrupt can be issued at all (opencode has no
   *  session to abort before start() resolves). */
  protected interruptReady(): boolean {
    return true;
  }

  // ==========================================================================
  // Items and other frames
  // ==========================================================================

  /** Emit agent:item-added / item-updated. `added` overrides the session's
   *  first-sighting set (codex drives added/updated off its own item/started vs
   *  item/completed events). `parentItemId` rides only the ADD frame: the app
   *  anchors a child once, and later updates carry it inside `item`. */
  protected emitItem(
    itemId: string,
    fields: Record<string, unknown>,
    o: { turnId: string; added?: boolean; parentItemId?: string },
  ): void {
    let added = o.added;
    if (added === undefined) {
      added = !this.seenItems.has(itemId);
      if (added) this.seenItems.set(itemId, o.turnId);
    }
    let item: Record<string, unknown> = fields;
    if (this.profile.mergeItems) {
      // The app treats each item frame as a full replacement, so a partial
      // update (e.g. tool completion) merges over the cached item.
      item = { ...this.itemCache.get(itemId), ...fields, itemId };
      this.itemCache.set(itemId, item);
    }
    this.send(createMessage(added ? "agent:item-added" : "agent:item-updated", {
      sessionId: this.sessionId,
      turnId: o.turnId,
      itemId,
      ...(added && o.parentItemId ? { parentItemId: o.parentItemId } : {}),
      item: item as AgentItem,
    }));
  }

  /** Last full item emitted under `itemId`, or undefined once the turn that
   *  owned it ended (endTurn clears the cache) or for a backend that does not
   *  `mergeItems`. Read-only on purpose: a backend that needs an item to
   *  outlive its turn must copy it out, not mutate the merge cache. Exists for
   *  work whose settle lands in a LATER turn than the item it completes —
   *  claude's background tasks, the one case the per-turn clear cannot serve. */
  protected cachedItem(itemId: string): Record<string, unknown> | undefined {
    return this.itemCache.get(itemId);
  }

  /** Whether [itemId] was sent as part of [turnId]. Not the same as having been
   *  sent since that turn opened: a background task settles its item under the
   *  turn that launched it, whatever is running. */
  protected itemSentIn(itemId: string, turnId: string): boolean {
    return this.seenItems.get(itemId) === turnId;
  }

  protected emitDelta(itemId: string, textChunk: string, turnId: string): void {
    this.send(createMessage("agent:item-delta", {
      sessionId: this.sessionId,
      turnId,
      itemId,
      textChunk,
    }));
  }

  /** The synthetic `plan:<turnId>` item, always as item-updated: a plan is one
   *  row the whole turn long, so first-sighting bookkeeping would only decide
   *  which frame name carries an identical payload. */
  protected emitPlan(turnId: string, entries: ReadonlyArray<{ text: string; status: string }>): void {
    const itemId = `plan:${turnId}`;
    this.send(createMessage("agent:item-updated", {
      sessionId: this.sessionId,
      turnId,
      itemId,
      item: { itemId, kind: "plan", entries } as AgentItem,
    }));
  }

  protected emitUsage(u: {
    turnId?: string;
    total: UsageBreakdown;
    last?: UsageBreakdown;
    contextWindow?: number | null;
  }): void {
    const frame = createMessage("agent:usage", {
      sessionId: this.sessionId,
      ...(u.turnId !== undefined ? { turnId: u.turnId } : {}),
      total: u.total,
      ...(u.last !== undefined ? { last: u.last } : {}),
      ...(u.contextWindow !== undefined ? { contextWindow: u.contextWindow } : {}),
    });
    this.lastUsage = frame;
    this.send(frame);
  }

  /** The backend's process is gone. Before start() resolves the failure is
   *  start()'s to report; afterwards the frames go out first because the host
   *  stops accepting events synchronously inside onExited. */
  protected endSession(exit: { exitCode: number | null; error: AgentError }): void {
    if (this.disposed || this.ended) return;
    this.ended = true;
    this.endedReason = exit.error.message;
    if (!this.started) return;
    this.emitError(exit.error);
    if (this.activeTurnId) this.closeTurn({ stopReason: "error", error: exit.error });
    this.onExited?.({ exitCode: exit.exitCode });
  }

  protected exitMessage(label: string, code: number | null): string {
    return `${label} session ended unexpectedly${code !== null ? ` (exit ${code})` : ""}`;
  }

  protected emitError(error: AgentError): void {
    this.send(createMessage("agent:error", { sessionId: this.sessionId, error }));
  }

  /** The session's whole background-task inventory. Latest-wins full-list
   *  semantics like agent:capabilities — each frame REPLACES the app's list, so
   *  a settled task drops out by being absent rather than by a delete frame.
   *  Session-scoped, not turn-scoped: a backgrounded shell outlives the turn
   *  that spawned it, which is why this takes no turnId. */
  protected emitBackgroundTasks(tasks: AgentBackgroundTask[]): void {
    this.hasBackgroundTasks = tasks.length > 0;
    this.send(createMessage("agent:background-tasks", { sessionId: this.sessionId, tasks }));
  }

  protected emitSessionReset(): void {
    this.send(createMessage("agent:session-reset", { sessionId: this.sessionId }));
  }

  /** Replayed history reaches the app as ONE frame: sent per item, a long
   *  transcript overruns the relay's per-pair rate limit and the dropped tail
   *  takes agent:turn-end with it. */
  protected emitTranscriptReplay(frames: AbMessage[]): void {
    const replay = createTranscriptReplay(this.sessionId, frames);
    if (replay) this.send(replay);
  }

  // ==========================================================================
  // Prompts (permissions + questions)
  // ==========================================================================

  /** Open a retraction group; `retract()` withdraws every still-open prompt in
   *  it (each answered with null) and emits their agent:request-retracted. */
  protected promptGroup(): PromptGroup {
    return new PromptGroupImpl((g) => this.retractGroup(g));
  }

  /** Emit agent:permission-request. `permissionId` is supplied only by a
   *  backend whose provider names the prompt itself (opencode); the rest mint. */
  protected askPermission(
    req: PermissionRequest,
    answer: (optionId: string | null, note?: string) => void,
    group?: PromptGroup,
  ): string {
    const permissionId = req.permissionId ?? `perm-${this.approvalCounter++}`;
    const g = group as PromptGroupImpl | undefined;
    const frame = createMessage("agent:permission-request", {
      sessionId: this.sessionId,
      permissionId,
      ...(req.itemId !== undefined ? { itemId: req.itemId } : {}),
      title: req.title,
      ...(req.reason !== undefined ? { reason: req.reason } : {}),
      ...(req.command !== undefined ? { command: req.command } : {}),
      ...(req.commandExact !== undefined ? { commandExact: req.commandExact } : {}),
      ...(req.commandShell !== undefined ? { commandShell: req.commandShell } : {}),
      ...(req.cwd !== undefined ? { cwd: req.cwd } : {}),
      ...(req.detail !== undefined ? { detail: req.detail } : {}),
      options: req.options as Array<{ optionId: string; label: string; kind: "allow_once" | "allow_always" | "reject" }>,
    });
    this.pendingApprovals.set(permissionId, { answer, group: g, frame });
    g?.ids.add(permissionId);
    this.send(frame);
    return permissionId;
  }

  /** Emit agent:question. `labels` lets the session translate the synthetic
   *  index id the app echoes back into the label the backend answers by. */
  protected askQuestion(
    req: QuestionRequest,
    answer: (value: string | string[] | null) => void,
    o?: { labels?: readonly string[]; group?: PromptGroup; single?: boolean },
  ): string {
    const questionId = req.questionId ?? `q-${this.questionCounter++}`;
    const g = o?.group as PromptGroupImpl | undefined;
    const frame = createMessage("agent:question", {
      sessionId: this.sessionId,
      questionId,
      ...(req.itemId !== undefined ? { itemId: req.itemId } : {}),
      kind: req.kind,
      prompt: req.prompt,
      ...(req.isSecret ? { isSecret: true } : {}),
      ...(req.required ? { required: true } : {}),
      ...(req.options ? { options: req.options as Array<{ id: string; label: string; description?: string }> } : {}),
    });
    this.pendingQuestions.set(questionId, {
      answer,
      group: g,
      frame,
      ...(o?.labels ? { labels: o.labels } : {}),
      ...(o?.single ? { single: true } : {}),
    });
    g?.ids.add(questionId);
    this.send(frame);
    return questionId;
  }

  /** Withdraw every prompt still open: emit agent:request-retracted and answer
   *  each with null so the backend can close out whatever it owes its provider.
   *  A permission [keep] accepts is asked again instead: every reader of the
   *  stream drops a session's open requests at a turn end. It gets a new id, as
   *  a client reading a snapshot treats a withdrawn id as gone for good. */
  protected retractAllPending(keep?: (itemId: string) => boolean): void {
    // Snapshot then clear before invoking callbacks: an answer callback may
    // synchronously touch the maps, so iterating them live is needlessly
    // fragile. Permissions before questions, which is the order the app has
    // always seen them withdrawn in.
    const approvals = [...this.pendingApprovals];
    this.pendingApprovals.clear();
    const questions = [...this.pendingQuestions];
    this.pendingQuestions.clear();
    const attempt = (callback: () => void) => {
      try { callback(); } catch (error) { log.warn({ error }, "Failed to withdraw pending request"); }
    };
    for (const [permissionId, p] of approvals) {
      attempt(() => this.send(createMessage("agent:request-retracted", { sessionId: this.sessionId, permissionId })));
      const req = p.frame as unknown as PermissionRequest;
      if (req.itemId !== undefined && keep?.(req.itemId)) {
        p.group?.ids.delete(permissionId);
        attempt(() => this.askPermission({ ...req, permissionId: undefined }, p.answer, p.group));
        continue;
      }
      this.settleGroup(permissionId, p.group);
      attempt(() => p.answer(null));
    }
    for (const [questionId, p] of questions) {
      attempt(() => this.send(createMessage("agent:request-retracted", { sessionId: this.sessionId, questionId })));
      this.settleGroup(questionId, p.group);
      attempt(() => p.answer(null));
    }
  }

  private retractGroup(group: PromptGroupImpl): void {
    if (group.done) return;
    group.done = true;
    for (const id of [...group.ids]) {
      group.ids.delete(id);
      const approval = this.pendingApprovals.get(id);
      if (approval) {
        this.pendingApprovals.delete(id);
        this.send(createMessage("agent:request-retracted", { sessionId: this.sessionId, permissionId: id }));
        approval.answer(null);
        continue;
      }
      const question = this.pendingQuestions.get(id);
      if (question) {
        this.pendingQuestions.delete(id);
        this.send(createMessage("agent:request-retracted", { sessionId: this.sessionId, questionId: id }));
        question.answer(null);
      }
    }
  }

  private settleGroup(id: string, group: PromptGroupImpl | undefined): void {
    if (!group) return;
    group.ids.delete(id);
    if (group.ids.size === 0) group.done = true;
  }

  // ==========================================================================
  // Capabilities + config
  // ==========================================================================

  /**
   * The three `current*` keys are emitted in one fixed order for every backend,
   * where the drivers used to disagree (claude put mode before effort, codex and
   * opencode the reverse). Nothing downstream reads JSON key order: the relay
   * routes ciphertext, the app field-addresses `AgentCapabilities`, and the
   * MessageBus dedup/replay cache compares payloads it stringified itself, so a
   * consistent new order stays internally consistent.
   */
  protected emitCapabilities(): void {
    const currentModelId = this.selModel ?? this.liveModelId();
    this.send(createMessage("agent:capabilities", {
      sessionId: this.sessionId,
      // Not-ready until a real catalog lands, so the app renders a loading
      // state rather than an empty selector row.
      ready: this.capsDiscovered,
      canRevert: this.canRevert,
      commands: this.capCommands,
      modes: this.capModes,
      models: this.capModels,
      ...(currentModelId ? { currentModelId } : {}),
      ...(this.selMode ? { currentModeId: this.selMode } : {}),
      ...(this.selEffort ? { currentEffortId: this.selEffort } : {}),
    }));
  }

  /** Open the config gate: flush the picks queued before discovery, then
   *  advertise. A backend whose discovery came back EMPTY must not call this —
   *  the queued picks would flush against nothing and be dropped, with no later
   *  discovery able to recover them. */
  protected capabilitiesReady(): void {
    if (this.disposed) return;
    this.capsDiscovered = true;
    const queued = this.pendingConfig;
    this.pendingConfig = [];
    for (const p of queued) this.applyConfig(p.key, p.value);
    this.openConfigGate();
    this.emitCapabilities();
  }

  async whenConfigApplied(): Promise<void> {
    if (this.pendingConfig.length) await this.configGate;
    await Promise.all(this.inflightPicks);
  }

  /** Validate one pick against the advertised lists and write it optimistically.
   *  Rejected picks get no echo — the absent capabilities frame is the signal. */
  private applyConfig(key: string, value: string): boolean {
    const pick = resolveConfigPick(key, value, {
      models: this.capModels,
      modes: this.capModes,
      // Effort picks validate against the explicit selection, falling back to
      // whatever model the backend reports as live.
      currentModelId: this.selModel ?? this.liveModelId(),
      currentEffortId: this.selEffort,
    });
    if (!pick) return false;
    if (!this.validateSelection(pick)) return false;
    const prev: SelectionSnapshot = {
      model: this.selModel,
      mode: this.selMode,
      effort: this.selEffort,
      modelExplicit: this.modelExplicit,
      effortExplicit: this.effortExplicit,
    };
    switch (pick.key) {
      case "model":
        this.selModel = pick.id;
        this.modelExplicit = true;
        // A carried-over effort the new model doesn't support would fail the turn.
        if (pick.clearEffort) this.selEffort = undefined;
        break;
      case "effort":
        this.selEffort = pick.id;
        this.effortExplicit = true;
        break;
      case "mode":
        this.selMode = pick.id;
        break;
    }
    this.applySelection(pick, prev);
    return true;
  }

  /**
   * A selection is written optimistically and pushed to the provider
   * fire-and-forget, but that call is fallible: claude's CLI arbitrates picks it
   * never advertised (permission mode "auto" is gated per-model, and no
   * discovery API reports which models allow it) and answers an unsupported one
   * with a rejection. Unguarded, that reaches the host's process-level
   * unhandledRejection hook and takes down every project on the machine. Roll
   * the optimistic write back and re-emit so the app's pills report the state
   * the session is actually in.
   */
  protected guardPick(call: Promise<unknown> | undefined, axis: string, id: string, revert: () => void): void {
    const seq = (this.pickSeq.get(axis) ?? 0) + 1;
    this.pickSeq.set(axis, seq);
    if (call) {
      const settled = call.then(() => {}, () => {});
      this.inflightPicks.add(settled);
      void settled.then(() => this.inflightPicks.delete(settled));
    }
    // The trailing catch keeps the handler total: emitCapabilities() writes to
    // the transport, and a throw there would reject this .catch()'s own promise
    // — landing right back on the hook this guard exists to keep clear.
    void call?.catch((err) => {
      if (this.disposed) return;
      log.warn("%s pick \"%s\" rejected for session %s: %s", axis, id, this.sessionId, err);
      // A newer pick on this axis already superseded ours and the provider took
      // it; rolling back now would clobber a selection that actually applied.
      if (this.pickSeq.get(axis) !== seq) return;
      revert();
      this.emitCapabilities();
    }).catch(() => {});
  }
}

function translateAnswer(answer: string | string[], p: Pending<string | string[]>): string | string[] {
  const value = p.single && Array.isArray(answer) ? (answer[0] ?? "") : answer;
  const labels = p.labels;
  if (!labels) return value;
  // The app echoes back synthetic option ids; opencode and codex both answer by
  // LABEL. A value that isn't a valid index passes through unchanged — a caller
  // that already sent a label still works.
  const toLabel = (v: string): string => {
    const i = Number(v);
    return Number.isInteger(i) && i >= 0 && i < labels.length ? labels[i]! : v;
  };
  return Array.isArray(value) ? value.map(toLabel) : toLabel(value);
}
