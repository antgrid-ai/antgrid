import { createHash } from "node:crypto";
import type { StreamOpenKind } from "antgrid-wire";
import type { Channel } from "./message-bus";
import { BODY_REDACTED_MESSAGE_TYPES } from "./protocol";

/** Lifecycle observations have no socket direction. */
export type NetwatchDir = "tx" | "rx" | "event";

/**
 * Frame classification at the transport edge:
 *   - `frame`     — a native peer frame (app or session), plaintext under QUIC/TLS
 *   - `hello`     — the loopback hello/ready exchange
 *   - `control`   — a relay control JSON message (welcome / error / peer-*)
 *   - `json`      — a loopback frame: plain JSON, no seal, no frames, no streams
 *   - `drop`      — a frame that never left, or never reached dispatch
 */
export type NetwatchKind = "frame" | "hello" | "control" | "json" | "drop" | "lifecycle";

/** Which native stream carried a record: the `kind` of its open frame, so a new
 *  stream kind reaches netwatch without a second list to keep in step. */
export type NetwatchStreamKind = StreamOpenKind;

/** The session stream's own logical `streamId`, matching the app's
 *  `_kSessionStreamLabel` (`packages/antgrid_relay_client/lib/src/machine_session.dart`)
 *  bit for bit — a joined capture pairs on `frameId`, never on this field, but
 *  a display-only label still has to read the same on both ends. */
export const NETWATCH_SESSION_STREAM_LABEL = "0";

export interface NetwatchEvent {
  /** Monotonic counter of the process that RECORDED this — this bridge, or the
   *  app named by `origin`. Gaps across a capture mean events were evicted
   *  faster than the reader drained them. Never compare across origins. */
  seq: number;
  at: number;
  dir: NetwatchDir;
  kind: NetwatchKind;
  /** Keep native peer and loopback bytes out of central payload accounting. */
  transport: "relay" | "local" | "iroh";
  /**
   * The loopback socket's own JSON label (`control`/`preview`) — the loopback
   * wire was left unchanged when native traffic moved to per-kind QUIC streams,
   * so it still carries this label. A native record has no channel left to
   * name, and its sources all write `"control"`; `streamKind` is what
   * distinguishes native streams.
   */
  channel?: Channel;
  /** Which native stream a record rode. Optional because a connection- or
   *  admission-level event (`peer:endpoint-state`, `peer:admissions`) names no
   *  single stream. Never part of the `joinCaptures` key: the app's capture
   *  has no such field, and a key only one end can fill would pair nothing. */
  streamKind?: NetwatchStreamKind;
  /**
   * A per-connection stream label, not a QUIC stream id — display only, never
   * joined on. Both ends must agree on the LABEL for a given stream kind, or
   * the capture reads as if bridge and app never touched the same stream:
   * `NETWATCH_SESSION_STREAM_LABEL` (`"0"`) for the session stream, the
   * `projectId` for a project stream (the app's `MachineSession.streamId`,
   * `machine_session.dart`), the terminal open frame's own `requestId` for a
   * terminal stream, the tunnel-tcp open frame's own `connId` for a
   * tunnel stream, and the upload open frame's own `requestId` for an upload
   * stream — both ends write it for every stream kind.
   */
  streamId?: string;
  /** Plaintext message type, once the pipeline knows it. Never a payload. */
  msgType?: string;
  bytes?: number;
  frameId?: string;
  /** Why a frame never left, or never reached dispatch. `kind: "drop"` only. */
  reason?: string;
  /** Flat extras — relay error codes, peer ids, fragment counters. */
  detail?: Record<string, string | number | boolean>;
  /**
   * The frame's own plaintext, present only while body capture is armed. It is
   * truncated at the RECORD site (`captureBody`), never at render: the cap is
   * there to bound what the ring HOLDS, and a full body admitted now is memory
   * no later formatting decision can give back.
   */
  body?: string;
  /**
   * Which endpoint saw this. Absent means this bridge saw it — the overwhelming
   * majority, and stamping every locally recorded frame would cost a field per
   * event to say the one thing a reader can already assume. Only an event
   * shipped in by a remote app carries it (`ingestRemote`).
   */
  origin?: "app";
}

/**
 * The cross-endpoint join key.
 *
 * QUIC/TLS is the confidentiality layer for a native peer frame, so the
 * payload the relay-era nonce used to key off of no longer exists — every
 * frame is hashed instead. The relay forwards a loopback/relay payload
 * byte-for-byte, so the same hash is already a unique id for this exact frame
 * that BOTH endpoints can compute — with no wire change, no header space, and
 * no key material. This is what closes the gap `AgentTransport.droppedFrames`
 * documents: "the route header carries no message id — so a listener learns
 * that something in flight died, never which one."
 *
 * More than one occurrence can legitimately share an id (a ping and a pong
 * are byte-identical every time they recur) — `joinCaptures`
 * (`cli/netwatch.ts`) pairs occurrences in order rather than assuming the id
 * is unique.
 */
