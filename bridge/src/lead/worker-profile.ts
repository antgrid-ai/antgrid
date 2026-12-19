import type { DriverWorkerProfile } from "./contracts";

/** What a driver needs to launch a lead-made worker. It carries no tool allow
 *  list on purpose: every request the vendor raises goes to the user. */
export function leadWorkerProfile(
  roots: { checkoutPath: string; common: string; worktreeId: string; branchFamily: string },
): DriverWorkerProfile {
  return {
    checkoutPath: roots.checkoutPath,
    gitRoots: { common: roots.common, worktreeId: roots.worktreeId, branchFamily: roots.branchFamily },
  };
}
