// bridge/src/submit-gate.ts

// Holding a submit until the guest is reading. A leaf module: the rules below
// are about a PTY's buffering and a TUI's startup, not about the bridge's own
// plumbing, and `terminal-manager.ts` owns everything they are applied to.

import { logger } from "./logger";
import { BRACKETED_PASTE } from "./terminal-modes";

const log = logger.child({ component: "submit-gate" });

/** Why a held submit was let go. Both reach `send`; only one of them means the
 *  guest is reading, which is what the gate was waiting for. */
type ReleaseReason = "guest ready" | "guest reset";

/**
 * How long a submit waits for the guest to announce itself before going anyway.
 *
 * Generous on purpose: an agent CLI cold-starting a runtime on Windows takes
 * seconds, and the cost of the two outcomes is asymmetric. Waiting too long
 * delays a line nobody is reading yet; giving up too early is the bug this
 * module exists to fix. The bound exists only so a guest that never announces
 * an input mode submits the way it always did rather than never submitting.
 */
export const SUBMIT_READY_TIMEOUT_MS = 15_000;

/**
 * The same wait, for a terminal whose guest has been reading once already.
 *
 * What is being waited out there is an interface swap, not a cold start: the
 * two phases of Claude Code's startup are about 600ms apart, and a modal that
 * drops the mode is back within a frame or two. The cold-start bound is sized
 * for a runtime booting on Windows and would park a line for fifteen seconds
 * behind a swap that resolves in one.
 */
const SUBMIT_REARM_TIMEOUT_MS = 3_000;

/**
 * Whether the guest looks like it is reading, from its output alone.
 *
 * Bracketed paste on its own is not the answer, measured: Claude Code announces
 * DECSET 2004 about 700ms into startup, clears it ~600ms later and announces it
 * again when the real composer mounts. A line written against that FIRST
 * announcement is buffered unread and arrives welded to its own CR — the exact
 * failure {@link SubmitGate} exists to prevent, reached by trusting the wrong
 * half of a two-phase startup.
 *
 * What separates the two phases is PAINT. The pre-TUI phase emits nothing but
 * private-mode sets and terminal queries; a mounted TUI puts characters on the
 * grid. So readiness is: the guest has drawn its interface while the mode that
 * says how it wants input encoded is on.
 *
 * Evidence rather than proof, like the mode it refines — an agent that paints a
 * loading spinner before attaching its reader would still be believed, and the
 * gate's bound is what covers being wrong.
 */
export class GuestReadiness {
  private state: ScanState = "text";
  /** Parameter bytes of the CSI sequence in progress, so its final byte can be
   *  read together with what it applies to. */
  private csi = "";
  private ready = false;

  /**
   * Feed one output chunk plus what the mode tracker made of it, and learn
   * whether the guest's readiness CHANGED — `null` while it stands.
   *
   * The mode is asked for rather than parsed here so the answer comes from the
   * same latch the paste decision is taken from; this module only adds the half
   * that latch cannot see.
   *
   * `on` is the state at the END of the chunk, and {@link scan} credits only
   * the paint that falls after the last write of that mode — so a mount and its
   * first frame arriving in one read answer for themselves, while pre-TUI paint
   * ahead of the first `?2004h` still does not.
   */
  observe(chunk: string, mode: { on: boolean; changed: boolean }): ReadinessVerdict {
    // Scanned even where the answer is discarded: the parser state crosses
    // chunk boundaries, and a chunk skipped here would leave a split sequence
    // resolving against bytes from the wrong side of it.
    const painted = this.scan(chunk);
    // A guest that turned the mode off is between interfaces, and whatever it
    // painted belonged to the one that is gone.
    if (!mode.on) return this.settle(false);
    // A chunk that MOVED the mode retires whatever the previous interface
    // earned: only paint following the move speaks for the one now mounted.
    return this.settle(mode.changed ? painted : this.ready || painted);
  }

  /** Only an EDGE is reported: the caller latches, so restating readiness on
   *  every painted chunk would be noise it has to filter anyway. */
  private settle(ready: boolean): ReadinessVerdict {
    if (ready === this.ready) return null;
    this.ready = ready;
    return ready ? "ready" : "lost";
  }