export function frameIdFor(payload: Uint8Array): string {
  return createHash("sha256").update(payload).digest("hex").slice(0, 24);
}

/**
 * Sized for loopback rather than for the relay. A desktop's terminal output all
 * crosses the loopback socket, so a scrolling build evicts a few-thousand-event
 * ring within seconds — and what it evicts is the minute BEFORE the failure,
 * which is the part anyone attaching a watcher came to read.
 */
const DEFAULT_CAPACITY = 16384;

/**
 * Per-machine override, because the right window is a property of the workload:
 * a chatty repo can outrun any default, and a capture whose history ends before
 * the bug does answers nothing. Anything unparseable, fractional, zero or
 * negative falls back rather than being honoured — the capacity is the modulus
 * of every ring index, so a bad one does not fail loudly, it produces a ring
 * that silently records nothing.
 *
 * The ceiling is the one bad value that WOULD fail loudly, and in the worst
 * possible place: `new Array(n)` throws RangeError past 2^32-1, the ring is
 * built at module scope, and this module is imported by the relay client, the
 * loopback listener, the control listener and the host server — so a fat-fingered
 * env var would take the whole bridge down at import with an error that names an
 * array length rather than the variable. An observer must never be why the
 * machine will not start.
 */
const MAX_CAPACITY = 1_048_576;

function resolveCapacity(raw: string | undefined): number {
  if (raw === undefined) return DEFAULT_CAPACITY;
  const n = Number(raw);
  if (!Number.isInteger(n) || n <= 0) return DEFAULT_CAPACITY;
  return Math.min(n, MAX_CAPACITY);
}

/** Bodies are the one thing the ring would hold that is payload, so they are
 *  capped hard — a single terminal-output frame can carry a whole screen of
 *  build log, and the ring keeps thousands of them. */
export const NETWATCH_BODY_MAX_CHARS = 4096;

let bodyCaptureEnabled = false;
let bodyCaptureTimer: (ReturnType<typeof setTimeout> & { unref?: () => void }) | null = null;

/**
 * Arm or disarm body capture for at most `ttlMs`.
 *
 * Metadata is always recorded; bodies never are unless someone explicitly asked
 * for them, so a capture nobody is reading costs a message type and a byte count
 * and nothing the user typed. The TTL is a dead man's switch rather than a
 * policy: the only thing that ever disarms is the watcher that armed it, and a
 * watcher killed with SIGKILL sends no disarm — without the lapse, one
 * `antgrid watch` would leave the host recording payloads for the rest of its
 * life with nothing on the machine able to turn it off. Re-arming restarts the
 * window; a disarm is idempotent.
 */
export function armBodyCapture(enabled: boolean, ttlMs: number): void {
  if (bodyCaptureTimer) clearTimeout(bodyCaptureTimer);
  bodyCaptureTimer = null;
  // An arm with no expiry is the one request this refuses, for the reason above.
  if (!enabled || !Number.isFinite(ttlMs) || ttlMs <= 0) {
    bodyCaptureEnabled = false;
    return;
  }
  bodyCaptureEnabled = true;
  bodyCaptureTimer = setTimeout(() => {
    bodyCaptureEnabled = false;
    bodyCaptureTimer = null;
  }, ttlMs) as ReturnType<typeof setTimeout> & { unref?: () => void };
  // An observer must never be the reason the bridge outlives its work.
  bodyCaptureTimer.unref?.();
}

export function isBodyCaptureArmed(): boolean {
  return bodyCaptureEnabled;
}

let remoteIngestEnabled = false;
let remoteIngestTimer: (ReturnType<typeof setTimeout> & { unref?: () => void }) | null = null;

/**
 * Arm or disarm acceptance of a peer's `netwatch:events` for at most `ttlMs`.
 *
 * An unarmed bridge must ignore the batch rather than ring it. Account trust is
 * all it takes to reach `dispatchControlPlane`, and that path runs BEFORE
 * `bus.dispatchInbound` — the only place the machine's remote-access switch is
 * consulted for a relay frame — so without this an app the operator never armed,
 * on a machine with remote access off, can evict the whole ring the operator
 * attached to read and put peer-chosen rows in front of them as ground truth.
 * The arm is set by the same `netwatch:remote` verb that tells the app to start,
 * so the window this opens is exactly the one a watcher asked for.
 *
 * Same dead man's switch as `armBodyCapture`, for the same reason: a watcher
 * killed with SIGKILL sends no disarm.
 */
