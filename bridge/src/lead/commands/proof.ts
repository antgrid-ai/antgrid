// The proof runner and the merge path are not part of this build. Both tools
// stay registered so the Lead's tool list is stable, and answer with a clear
// refusal instead of an unknown-tool error.

import { LeadRefusal } from "../contracts";
import type { LeadCtx } from "../service";
import type { Actor, Result } from "./tasks";

const NOT_BUILT = "This bridge cannot run proofs or merges yet.";

export async function runProof(_ctx: LeadCtx, _actor: Actor, _input: { goalId: string }): Promise<Result> {
  throw new LeadRefusal("INTERNAL", NOT_BUILT);
}

export async function integrate(_ctx: LeadCtx, _actor: Actor, _input: { taskId: string; workerId: string }): Promise<Result> {
  throw new LeadRefusal("INTERNAL", NOT_BUILT);
}

/** `retry` on a blocked merge or final check has nothing to retry yet. */
export async function retryBlockedIntegration(): Promise<Result> {
  throw new LeadRefusal("INTERNAL", NOT_BUILT);
}