  /**
   * Did this chunk put anything on the grid while the mode held the state the
   * chunk ends in?
   *
   * Position, not merely presence. A PTY coalesces a TUI's mount and its first
   * frame into one read whenever the bridge is busy, and such a guest then
   * waits for input — so a chunk answered with "ambiguous" is answered with
   * "never", not with "one chunk later". Paint after the last write of
   * {@link BRACKETED_PASTE} is paint under that write's state, which lets the
   * chunk answer for itself while pre-TUI paint ahead of the first
   * announcement still cannot.
   *
   * A state machine rather than a regex because a PTY splits wherever it likes,
   * and a startup burst is where it splits most: `ESC [ ?2004h ESC [ ?203` /
   * `1h` would otherwise read as the printable text `1h` and call a guest that
   * has drawn nothing ready. Only the STATE and the parameter run cross the
   * boundary, so a long OSC title cannot grow an unbounded carry.
   */
  private scan(chunk: string): boolean {
    let state = this.state;
    let csi = this.csi;
    let painted = false;
    for (let i = 0; i < chunk.length; i++) {
      const c = chunk[i]!;
      switch (state) {
        case "text": {
          if (c === "\x1b") { state = "esc"; break; }
          // Answered a RUN at a time, not a byte: text carries no parser state,
          // so the stretch up to the next escape either holds a glyph or does
          // not, and once one is found the rest of the run says nothing new.
          // This loop runs on every chunk for the life of the terminal — the
          // mode can retire a paint at any point, so it cannot stop at the first
          // one — and walking it byte by byte would put the full size of every
          // frame a TUI draws on the PTY's own path.
          const next = chunk.indexOf("\x1b", i);
          const end = next === -1 ? chunk.length : next;
          if (!painted) {
            for (let j = i; j < end; j++) {
              const code = chunk.charCodeAt(j);
              // C0 and DEL move the cursor or ring a bell; neither is a glyph.
              if (code >= 0x20 && code !== 0x7f) { painted = true; break; }
            }
          }
          i = end - 1;
          break;
        }
        case "esc":
          if (c === "\x1b") break;
          if (c === "[") { state = "csi"; csi = ""; break; }
          state = c === "]" ? "osc" : "text";
          break;
        case "csi":
          // Parameter and intermediate bytes run below 0x40; the first byte at
          // or above it ends the sequence.
          if (c >= "@" && c <= "~") {
            state = "text";
            if ((c === "h" || c === "l") && setsBracketedPaste(csi)) painted = false;
            break;
          }
          if (csi.length < MAX_CSI_PARAMS) csi += c;
          break;
        case "osc":
          if (c === "\x07") state = "text";
          else if (c === "\x1b") state = "oscEsc";
          break;
        case "oscEsc":
          state = c === "\\" ? "text" : "osc";
          break;
      }
    }
    this.state = state;
    this.csi = csi;
    return painted;
  }
}

/** Longest parameter run kept while a CSI sequence is open — generous for the
 *  real thing (`?1000;1002;1006;2004`), and a cap at all because a sequence
 *  whose terminator never arrives would otherwise grow without bound. */
const MAX_CSI_PARAMS = 64;

/** Whether a CSI parameter run sets or resets {@link BRACKETED_PASTE} — DEC
 *  private (`?`-led), possibly among other modes in one sequence. */
function setsBracketedPaste(params: string): boolean {
  if (params[0] !== "?") return false;
  for (const param of params.slice(1).split(";")) {
    if (param !== "" && Number(param) === BRACKETED_PASTE) return true;
  }
  return false;
}

/** A change in what the guest's output says about its reader. `null` is "no
 *  change", which is what almost every chunk is. */
type ReadinessVerdict = "ready" | "lost" | null;

/** Where the paint scanner is in the guest's byte stream. */
type ScanState = "text" | "esc" | "csi" | "osc" | "oscEsc";

/**
 * Holds an agent's submits until its TUI is reading.
 *
 * A PTY write lands in a buffer whether or not the guest is reading, and a guest
 * that is not reading gets the whole buffer in ONE read once it starts — the
 * line and its submitting CR together, which is the case `SUBMIT_CR_GAP_MS`
 * cannot cover: that gap is on the WRITER's side and produces no boundary in a
 * read the guest has not taken yet. The line is typed into the composer and
 * never sent, and two cards written seconds apart arrive welded onto one line.
 *
 * The window that matters is the agent's own startup — a session is started and
 * a queued session-bus card, a launch prompt, or a supervisor reply drains into it
 * a moment later, long before the TUI has attached its reader. `initialPromptArgv`
 * exists because argv never races this; everything arriving afterwards has to
 * wait for the guest instead.
 *
 * Readiness is decided by {@link GuestReadiness}, which is evidence rather than
 * proof — hence the bound.
 */
