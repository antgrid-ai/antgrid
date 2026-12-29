/**
 * Keeps the alert hooks the project installer writes (`antgrid-agents/assets/hooks`)
 * from repeating what the user is already told another way. Those hooks run for
 * every agent started in the project and name no session.
 */

/** Marks a session whose own channel already raises its alerts, so the project's
 *  hooks stay silent in it. A session without one must stay unmarked: the
 *  project's hooks may be its only alert. Read by `_resolve-api-port.sh`. */
export function alertChannelEnv(
  terminalId: string,
  observation: { notifications: boolean } | undefined,
): Record<string, string> {
  return observation?.notifications === true ? { ANTGRID_ALERTS_TERMINAL_ID: terminalId } : {};
}

const TWIN_WINDOW_MS = 3_000;

/**
 * A Claude typed into a plain terminal announces a prompt twice: through the
 * project's Notification hook, then as a desktop-notification escape sequence
 * once that hook has finished. The hook's copy is the one kept, because only it
 * also reaches a phone in the background. Each hook alert absorbs one twin.
 */
export class HookAlertTwins {
  private reportedAt = new Map<string, number>();

  constructor(private readonly now: () => number = Date.now) {}

  /** An alert that named no session, which is what a project hook sends. */
  reported(notificationType: string): void {
    this.reportedAt.set(notificationType, this.now());
  }

  /** True when [notice] repeats an alert just reported, which is then spent. */
  claim(notice: { title?: string; body?: string }): boolean {
    if (notice.title !== "Claude Code") return false;
    const type = /needs your permission/.test(notice.body ?? "") ? "permission_request"
      : /waiting for your input/.test(notice.body ?? "") ? "idle"
      : undefined;
    const at = type && this.reportedAt.get(type);
    if (!type || at === undefined) return false;
    this.reportedAt.delete(type);
    return this.now() - at <= TWIN_WINDOW_MS;
  }
}
