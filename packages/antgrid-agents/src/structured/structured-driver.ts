import type { AbMessage } from "../protocol";
import type { CapCommand } from "./chat-session";
import type { WorkerPermissionMode } from "../agents/types";

// Who typed a prompt. Absent means unattributed, and a provider that gates on
// it (Claude Code's strict isHuman() checks) treats that as NOT human — so only
// a caller that knows a person typed the text may pass {kind:"human"}. A
// session-bus line or a scheduled/initial prompt must not.
export type PromptOrigin = { kind: "human" };

// Structural type the manager needs from a driver (CodexDriver satisfies it).
export interface StructuredDriver {
  // Readiness and native identity can arrive independently; identity uses DriverCtx.onAgentSession.
  start(resumeId?: string, signal?: AbortSignal): Promise<void>;
  // commandId present => slash-command invocation; text carries only the args.
  prompt(text: string, commandId?: string, origin?: PromptOrigin): Promise<void>;
  // Returns whether a live turn was actually interrupted. False means there was
  // nothing to cancel, and the manager answers the client itself — see the
  // agent:cancel case in handleAgentMessage.
  cancel(turnId?: string): Promise<boolean>;
  compact?(): Promise<void>;
  // Like compact, and also says when the compaction is over; absent when the compaction runs as a turn whose end says so (Codex).
  beginCompaction?(): { finished: Promise<void> };
  revert?(target: { turnId?: string; itemId?: string; messageId?: string; partId?: string }): Promise<void>;
  // Store a session-scoped selection (model/effort/mode); applied on the next
  // turn. Unknown keys/ids are ignored (no error round-trip — the absent
  // capabilities echo is the signal).
  setConfig(key: string, value: unknown): void;
  // Settles once every selection queued before capability discovery has reached
  // the provider; at once when nothing is queued. A first prompt sent sooner
  // runs on the backend's default model.
  whenConfigApplied?(): Promise<void>;
  // The Lead's worker mode changes while workers run; presence is the capability.
  // Resolves false (or returns false) when the live switch was refused and the driver kept its previous mode.
  setWorkerMode?(mode: WorkerPermissionMode): void | boolean | Promise<boolean>;
  // Re-derive this session's completed-turn transcript from the live backend on
  // demand (no restart). Optional: only chat-capable drivers implement it.
  // Returns [] when there's nothing to backfill, or a turn is actively
  // streaming and can't be safely partial-included.
  getTranscriptSnapshot?(): Promise<AbMessage[]>;
  // The turn streaming right now, or null when idle. Sent beside a snapshot so a
  // client can tell whether the turn it last saw open is still running: the
  // snapshot renumbers turns (`resumed:N`), so its frames cannot say.
  liveTurnId?(): string | null;
  // What is open right now that no transcript carries: unanswered permission
  // requests and questions, and the latest session usage. The full set, so a
  // client replaces its prompts with it — one missing is one answered elsewhere.
  liveFrames?(): AbMessage[];
  /** `note` is the user's reason, sent only with a reject option. */
  resolvePermission(permissionId: string, optionId: string, note?: string): void;
  resolveQuestion(questionId: string, answer: string | string[]): void;
  // Stop one background task (agent:task-stop). Optional for the same reason as
  // getTranscriptSnapshot above: presence IS the capability, so there is no
  // second list to keep in lockstep. The verb is unreachable for a driver that
  // implements nothing — the app only offers a stop for a task the session
  // itself advertised — so the no-op is an invariant, not a silent default.
  stopTask?(taskId: string): Promise<void>;
  // This session's slash commands, or undefined when there is no catalog to
  // offer. Optional for the same reason as stopTask: presence IS the
  // capability, so there is no second list to keep in lockstep.
  commandCatalog?(): CapCommand[] | undefined;
  // May be async: a driver whose backend holds a process-global lock (codex's
  // ~/.codex sqlite) resolves only once that process has fully exited, so a
  // restart doesn't race the dying one for the lock.
  dispose(): void | Promise<void>;
}

export interface DriverRunContext {
  scope: import("../run-scope").AgentRunScope<import("../protocol").AgentOutputEvent>;
  signal: AbortSignal;
  isCurrent: () => boolean;
  onAgentSession: (agentSessionId: string) => void;
}