export function armRemoteIngest(enabled: boolean, ttlMs: number): void {
  if (remoteIngestTimer) clearTimeout(remoteIngestTimer);
  remoteIngestTimer = null;
  if (!enabled || !Number.isFinite(ttlMs) || ttlMs <= 0) {
    remoteIngestEnabled = false;
    return;
  }
  remoteIngestEnabled = true;
  remoteIngestTimer = setTimeout(() => {
    remoteIngestEnabled = false;
    remoteIngestTimer = null;
  }, ttlMs) as ReturnType<typeof setTimeout> & { unref?: () => void };
  remoteIngestTimer.unref?.();
}

export function isRemoteIngestArmed(): boolean {
  return remoteIngestEnabled;
}

function truncationMarker(dropped: number): string {
  return `…[+${dropped} chars]`;
}

export const BODY_REDACTED_MARKER = "[redacted]";

/**
 * The body a tap should record for this wire text, or `undefined` while
 * disarmed — the caller passes the answer straight into the event, so the
 * disarmed one has to be the absent field rather than an empty string.
 *
 * `msgType` is the type the frame CLAIMS, which need not have parsed — the
 * `unparseable` drop path passes the raw string for exactly that reason. A
 * sender that lies about its type can only over-redact its own frame, so
 * trusting the claim here costs nothing and covers the malformed credential
 * frame that the parsed-only reading would have leaked. A secret-bearing type
 * (BODY_REDACTED_MESSAGE_TYPES) yields the marker rather than `undefined`, so
 * the capture says the payload was withheld instead of reading like a frame
 * recorded before the arm.
 *
 * The hole this leaves is a credential type NEITHER half knows by name, which
 * is why the list has to grow in the same commit as any new secret field rather
 * than after the first report.
 *
 * The marker is counted INSIDE the cap, not appended past it: the cap is what
 * bounds the ring's memory, so a body that announces its own truncation by
 * growing past the ceiling has defeated the thing it reports. Reserving against
 * the untruncated length can only over-reserve — the number finally printed is
 * smaller, so never longer — which is what keeps the count exact.
 */
export function captureBody(text: string, msgType?: string): string | undefined {
  if (!bodyCaptureEnabled) return undefined;
  if (msgType !== undefined && BODY_REDACTED_MESSAGE_TYPES.has(msgType)) return BODY_REDACTED_MARKER;
  // Generic RPC envelopes can contain saved prompts, memory or the user's custom
  // instructions in both directions. An answer names no method: a string
  // `revision` is what marks one that carries custom instructions.
  if (/"(?:prompt|memory_type|memory[.:][^"]*|scheduler[.:][^"]*|custom-?[iI]nstructions[.:][^"]*)"\s*[:},]|"revision"\s*:\s*"/.test(text)) {
    return BODY_REDACTED_MARKER;
  }
  if (text.length <= NETWATCH_BODY_MAX_CHARS) return text;
  const keep = NETWATCH_BODY_MAX_CHARS - truncationMarker(text.length).length;
  return text.slice(0, keep) + truncationMarker(text.length - keep);
}

export type NetwatchSubscriber = (event: NetwatchEvent) => void;

/**
 * Bounded in-memory record of every frame crossing a transport this machine
 * owns — the relay socket, and the loopback socket the desktop app rides.
 *
 * Always recording, deliberately: the failure worth reading has already
 * happened by the time anyone attaches a watcher, so a buffer that only fills
 * once asked is a buffer that is empty exactly when it matters. The cost is one
 * small object and a 24-char hex slice per frame, against an AES-GCM seal and a
 * JSON.stringify already on that path.
 */
export class Netwatch {
  private readonly ring: (NetwatchEvent | undefined)[];
  private write = 0;
  private count = 0;
  private seq = 0;
  /** Everything the ring took in, local and remote. `seq` counts only what this
   *  process recorded, so it cannot answer what the ring dropped. */
  private admitted = 0;
  private readonly subscribers = new Set<NetwatchSubscriber>();

  constructor(
    private readonly capacity: number = resolveCapacity(process.env.ANTGRID_NETWATCH_CAPACITY),
  ) {
    this.ring = new Array<NetwatchEvent | undefined>(capacity);
  }

  record(event: Omit<NetwatchEvent, "seq" | "at"> & { at?: number }): void {
    this.push({ ...event, seq: ++this.seq, at: event.at ?? Date.now() });
  }

