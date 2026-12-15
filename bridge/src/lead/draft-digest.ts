import { createHash } from "node:crypto";
import type { LeadTask } from "./contracts";

/**
 * A short fingerprint of everything a Start or an OK authorizes on a task that
 * has not started: what it delivers, what it may run, where it lands and any
 * change waiting for the user's OK. The app echoes the value it rendered, so a
 * change made between the user reading the card and tapping is refused rather
 * than approved unseen.
 */
export function draftDigest(t: LeadTask): string {
  const seen = {
    title: t.title,
    goals: t.goals.filter((g) => g.state !== "dropped").map((g) => [g.title, g.quote, g.proof]),
    commands: t.allowedCommands.map((c) => c.command),
    base: t.base ?? null,
    after: t.afterTaskIds ?? [],
    research: t.research === true,
    pending: t.backlog?.pending ?? null,
  };
  return createHash("sha256").update(JSON.stringify(seen)).digest("hex").slice(0, 16);
}