export class SubmitGate {
  private readonly ready = new Set<string>();
  private readonly waiters = new Map<string, ((reason: ReleaseReason) => void)[]>();
  private readonly chains = new Map<string, Promise<void>>();
  /** How many guests this id has had. Captured when a submit is ASKED FOR and
   *  compared when it is about to wait, which is a microtask later: without it a
   *  reset landing in that window releases nothing, because the waiter it would
   *  release does not exist yet, and the submit then waits out the full bound on
   *  a guest that is already gone. Never deleted -- an id whose count went back
   *  to zero would match a submit captured under the first guest. */
  private readonly guests = new Map<string, number>();
  /** Ids whose guest has been reading at least once, so a later wait is an
   *  interface swap and takes {@link SUBMIT_REARM_TIMEOUT_MS}. */
  private readonly rearming = new Set<string>();
  /** Guests that may open on a prompt only the user may answer and have not
   *  yet been seen reading past it: `pending` until a settled screen decides,
   *  `prompt` while one is showing. Absent once the composer has been seen,
   *  or a guest that never reads has gone a cold bound with no prompt up, and
   *  for good: agent output later in the session can quote the same words. */
  private readonly startup = new Map<string, "pending" | "prompt">();
  /** When this id's startup prompt last went away, i.e. was answered. */
  private readonly answered = new Map<string, number>();
  private readonly startupDeadlines = new Map<string, ReturnType<typeof setTimeout>>();

  constructor(
    private readonly timeoutMs: number = SUBMIT_READY_TIMEOUT_MS,
    private readonly rearmMs: number = SUBMIT_REARM_TIMEOUT_MS,
  ) {}

  /** The guest announced an input mode. Idempotent — the caller sees every
   *  output chunk and cannot cheaply know which one first carried the mode. */
  markReady(terminalId: string): void {
    if (this.ready.has(terminalId)) return;
    this.ready.add(terminalId);
    this.rearming.add(terminalId);
    // A startup prompt enables the mode and paints like a composer, so for a
    // guest that may show one, readiness alone is not enough to let go.
    if (!this.startup.has(terminalId)) this.release(terminalId, "guest ready");
  }

  /**
   * This guest may open on a prompt only the user may answer
   * (`AgentSpec.startupPrompts`). Its submits now also wait for
   * {@link startupScreen} to report a clear screen while the guest is reading.
   */
  holdForStartup(terminalId: string): void {
    this.startup.set(terminalId, "pending");
    this.armStartupDeadline(terminalId);
  }

  /**
   * A guest that never announces an input mode (Cursor's dialog, a CLI on a
   * plain line editor) can never be seen reading past its startup. After the
   * same bound a cold wait takes, a screen with no prompt on it is taken as
   * past it, so the screen stops being read for the rest of the run.
   */
  private armStartupDeadline(terminalId: string): void {
    clearTimeout(this.startupDeadlines.get(terminalId));
    const timer = setTimeout(() => {
      this.startupDeadlines.delete(terminalId);
      if (this.startup.get(terminalId) === "pending" && !this.ready.has(terminalId)) this.endStartup(terminalId);
    }, this.timeoutMs);
    timer.unref?.();
    this.startupDeadlines.set(terminalId, timer);
  }

  private endStartup(terminalId: string): void {
    this.startup.delete(terminalId);
    clearTimeout(this.startupDeadlines.get(terminalId));
    this.startupDeadlines.delete(terminalId);
    if (this.ready.has(terminalId)) this.release(terminalId, "guest ready");
  }

  /** Whether {@link startupScreen} still has a question to answer. */
  awaitingStartup(terminalId: string): boolean {
    return this.startup.has(terminalId);
  }

  /** Whether a startup prompt only the user may answer is on screen now, so a
   *  key the user sends answers it rather than reaching the composer. */
  startupPromptShowing(terminalId: string): boolean {
    return this.startup.get(terminalId) === "prompt";
  }

  /**
   * What a settled screen showed. A prompt on screen holds every submit, past
   * the readiness bound, because the bound's guess that nobody will announce
   * anything is now known to be wrong, and what it would release into picks
   * the highlighted option. A clear screen on a reading guest ends the hold.
   */
  startupScreen(terminalId: string, promptShowing: boolean): void {
    const state = this.startup.get(terminalId);
    if (state === undefined) return;
    if (promptShowing) {
      if (state !== "prompt") log.info({ terminalId }, "submit gate: holding submits behind a startup prompt the user must answer");
      this.startup.set(terminalId, "prompt");
      return;
    }
    if (state === "prompt") this.answered.set(terminalId, Date.now());
    if (!this.ready.has(terminalId)) {
      this.startup.set(terminalId, "pending");
      if (state === "prompt") this.armStartupDeadline(terminalId);
      return;
    }
    this.endStartup(terminalId);
  }

