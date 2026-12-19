// How long an agent has to ping /hook-alive after a prompt is submitted into it.
// Measured at 3s on a cold codex TUI; firing early is a false "hooks are dead".
export const HOOK_ALIVE_PROBE_MS = 20_000;

export interface HookAliveProbeDeps {
  /** The agent expected to ping, or undefined when this spawn declares no probe. */
  probeAgent(terminalId: string): string | undefined;
  /** A key sent now answers a startup prompt instead of reaching the composer. */
  startupPromptShowing(terminalId: string): boolean;
  /** The deadline passed with no ping. */
  onSilent(terminalId: string, agent: string): void;
  timeoutMs?: number;
}

/**
 * The /hook-alive drift probe: silence after a submit means the injected hooks
 * are not running. Armed by the first submit, never the spawn — codex runs
 * SessionStart on its first thread, so a spawn-time deadline tripped on every
 * codex session. Only {@link reset} (a respawn) clears an entry, which keeps
 * the verdict — and the warning — one per spawn.
 */
export class HookAliveProbe {
  /** One object per armed spawn, so a deadline left by a run that has since
   *  been replaced finds a different entry and stands down. */
  private readonly state = new Map<string, { pinged: boolean }>();

  constructor(private readonly deps: HookAliveProbeDeps) {}

  arm(terminalId: string): void {
    const agent = this.deps.probeAgent(terminalId);
    if (!agent || this.state.has(terminalId)) return;
    // That Enter goes to a screen like codex's "Update now", not a prompt, so
    // no hook has reason to run; the next submit arms instead.
    if (this.deps.startupPromptShowing(terminalId)) return;
    const entry = { pinged: false };
    this.state.set(terminalId, entry);
    setTimeout(() => {
      if (this.state.get(terminalId) !== entry || entry.pinged) return;
      this.deps.onSilent(terminalId, agent);
    }, this.deps.timeoutMs ?? HOOK_ALIVE_PROBE_MS).unref?.();
  }

  /** Also records a ping that beats the first submit, so that submit arms
   *  nothing. */
  pinged(terminalId: string): void {
    const entry = this.state.get(terminalId);
    if (entry) entry.pinged = true;
    else this.state.set(terminalId, { pinged: true });
  }

  reset(terminalId: string): void {
    this.state.delete(terminalId);
  }
}
