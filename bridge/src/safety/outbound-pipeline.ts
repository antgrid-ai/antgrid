// bridge/src/safety/outbound-pipeline.ts
import { logger } from "../logger";
import { classifyDestructive, describeWarning, type FloorWarning } from "./destructive-floor";
import { partitionWarnings, type InstructionAuthorization } from "./authorization";
import type { SnapshotOutcome } from "./snapshot";

const log = logger.child({ component: "outbound-pipeline" });

/** One line a supervisor is about to inject into a session. */
export interface OutboundLine {
  sessionId: string;
  /** What the floor and the runaway guard inspect: the whole line as it reaches the agent. */
  probe: string;
  /** What the floor's absolute-path rule reads; defaults to `probe`. */
  pathText?: string;
  /** The exact text injected; the snapshot planner reads this. */
  written: string;
  /** The session's checkout, never the project path. */
  projectPath: string;
  auth: InstructionAuthorization;
  /** A HARD hit the user approved for exactly this line. */
  hardApproved?: boolean;
}

export interface OutboundPipelineDeps {
  /** The caller's runaway guard; a non-null string is the refusal reason. */
  checkRunaway(probe: string): string | null;
  prepareSnapshots(sessionId: string, text: string, projectPath: string): Promise<SnapshotOutcome[]>;
  releaseOutcomes(outcomes: SnapshotOutcome[]): void;
  /** Re-checked after the snapshot await: false means the target went away meanwhile. */
  stillCurrent(): boolean;
}

export type OutboundVerdict =
  | { kind: "hard"; warning: FloorWarning; reason: string }
  | { kind: "runaway"; reason: string }
  | { kind: "gone" }
  | { kind: "pass"; warn: FloorWarning[]; authorized: FloorWarning[]; snapshots: SnapshotOutcome[] };

/**
 * The guard order for a line about to reach a session: floor, partition, runaway,
 * snapshot, presence. It records nothing; after a successful inject the caller
 * records the runaway hit and then the snapshot outcomes, in that order.
 */
export async function runOutboundPipeline(deps: OutboundPipelineDeps, line: OutboundLine): Promise<OutboundVerdict> {
  const floor = classifyDestructive(line.probe, line.projectPath, line.pathText ?? line.probe);
  // Checked before the partition, and never against it: the HARD tier is
  // liftable by nothing, so no instruction can reach this branch. An approval
  // is the user's own act on exactly this line, not an instruction.
  if (floor.hard.length > 0 && !line.hardApproved) {
    const warning = floor.hard[0]!;
    return { kind: "hard", warning, reason: describeWarning(warning) };
  }
  // What the user's own instructions already authorized drops out of the
  // warning stream. It stays a separate list rather than being filtered away
  // because an authorized action is still snapshotted.
  const { warn, authorized } = partitionWarnings(line.auth, floor.warnings, line.probe, line.projectPath);

  const runaway = deps.checkRunaway(line.probe);
  if (runaway) return { kind: "runaway", reason: runaway };

  if (authorized.length > 0) {
    log.info("floor: %d warning(s) authorized by instruction for %s", authorized.length, line.sessionId);
  }
  // The reason the floor can afford to be advisory: prepare the undo BEFORE the
  // agent is told to do the thing. Authorized warnings count here: a lift drops
  // the warning, never the safety net.
  const snapshots = warn.length + authorized.length > 0
    ? await deps.prepareSnapshots(line.sessionId, line.written, line.projectPath)
    : [];
  // The snapshot pass awaits git and the filesystem; a concurrent disarm may have
  // dropped the target, and injecting into one the user stopped is the boundary
  // this pipeline exists for. What was captured never reached a store, so no later
  // retire can see it, and a backup ref left behind pins its stash commit against
  // `git gc` for the life of the repo; it is released here instead.
  if (!deps.stillCurrent()) {
    deps.releaseOutcomes(snapshots);
    return { kind: "gone" };
  }
  return { kind: "pass", warn, authorized, snapshots };
}