  /**
   * Admit a batch a remote app captured on ITS side of the same socket.
   *
   * Two things are preserved verbatim and must stay that way: the app's own
   * `seq` (renumbering it destroys the only signal that the app's uploader hit
   * its budget) and the field set, which is passed through rather than rebuilt —
   * a newer app may record a field this bridge has no name for, and dropping it
   * would defeat the whole point of reading what THAT endpoint saw. Only the
   * shape is policed, never the vocabulary.
   *
   * `skewMs` shifts each `at` onto this machine's clock. Two devices' wall
   * clocks differ by seconds routinely, which is enough to make an app-tx land
   * "after" the bridge-rx it caused and turn every latency in a join into
   * fiction. The estimate ignores one-way relay latency — small next to the skew
   * it corrects, and it biases every event the same way, so deltas BETWEEN
   * app-side events stay exact.
   */
  ingestRemote(events: readonly unknown[], skewMs = 0): number {
    let admitted = 0;
    // The batch is peer-supplied and its declared bound is not enforced
    // anywhere: the inbound path is `parseMessageFast`, which checks the
    // `type` and returns — the Zod `.max()` on the schema never runs. Taking
    // only the tail costs nothing in fidelity (anything before it would be
    // evicted by the events behind it in this very loop) and keeps one
    // oversized batch from churning the whole ring through every subscriber.
    const start = Math.max(0, events.length - this.capacity);
    // Skipped entries still count as admitted: `evicted` is the reader's
    // blind-spot number, and a ring that took a shortcut must not report a
    // smaller blind spot than it actually has.
    this.admitted += start;
    for (let i = start; i < events.length; i++) {
      const raw = events[i];
      if (typeof raw !== "object" || raw === null) continue;
      const e = raw as Record<string, unknown>;
      const dir = e.dir;
      const kind = e.kind;
      const at = e.at;
      // `typeof NaN === "number"`, and a NaN `at` is not a bad row but a bad
      // CAPTURE: it renders as NaN:NaN:NaN, collapses `joinCaptures`' overlap
      // window to nothing, and the join then reports that the two halves share
      // no window — a tool that lies rather than one that is missing a row.
      if ((dir !== "tx" && dir !== "rx" && !(dir === "event" && kind === "lifecycle")) || typeof kind !== "string" || !Number.isFinite(at)) continue;
      // The field set is otherwise passed through verbatim (see above), with
      // `body` the one exception: the app's own event has no such field, so a
      // body here was not captured on the app's side of the socket — it is a
      // payload the peer chose to put in the operator's ring, past the local
      // `--bodies` gate that is the only thing they armed.
      const { body: _peerBody, ...rest } = e as Record<string, unknown> & { body?: unknown };
      this.push({
        ...(rest as unknown as NetwatchEvent),
        seq: typeof e.seq === "number" ? e.seq : 0,
        at: (at as number) + skewMs,
        dir,
        origin: "app",
      });
      admitted++;
    }
    return admitted;
  }

  private push(full: NetwatchEvent): void {
    this.admitted++;
    this.ring[this.write] = full;
    this.write = (this.write + 1) % this.capacity;
    if (this.count < this.capacity) this.count++;
    for (const fn of this.subscribers) {
      try {
        fn(full);
      } catch {
        // A watcher is an observer. It must never be able to fail a send.
      }
    }
  }

  /** Events currently in the ring — the ceiling on what a replay can return. */
  get buffered(): number {
    return this.count;
  }

  /** Buffered events, oldest first. */
  snapshot(limit = this.capacity): NetwatchEvent[] {
    const take = Math.min(limit, this.count);
    const out: NetwatchEvent[] = [];
    const start = (this.write - take + this.capacity * 2) % this.capacity;
    for (let i = 0; i < take; i++) {
      const e = this.ring[(start + i) % this.capacity];
      if (e) out.push(e);
    }
    return out;
  }

  subscribe(fn: NetwatchSubscriber): () => void {
    this.subscribers.add(fn);
    return () => {
      this.subscribers.delete(fn);
    };
  }

  /** Events admitted, then evicted by the ring — a reader's blind spot. */
  get evicted(): number {
    return this.admitted - this.count;
  }

  get recorded(): number {
    return this.seq;
  }
}

/**
 * Process-global because HostServer owns one NativeHostConnection for the
 * machine and project cores attach host-owned native streams to it. Threading a
 * recorder through every construction site would buy nothing and be missed by
 * the next one. */
export const netwatch = new Netwatch();

/**
 * Test seam — the suite shares one module cache across every spec file, so an
 * arm left standing by one file would decide whether the next one's events carry
 * bodies, and the suite would pass or fail on file order.
 */
export function __resetNetwatchForTest(): void {
  armBodyCapture(false, 0);
  armRemoteIngest(false, 0);
  const w = netwatch as unknown as {
    ring: (NetwatchEvent | undefined)[];
    write: number;
    count: number;
    seq: number;
    admitted: number;
    subscribers: Set<NetwatchSubscriber>;
  };
  w.ring.fill(undefined);
  w.write = 0;
  w.count = 0;
  w.seq = 0;
  w.admitted = 0;
  w.subscribers.clear();
}
