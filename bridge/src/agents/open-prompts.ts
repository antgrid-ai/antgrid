/**
 * The prompts an AGENT is displaying in its own terminal, per slot, keyed by the
 * id it gave that tool call and carrying the tool the prompt belongs to.
 *
 * It exists because one block is announced twice: the tool hook that names the
 * prompt fires first, and the CLI schedules a generic permission notification
 * seconds later that can only say "Permission needed". The api-server reads this
 * to drop the second — for an UNARMED session too, which is why the state lives
 * here rather than in the Handler engine.
 *
 * The tool is what makes it a prompt latch rather than a slot latch, and that is
 * the whole difference: an agent batches AskUserQuestion alongside a Bash call
 * that needs approval, and a predicate answering about the SLOT silences the
 * approval nobody has been told about.
 */

/** The two routes one notification hook invocation posts to. Each asks about
 *  the same CLI notification, so each gets its own claim on a prompt's
 *  follow-up — one route claiming it must not leave the other forwarding it. */
export type FollowUpChannel = "notify" | "handler-event";

/** How long after a prompt opens an UNNAMED permission notification is still
 *  read as that prompt's own. Claude sends it once the dialog has sat idle for
 *  its `messageIdleNotifThresholdMs` (6 s by default): observed at +6.4 s to
 *  +6.7 s, with one outlier at +12.4 s (issue #258). Past this a tool-less
 *  notification is more likely a different block, such as a subagent's
 *  permission prompt, and is forwarded. A user who raised the threshold past
 *  this gets the duplicate push back, which is the safe way to be wrong. */
export const UNNAMED_FOLLOW_UP_WINDOW_MS = 30_000;

interface OpenPrompt {
  tool: string | undefined;
  openedAt: number;
  claimedBy: Set<FollowUpChannel>;
}

export class OpenAgentPrompts {
  /** terminalId → promptId → what is on screen. */
  private byTerminal = new Map<string, Map<string, OpenPrompt>>();

  constructor(private readonly now: () => number = Date.now) {}

  /** A prompt whose report carried no id of its own. Kept under one shared key
   *  rather than dropped: the report still proves a prompt is on screen, and its
   *  completion arrives spelled the same way, so open and close still pair.
   *  Nothing outside this class ever sees it — an uncorrelatable id must never
   *  reach the Handler engine, where "no id" means "every prompt is gone". */
  private static readonly UNIDENTIFIED = "";

  private static key(promptId: string | undefined): string {
    return promptId || OpenAgentPrompts.UNIDENTIFIED;
  }

  open(terminalId: string, promptId: string | undefined, tool: string | undefined): void {
    const open = this.byTerminal.get(terminalId) ?? new Map<string, OpenPrompt>();
    open.set(OpenAgentPrompts.key(promptId), { tool, openedAt: this.now(), claimedBy: new Set() });
    this.byTerminal.set(terminalId, open);
  }

  close(terminalId: string, promptId: string | undefined): void {
    const open = this.byTerminal.get(terminalId);
    if (!open) return;
    open.delete(OpenAgentPrompts.key(promptId));
    if (open.size === 0) this.byTerminal.delete(terminalId);
  }

  /**
   * Is [tool]'s own prompt on screen for [terminalId]? An unnamed tool answers
   * NO: the caller could not say which prompt it is asking about, and this
   * predicate can only ever silence — a wrong yes costs a block nobody hears
   * about, a wrong no costs one duplicate push. {@link claimUnnamedFollowUp} is
   * the bounded answer for the unnamed case.
   */
  has(terminalId: string, tool: string | undefined): boolean {
    if (tool === undefined) return false;
    const open = this.byTerminal.get(terminalId);
    if (!open) return false;
    for (const held of open.values()) if (held.tool === tool) return true;
    return false;
  }

  /**
   * Claims a permission notification that names NO tool as the follow-up of a
   * prompt already on screen, and answers whether it did. In a terminal session
   * Claude never names the tool in that notification (issue #258), so
   * {@link has} cannot match it, yet the bare "Claude needs your permission"
   * also comes from real blocks this latch never saw, subagent permission
   * prompts among them. So a prompt absorbs at most ONE such notification per
   * channel, and only inside {@link UNNAMED_FOLLOW_UP_WINDOW_MS} of opening:
   * the question's own follow-up is dropped, and anything after it is forwarded.
   * The oldest prompt claims first: its follow-up is the one due soonest.
   */
  claimUnnamedFollowUp(terminalId: string, channel: FollowUpChannel): boolean {
    const open = this.byTerminal.get(terminalId);
    if (!open) return false;
    const cutoff = this.now() - UNNAMED_FOLLOW_UP_WINDOW_MS;
    let oldest: OpenPrompt | undefined;
    for (const held of open.values()) {
      if (held.openedAt < cutoff || held.claimedBy.has(channel)) continue;
      if (!oldest || held.openedAt < oldest.openedAt) oldest = held;
    }
    if (!oldest) return false;
    oldest.claimedBy.add(channel);
    return true;
  }

  /** Is ANY prompt on screen for [terminalId]? Safe only for a check that keeps
   *  a block alive; a yes here must never silence a push, which is {@link has},
   *  keyed by tool, or the bounded {@link claimUnnamedFollowUp}. */
  hasAny(terminalId: string): boolean {
    return this.byTerminal.has(terminalId);
  }

  /** Everything the slot was displaying is gone — its turn ended, or the
   *  terminal did. A prompt cannot outlive its turn, and a slot id is reused by
   *  a same-id restart, so a stale entry would silence the next run's blocks. */
  clear(terminalId: string): void {
    this.byTerminal.delete(terminalId);
  }
}
