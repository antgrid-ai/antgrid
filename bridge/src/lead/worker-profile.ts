import type { DriverWorkerProfile, LeadTask } from "./contracts";

/** What a driver needs to launch a lead-made worker. It carries no tool allow
 *  list on purpose: every shell prompt must reach the bridge's own decision. */
export function leadWorkerProfile(
  task: LeadTask,
  base: string,
  roots: { checkoutPath: string; common: string; worktreeId: string; branchFamily: string },
): DriverWorkerProfile {
  return {
    allowedCommands: task.allowedCommands.map((c) => c.command),
    routineGitBase: base,
    checkoutPath: roots.checkoutPath,
    gitRoots: { common: roots.common, worktreeId: roots.worktreeId, branchFamily: roots.branchFamily },
  };
}
