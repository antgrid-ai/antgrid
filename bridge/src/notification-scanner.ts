export type NotificationKind = "osc9" | "osc777" | "title" | "status";

/** One OSC 7501 program-status report (spec rev 0.4), decoded. */
export interface ProgramStatus {
  state: "idle" | "working" | "done" | "blocked" | "error" | "clear";
  /** `blocked` only. */
  kind?: "permission" | "question" | "auth";
  app?: string;
  id?: string;
  /** The agent's own words, already base64-decoded. */
  msg?: string;
}

export interface NotificationEvent {
  kind: NotificationKind;
  title?: string;
  body?: string;
  status?: ProgramStatus;
}

// agy 1.4 spoke `waiting` and `failed` before it adopted the rev 0.4 names.
const STATE_ALIASES: Record<string, ProgramStatus["state"]> = {
  idle: "idle", working: "working", done: "done", blocked: "blocked", error: "error", clear: "clear",
  waiting: "blocked", failed: "error",
};
const BLOCKED_KINDS = new Set(["permission", "question", "auth"]);

/** Decodes the body after `7501;`; null for a query, an unknown state or anything malformed. */
export function parseProgramStatus(body: string): ProgramStatus | null {
  if (body.startsWith("?")) return null;
  const fields = new Map<string, string>();
  for (const pair of body.split(":")) {
    const eq = pair.indexOf("=");
    if (eq > 0) fields.set(pair.slice(0, eq).trim(), pair.slice(eq + 1).trim());
  }
  const state = STATE_ALIASES[fields.get("state") ?? ""];
  if (!state) return null;
  const out: ProgramStatus = { state };
  const kind = fields.get("kind");
  if (state === "blocked" && kind && BLOCKED_KINDS.has(kind)) out.kind = kind as ProgramStatus["kind"];
  const app = fields.get("app");
  if (app && /^[A-Za-z0-9_.+-]{1,32}$/.test(app)) out.app = app;
  const id = fields.get("id");
  if (id) out.id = id;
  const msg = fields.get("msg");
  if (msg) {
    try {
      const text = Buffer.from(msg, "base64").toString("utf8").replace(/[\u0000-\u001f\u007f]/g, " ").trim();
      if (text) out.msg = text;
    } catch { /* A bad msg costs the text, never the state. */ }
  }
  return out;
}

const MAX_OSC_BYTES = 2048;
const BEL = 0x07;
const ESC = 0x1b;

type State = "ground" | "esc" | "osc" | "osc_esc" | "dcs" | "dcs_esc";

/**
 * Detects terminal desktop-notification signals in a PTY output stream.
 * Mirrors Ghostty's src/terminal/osc.zig rules (see the design doc):
 * OSC 9 with ConEmu numeric subcommands (9;4 progress, 9;9 set-CWD, …)
 * filtered; OSC 777 `notify` only; 2 KB cap; partial sequences buffered across
 * feed() calls. Bare BEL is handled by the authoritative VT's separate bell
 * event, never as a desktop notification.
 * Pure — `nowMs` is injected so tests are deterministic.
 */
export class TerminalNotificationScanner {
  private state: State = "ground";
  private oscBuf = "";
  private oscOverflow = false;

  feed(chunk: string, nowMs: number): NotificationEvent[] {
    const events: NotificationEvent[] = [];
    for (let i = 0; i < chunk.length; i++) {
      const c = chunk.charCodeAt(i);
      const ch = chunk[i];
      switch (this.state) {
        case "ground":
          // The authoritative VT owns bells; only OSC 9/777 raise notifications.
          if (c === ESC) this.state = "esc";
          break;
        case "esc":
          if (c === 0x5d /* ] */) { this.state = "osc"; this.oscBuf = ""; this.oscOverflow = false; }
          else if (c === 0x50 /* P */ || c === 0x5f /* _ */ || c === 0x5e /* ^ */ || c === 0x58 /* X */) this.state = "dcs";
          else this.state = "ground";
          break;
        case "osc":
          if (c === BEL) { this.finishOsc(events); this.state = "ground"; }
          else if (c === ESC) this.state = "osc_esc";
          else this.appendOsc(ch);
          break;
        case "osc_esc":
          if (c === 0x5c /* \ */) { this.finishOsc(events); this.state = "ground"; }
          else if (c === ESC) { /* stay, another ESC */ }
          else { this.oscBuf = ""; this.oscOverflow = false; this.state = "ground"; }
          break;
        case "dcs":
          if (c === ESC) this.state = "dcs_esc";
          break;
        case "dcs_esc":
          if (c === 0x5c /* \ */) this.state = "ground";
          else if (c === ESC) { /* stay */ }
          else this.state = "dcs";
          break;
      }
    }
    return events;
  }

  private appendOsc(ch: string): void {
    if (this.oscOverflow) return;
    if (this.oscBuf.length >= MAX_OSC_BYTES) { this.oscOverflow = true; return; }
    this.oscBuf += ch;
  }

  private finishOsc(events: NotificationEvent[]): void {
    const overflow = this.oscOverflow;
    const body = this.oscBuf;
    this.oscBuf = "";
    this.oscOverflow = false;
    if (overflow) return;
    const sep = body.indexOf(";");
    const prefix = sep === -1 ? body : body.slice(0, sep);
    const rest = sep === -1 ? "" : body.slice(sep + 1);
    if (prefix === "9") {
      if (rest.length === 0) return;            // empty → ignore
      if (/^\d+(;|$)/.test(rest)) return;       // ConEmu numeric subcommand (progress 9;4, set-CWD 9;9, …) → drop
      events.push({ kind: "osc9", body: rest });
    } else if (prefix === "777") {
      const parts = rest.split(";");
      if (parts[0] !== "notify") return;
      events.push({ kind: "osc777", title: parts[1] ?? "", body: parts.slice(2).join(";") });
    } else if (prefix === "7501") {
      const status = parseProgramStatus(rest);
      if (status) events.push({ kind: "status", status });
    } else if (prefix === "0" || prefix === "2") {
      // OSC 0 sets icon name + window title; OSC 2 sets window title. `rest` is
      // the title (embedded ';' kept). Empty = clear; emit it and let the
      // consumer ignore empties so a cleared title never overwrites a good name.
      events.push({ kind: "title", title: rest });
    }
    // other OSC numbers → ignore
  }
}
