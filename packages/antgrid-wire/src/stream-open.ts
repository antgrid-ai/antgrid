import { z } from "zod/v4";

// The first record on every native peer stream, the session stream included.
// The app writes it in the same call as `openBi` because a Dart stream is
// invisible to the peer until its first write; the bridge reads and validates
// it under a deadline before the stream reaches its dispatch table.

/** Largest single `AbMessage` JSON the bridge writes on any stream: one
 *  message is one record, so this is the sender's hard ceiling. */
export const MAX_TRANSFER_BYTES = 33_554_432;

// iroh 1.0's QUIC transport defaults, RECORDED here rather than set: neither
// binding (`@number0/iroh` on the bridge, `iroh_quic` on the app) exposes a
// transport-config setter, so both sides simply run what iroh applies. The
// negotiated idle timeout is the minimum of both sides' values. Mirror by
// hand as `kPeerQuicKeepAliveInterval`/`kPeerQuicMaxIdleTimeout`
// (`packages/antgrid_relay_client/lib/src/models/stream_open.dart`), pinned by
// `peer-transport-vectors.json`'s `quic` block.
export const PEER_QUIC_KEEP_ALIVE_INTERVAL_MS = 5_000;
export const PEER_QUIC_MAX_IDLE_TIMEOUT_MS = 30_000;

/** Wire cap on a serialized open frame, checked before Zod ever runs — a
 *  `{kind, projectId, ...}` record needs a few hundred bytes at most, so this
 *  is generous headroom against a hostile or corrupt peer forcing an
 *  oversized parse. */
export const STREAM_OPEN_MAX_BYTES = 4096;

/** Per-id length bound. Real ids are 16-char hex project ids, checkout names
 *  and UUIDs; at 200 UTF-16 units even a terminal frame whose three ids are
 *  entirely JSON-escaped stays under STREAM_OPEN_MAX_BYTES, so a valid open
 *  can never be refused for size. */
export const STREAM_OPEN_MAX_ID_LENGTH = 200;

const StreamId = z.string().min(1).max(STREAM_OPEN_MAX_ID_LENGTH);

// The first stream on a connection must declare this kind; every machine
// control-plane `AbMessage` rides it. It is part of the union so a dispatch
// table keyed by `kind` has one shape to switch on, not a special case
// beside it.
export const SessionStreamOpen = z.strictObject({
  kind: z.literal("session"),
});

// No `checkoutId`: a project stream is per PROJECT, and checkout routing
// stays per message on it.
export const ProjectStreamOpen = z.strictObject({
  kind: z.literal("project"),
  projectId: StreamId,
});

// `requestId` is what a terminal stream binds by BEFORE the bridge has minted
// an `attachmentId` — `terminal:subscribe`'s reply and any `UPGRADE_REQUIRED`
// refusal both carry only `requestId`. `checkoutId` is optional for the same
// reason it is on `terminal:subscribe`: absent means the main checkout.
export const TerminalStreamOpen = z.strictObject({
  kind: z.literal("terminal"),
  projectId: StreamId,
  checkoutId: StreamId.optional(),
  requestId: StreamId,
});

// One stream per TCP connection the previewing device accepted on its local
// port, piped byte-for-byte to the same port on the bridge's loopback — HTTP,
// WebSocket and TLS alike, with no header ever parsed on either side.
// `connId` is minted by the app per accepted connection.
export const TunnelTcpStreamOpen = z.strictObject({
  kind: z.literal("tunnel-tcp"),
  projectId: StreamId,
  connId: StreamId,
});

export const STREAM_UPLOAD_MAX_FILE_NAME_LENGTH = 255;
export const STREAM_UPLOAD_MAX_MIME_TYPE_LENGTH = 127;

// One stream per file. `checkoutId` follows `TerminalStreamOpen`: absent means
// the main checkout. `size` is the DECLARED byte count — whether it exceeds
// the bridge's upload ceiling is a per-file result (TOO_LARGE), never a
// schema rejection, since only the bridge knows that limit.
export const UploadStreamOpen = z.strictObject({
  kind: z.literal("upload"),
  projectId: StreamId,
  checkoutId: StreamId.optional(),
  requestId: StreamId,
  fileName: z.string().min(1).max(STREAM_UPLOAD_MAX_FILE_NAME_LENGTH),
  size: z.number().int().nonnegative(),
  mimeType: z.string().min(1).max(STREAM_UPLOAD_MAX_MIME_TYPE_LENGTH).optional(),
});