  /**
   * The guest stopped looking like it is reading — same guest, different
   * interface.
   *
   * Deliberately not a `reset`: the process is the one the held submits were
   * asked for, so the wait counter must not move (moving it resolves waits that
   * should keep waiting) and nothing is released — the whole point is that the
   * next submit waits for the new interface rather than landing in the gap.
   */
  markUnready(terminalId: string): void {
    this.ready.delete(terminalId);
  }

  /**
   * A fresh guest is about to occupy this id, or the old one is gone.
   *
   * Held submits are RELEASED rather than dropped: whether they still go
   * anywhere is the caller's decision (it holds the session identity), and a
   * waiter left holding the chain would strand every later submit to a same-id
   * respawn behind a promise nothing can ever resolve.
   */
  reset(terminalId: string): void {
    this.ready.delete(terminalId);
    this.startup.delete(terminalId);
    this.answered.delete(terminalId);
    clearTimeout(this.startupDeadlines.get(terminalId));
    this.startupDeadlines.delete(terminalId);
    // A new process cold-starts, whatever the last one managed.
    this.rearming.delete(terminalId);
    this.guests.set(terminalId, this.guest(terminalId) + 1);
    this.release(terminalId, "guest reset");
  }

  /** Run `send` once the guest is reading, keeping this terminal's submits in
   *  the order they were asked for.
   *
   *  `sha` is the caller's join key for the line (`line-key.ts`), carried only
   *  so the reason this gate released joins the same log walk as the queue and
   *  the PTY write. Absent where the caller has none to give. */
  run(terminalId: string, send: () => void, sha?: string): void {
    // Synchronous once the guest has announced itself and nothing is held: the
    // steady-state path — a supervisor reply, the `continue` nudge, a bus card into
    // a live agent — must not grow a scheduling hop, and a submit that jumped
    // ahead of one still waiting would reorder the two.
    if (this.reading(terminalId) && !this.chains.has(terminalId)) {
      send();
      return;
    }
    const guest = this.guest(terminalId);
    const prior = this.chains.get(terminalId) ?? Promise.resolve();
    // The catch matches `PtySubmitQueue.chain`'s and is load-bearing for the
    // same reason: a rejected tail would stall every later submit on this
    // terminal for the life of the session.
    const next = prior.then(() => this.whenReady(terminalId, guest, sha)).then(send).catch(() => {});
    this.chains.set(terminalId, next);
    void next.then(() => {
      if (this.chains.get(terminalId) === next) this.chains.delete(terminalId);
    });
  }

  private guest(terminalId: string): number {
    return this.guests.get(terminalId) ?? 0;
  }

  private reading(terminalId: string): boolean {
    return this.ready.has(terminalId) && !this.startup.has(terminalId);
  }

  private whenReady(terminalId: string, guest: number, sha?: string): Promise<void> {
    if (this.reading(terminalId) || this.guest(terminalId) !== guest) return Promise.resolve();
    const waitedFrom = Date.now();
    return new Promise<void>((resolve) => {
      let done = false;
      // WHICH of the three ends the wait is the whole diagnostic value here.
      // `timeout` is the one the gate exists to avoid: the line is going into a
      // TUI that has announced nothing, which is what welds a prompt to its CR.
      const finish = (reason: ReleaseReason | "timeout"): void => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        log.debug({ terminalId, ...(sha ? { sha } : {}), reason, waitedMs: Date.now() - waitedFrom }, "submit gate: wait ended");
        resolve();
      };
      const bound = this.rearming.has(terminalId) ? this.rearmMs : this.timeoutMs;
      // The bound restarts rather than expiring while a startup prompt is up,
      // since only the user's answer may end that wait, and while a reading
      // guest's screen is still being judged, which `StartupScreenCheck`
      // settles within its window.
      const expire = (): void => {
        const state = this.startup.get(terminalId);
        let wait = state === "prompt" || (state === "pending" && this.ready.has(terminalId)) ? bound : 0;
        // An answer is followed by the guest swapping its composer in. A bound
        // that started before the answer must not send into that gap.
        const answeredAt = this.answered.get(terminalId);
        if (wait === 0 && answeredAt !== undefined) wait = answeredAt + bound - Date.now();
        if (wait > 0) {
          timer = setTimeout(expire, wait);
          timer.unref?.();
          return;
        }
        if (state === "pending") this.endStartup(terminalId);
        finish("timeout");
      };
      let timer = setTimeout(expire, bound);
      // A bounded wait must not be a reason to stay alive: a bridge whose last
      // outstanding work is a submit into a guest that never announces should
      // still exit when everything else is done.
      timer.unref?.();
      const list = this.waiters.get(terminalId);
      if (list) list.push(finish);
      else this.waiters.set(terminalId, [finish]);
    });
  }

  private release(terminalId: string, reason: ReleaseReason): void {
    const list = this.waiters.get(terminalId);
    if (!list) return;
    this.waiters.delete(terminalId);
    for (const resolve of list) resolve(reason);
  }
}

