import { RunawayGuard } from "../safety/runaway-guard";
import { RUNAWAY_LINES, RUNAWAY_REPEAT_WINDOW, RUNAWAY_WINDOW_MS } from "./contracts";

/** Caps how fast the Lead may feed one task's workers: a repeated line is a
 *  circular exchange, and a burst of lines is a loop even when every line differs. */
export class LeadRunawayGuard {
  private readonly windows = new Map<string, number[]>();

  // The wrapped guard's own consecutive cap is disabled: the rate window below
  // replaces it, and only its repeat detection is wanted.
  constructor(
    private readonly guard = new RunawayGuard(Number.MAX_SAFE_INTEGER, RUNAWAY_REPEAT_WINDOW),
    private readonly now: () => number = Date.now,
  ) {}

  check(taskId: string, workerId: string, text: string): string | null {
    const circular = this.guard.check(workerId, text);
    if (circular) return circular;
    const n = this.countInWindow(taskId);
    if (n >= RUNAWAY_LINES) {
      return `runaway cap reached (${n} lines in ${Math.round(RUNAWAY_WINDOW_MS / 1000)} seconds)`;
    }
    return null;
  }

  recordAutoReply(taskId: string, workerId: string, text: string): void {
    this.guard.recordAutoReply(workerId, text);
    const w = this.windows.get(taskId) ?? [];
    w.push(this.now());
    this.windows.set(taskId, w);
  }

  release(taskId: string, workerIds: readonly string[]): void {
    for (const id of workerIds) this.guard.reset(id);
    this.windows.delete(taskId);
  }

  recordProgress(workerId: string): void {
    this.guard.recordProgress(workerId);
  }

  countInWindow(taskId: string): number {
    const w = this.windows.get(taskId);
    if (!w) return 0;
    const cutoff = this.now() - RUNAWAY_WINDOW_MS;
    const kept = w.filter((t) => t > cutoff);
    if (kept.length === 0) this.windows.delete(taskId);
    else this.windows.set(taskId, kept);
    return kept.length;
  }
}