// One stream per `request`: the app writes exactly one request record and the
// bridge answers with at most one response record, so a large answer never
// queues behind project-stream verbs. `requestId` must equal the request
// record's own `requestId`. No `checkoutId`: RPC methods are project-scoped.
// Every admission refusal is written before the request record is read, and a
// malformed request is refused INVALID without running, so a refused request
// never executed and the app may re-issue it once on the project stream. A
// bridge predating this kind refuses it INVALID "invalid stream open frame".
export const RpcStreamOpen = z.strictObject({
  kind: z.literal("rpc"),
  projectId: StreamId,
  requestId: StreamId,
});

export const StreamOpen = z.discriminatedUnion("kind", [
  SessionStreamOpen,
  ProjectStreamOpen,
  TerminalStreamOpen,
  TunnelTcpStreamOpen,
  UploadStreamOpen,
  RpcStreamOpen,
]);

export type SessionStreamOpen = z.infer<typeof SessionStreamOpen>;
export type ProjectStreamOpen = z.infer<typeof ProjectStreamOpen>;
export type TerminalStreamOpen = z.infer<typeof TerminalStreamOpen>;
export type TunnelTcpStreamOpen = z.infer<typeof TunnelTcpStreamOpen>;
export type UploadStreamOpen = z.infer<typeof UploadStreamOpen>;
export type RpcStreamOpen = z.infer<typeof RpcStreamOpen>;
export type StreamOpen = z.infer<typeof StreamOpen>;
export type StreamOpenKind = StreamOpen["kind"];

// Dart cannot read a QUIC reset code, so every refusal the app must act on is
// this in-band record followed by FIN; a reset code is bridge diagnostics only.
//   NOT_READY: the project core this stream would bind to has not finished
//     starting; the app should wait for the session-stream
//     ready notice and retry, not park the open. Also covers a project
//     stream itself opened before the project has a relay-registered core.
//   NOT_ALLOWED: remote access is off, the project is unknown or unsafe, or
//     the peer's project binding does not authorize this stream (a terminal,
//     tunnel, upload or rpc open with no open project stream for the same
//     projectId).
//   CAP_EXCEEDED: a per-peer cap below (terminals, tunnels, uploads or rpc) is
//     already at its limit.
//   INVALID: the open frame failed to parse or exceeded STREAM_OPEN_MAX_BYTES,
//     a scoped open repeats an id the peer already holds open ("duplicate
//     id"), or an rpc stream's one request record is not the request its open
//     named.
export const StreamRefusedCode = z.enum([
  "NOT_READY",
  "NOT_ALLOWED",
  "CAP_EXCEEDED",
  "INVALID",
]);
export type StreamRefusedCode = z.infer<typeof StreamRefusedCode>;

export const StreamRefused = z.strictObject({
  type: z.literal("stream:refused"),
  code: StreamRefusedCode,
  message: z.string(),
});
export type StreamRefused = z.infer<typeof StreamRefused>;

// Stream caps, mirrored by hand in stream_open.dart. Only the bridge can set
// the QUIC bidi limit (Dart has no setter), so the app holds semaphores at the
// per-peer caps. Their sum plus the session stream must stay under the QUIC
// limit: then an over-cap open is always an in-band CAP_EXCEEDED, never an
// `openBi` that stalls on QUIC flow control.
export const STREAM_MAX_BIDI_STREAMS_PER_CONNECTION = 256;
export const STREAM_MAX_PROJECTS_PER_PEER = 32;
export const STREAM_MAX_TERMINAL_ATTACHMENTS_PER_PEER = 64;
export const STREAM_MAX_TUNNEL_STREAMS_PER_PEER = 128;
export const STREAM_MAX_PENDING_OPENS_PER_PEER = 16;
// Sum invariant, restated here because a new per-peer cap has to keep it true:
// 32 + 64 + 128 + 4 (uploads) + 8 (rpc) + 1 (session) = 237 < 256, and
// 237 + STREAM_MAX_PENDING_OPENS_PER_PEER (16) = 253 still fits.
export const STREAM_MAX_UPLOAD_STREAMS_PER_PEER = 4;
export const STREAM_MAX_RPC_STREAMS_PER_PEER = 8;