/**
 * How long a guest's output must pause before its screen is read for a
 * startup prompt.
 *
 * A dialog's frame can reach the PTY in more than one read, and a screen read
 * between them would find its border and miss its question. Once drawn it
 * stays on the grid, so waiting out the burst is enough.
 */
export const STARTUP_SCREEN_SETTLE_MS = 250;

/** The longest a read is put off by output that never pauses, such as a
 *  spinner, so a guest that animates through startup is still decided. */
const STARTUP_SCREEN_MAX_DEFER_MS = 1_000;

/**
 * How long a screen must stay clear of every startup prompt to count as
 * having none.
 *
 * Codex 0.163 paints its composer, bracketed paste on, and opens the trust
 * dialog over it about 600ms later (measured on an idle machine), so the first
 * clear screen of a reading guest is not yet an answer. An answered prompt
 * waits the same window, because Codex 0.164 can chain its update prompt, the
 * trust dialog and the hooks review (`run_ratatui_app` in codex-rs/tui), and
 * the composer shows between them.
 */
export const STARTUP_SCREEN_CLEAR_MS = 2_000;

/**
 * Reads a guest's rendered screen for its declared startup prompts once its
 * output settles, and reports what it found to {@link SubmitGate.startupScreen}.
 */
export class StartupScreenCheck {
  private timer: ReturnType<typeof setTimeout> | undefined;
  private deferredSince: number | undefined;
  private clearSince: number | undefined;

  constructor(
    private readonly opts: {
      prompts: readonly string[];
      /** The visible rows, one string each. */
      read: () => string[];
      report: (promptShowing: boolean) => void;
      /** Whether the guest currently looks like it is reading; absent means it
       *  always does. */
      reading?: () => boolean;
      settleMs?: number;
      maxDeferMs?: number;
      clearMs?: number;
      now?: () => number;
    },
  ) {}

  /** The guest wrote something; read the screen once it has settled. */
  noteOutput(): void {
    const now = this.now();
    this.deferredSince ??= now;
    const settle = this.opts.settleMs ?? STARTUP_SCREEN_SETTLE_MS;
    const left = this.deferredSince + (this.opts.maxDeferMs ?? STARTUP_SCREEN_MAX_DEFER_MS) - now;
    this.schedule(Math.min(settle, left));
  }

  dispose(): void {
    if (this.timer) clearTimeout(this.timer);
    this.timer = undefined;
  }

  private check(): void {
    this.timer = undefined;
    this.deferredSince = undefined;
    const rows = this.opts.read();
    if (rows.some((row) => this.opts.prompts.some((prompt) => row.includes(prompt)))) {
      this.clearSince = undefined;
      this.opts.report(true);
      return;
    }
    // The window is measured on a guest that is reading. A blank pre-TUI screen
    // can outlast it on a slow cold start, and a window spent there would let
    // the composer Codex paints before its dialog disarm the check at once.
    if (!(this.opts.reading?.() ?? true)) {
      this.clearSince = undefined;
      return;
    }
    const now = this.now();
    this.clearSince ??= now;
    const left = this.clearSince + (this.opts.clearMs ?? STARTUP_SCREEN_CLEAR_MS) - now;
    // Output in the meantime replaces this timer with a sooner read, which
    // comes back here and keeps the same deadline.
    if (left > 0) this.schedule(left);
    else this.opts.report(false);
  }

  private schedule(delayMs: number): void {
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => this.check(), Math.max(0, delayMs));
    this.timer.unref?.();
  }

  private now(): number {
    return (this.opts.now ?? Date.now)();
  }
}
