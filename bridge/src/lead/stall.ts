import { createHash } from "node:crypto";
import { PROGRESS_KEY_MEMORY, STALL_TURN_ENDS, type LeadGit, type StallCounter } from "./contracts";

/** One digest of everything that would change if the task's workers did real work. */
export async function progressKey(
  git: LeadGit,
  parts: { sessionId: string; checkoutPath: string; base: string }[],
  goalsDone: number,
): Promise<string> {
  const out: string[] = [];
  // A fixed order keeps the key independent of the order workers were started in.
  for (const part of [...parts].sort((a, b) => (a.sessionId < b.sessionId ? -1 : a.sessionId > b.sessionId ? 1 : 0))) {
    const run = async (args: string[]): Promise<string> => {
      const r = await git(part.checkoutPath, args);
      // A failed git call must not read as "nothing changed": a constant "?"
      // is stable on its own, but never equal to a real empty status.
      return r.exitCode === -1 ? "?" : r.stdout.trim();
    };
    const [tip, status, stat] = await Promise.all([
      run(["rev-parse", "HEAD"]),
      run(["status", "--porcelain=v1", "-uall"]),
      run(["diff", "--stat"]),
    ]);
    out.push(tip, status, stat);
  }
  out.push(String(goalsDone));
  return createHash("sha1").update(out.join("\n")).digest("hex");
}

export type StallStep = "none" | "progress" | "replan" | "stuck";

export class StallTracker {
  onTurnEnd(
    stall: StallCounter,
    key: string,
    ctx: { failed: boolean; asked?: boolean; goalDoneSinceStall: boolean; now: number },
  ): { next: StallCounter; step: StallStep } {
    // A failed turn says nothing about progress, so it neither counts nor resets.
    if (ctx.failed) return { next: stall, step: "none" };

    if (!stall.recentProgressKeys.includes(key)) {
      const next: StallCounter = {
        ...stall,
        noProgressTurnEnds: 0,
        recentProgressKeys: [...stall.recentProgressKeys, key].slice(-PROGRESS_KEY_MEMORY),
      };
      if (stall.stalls === 1 && ctx.goalDoneSinceStall) {
        next.stalls = 0;
        delete next.replanDemandedAt;
      }
      return { next, step: "progress" };
    }

    // A turn spent waiting on the user's answer says nothing about whether the worker is stuck.
    if (ctx.asked) return { next: stall, step: "none" };

    // A key seen within the memory is not progress: a file toggled back and
    // forth would otherwise reset the count on every turn.
    const count = stall.noProgressTurnEnds + 1;
    if (count < STALL_TURN_ENDS || stall.stalls >= 2) {
      return { next: { ...stall, noProgressTurnEnds: count }, step: "none" };
    }
    if (stall.stalls === 0) {
      return { next: { ...stall, noProgressTurnEnds: 0, stalls: 1, replanDemandedAt: ctx.now }, step: "replan" };
    }
    return { next: { ...stall, noProgressTurnEnds: 0, stalls: 2 }, step: "stuck" };
  }

  /** Lifts only the send gate; the counter keeps running so a plan that changes nothing still reaches stall 2. */
  onPlanUpdated(stall: StallCounter): StallCounter {
    const next = { ...stall };
    delete next.replanDemandedAt;
    return next;
  }

  sendGateClosed(stall: StallCounter): boolean {
    return stall.replanDemandedAt !== undefined;
  }

  afterHint(stall: StallCounter): StallCounter {
    return { ...stall, stalls: 1, noProgressTurnEnds: 0 };
  }
}