// Per-record caps for the project stream, asymmetric by direction:
// the app sends small verbs and reads back potentially large payloads
// (file:content, diffs), so its read cap is the bridge's write ceiling while
// its own send cap stays far below it.
export const STREAM_PROJECT_APP_RECORD_MAX_BYTES = 1_500_000;
export const STREAM_PROJECT_BRIDGE_RECORD_MAX_BYTES = MAX_TRANSFER_BYTES;

// An rpc stream carries the same request the project stream would and the
// same answer back, so it takes the project stream's per-direction caps.
export const STREAM_RPC_APP_RECORD_MAX_BYTES = STREAM_PROJECT_APP_RECORD_MAX_BYTES;
export const STREAM_RPC_BRIDGE_RECORD_MAX_BYTES = MAX_TRANSFER_BYTES;

// Per-record caps for the terminal attachment stream. The app-to-bridge
// direction only ever carries the four small subscribe/ack/unsubscribe/
// history-request verbs; the bridge-to-app direction carries frames and
// history pages, so its cap is set to twice the bridge's
// `TERMINAL_VIEWER_MAX_BYTES` (1 MiB) — the largest single delivery
// terminal-frames/delivery.ts ever hands over. antgrid-wire sits across the
// licence boundary from bridge/, so that derivation can't be expressed as an
// import; it's restated here as a comment instead.
export const STREAM_TERMINAL_APP_RECORD_MAX_BYTES = 16_384;
export const STREAM_TERMINAL_BRIDGE_RECORD_MAX_BYTES = 2_097_152;

/** A TCP tunnel stream's control records — the app's `tunnel:tcp-open` and
 *  the bridge's one reply — are small JSON; every byte after them is raw, so
 *  this bounds only the framed prefix, in both directions. */
export const STREAM_TUNNEL_TCP_RECORD_MAX_BYTES = 4096;

/** The upload stream's one bridge->app record (a `stream:refused` or a
 *  `file:upload-result`): generous over the ~2.5 KB a valid result ever needs,
 *  the same shape as the terminal/tunnel record caps above. */
export const STREAM_UPLOAD_BRIDGE_RECORD_MAX_BYTES = 16_384;

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder("utf-8", { fatal: true });

/** The open-frame body: `StreamOpen.parse(open)` then UTF-8 JSON. There is no
 *  length prefix here — the caller frames it (`[u32 BE len][body]`), matching
 *  the bytes `PeerStreamOpener` writes on the Dart side. */
export function encodeStreamOpen(open: StreamOpen): Uint8Array {
  return textEncoder.encode(JSON.stringify(StreamOpen.parse(open)));
}

/** Never throws: a hostile or corrupt peer's open frame must be refusable,
 *  not fatal to the connection. `STREAM_OPEN_MAX_BYTES` is checked before the
 *  UTF-8 decode so an oversized frame is rejected without paying for it. */
export function decodeStreamOpen(bytes: Uint8Array): StreamOpen | null {
  if (bytes.length > STREAM_OPEN_MAX_BYTES) return null;
  let text: string;
  try {
    text = textDecoder.decode(bytes);
  } catch {
    return null;
  }
  let json: unknown;
  try {
    json = JSON.parse(text);
  } catch {
    return null;
  }
  const parsed = StreamOpen.safeParse(json);
  return parsed.success ? parsed.data : null;
}

/** `StreamRefused.parse(refused)` then UTF-8 JSON, unframed like `encodeStreamOpen`. */
export function encodeStreamRefused(refused: StreamRefused): Uint8Array {
  return textEncoder.encode(JSON.stringify(StreamRefused.parse(refused)));
}

/** Never throws, mirroring `decodeStreamOpen`. */
export function decodeStreamRefused(bytes: Uint8Array): StreamRefused | null {
  let text: string;
  try {
    text = textDecoder.decode(bytes);
  } catch {
    return null;
  }
  let json: unknown;
  try {
    json = JSON.parse(text);
  } catch {
    return null;
  }
  const parsed = StreamRefused.safeParse(json);
  return parsed.success ? parsed.data : null;
}
