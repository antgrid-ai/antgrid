/**
 * RPC streams (`docs/protocol/peer-session.md` §1f). One QUIC bidi stream per
 * `request`: after the open frame the app writes exactly one length-prefixed
 * `request` record and FINs; the bridge answers with at most one `response`
 * record, then FINs its own half. A large answer therefore never queues
 * behind the verbs on the project stream.
 *
 * Registered into `PeerStreamAcceptor` as the `rpc` handler via
 * `handlerFor("rpc")`. Admission (the per-peer cap, the safe-id/catalog
 * checks, an open project stream, the project's per-sender gate) lives once in
 * `ScopedStreamRegistry` (`stream-dispatch.ts`); the request itself is
 * answered by the project's core through `RpcStreamServer`, which applies the
 * same per-request authorization and deadline as the project stream's request
 * arm. This file owns only the one-record read, the per-record rechecks, and
 * the one-record write.
 */

import {
  STREAM_MAX_RPC_STREAMS_PER_PEER,
  STREAM_RPC_APP_RECORD_MAX_BYTES,
  STREAM_RPC_BRIDGE_RECORD_MAX_BYTES,
  MAX_TRANSFER_BYTES,
  type RpcStreamOpen,
} from "antgrid-wire";
import { createMessage, parseMessage, type AbMessage, type RpcRequest } from "../protocol";
import {
  defaultSchedule,
  raceDeadline,
  ScopedStreamRegistry,
  STREAM_DEADLINE,
  STREAM_OPEN_DEADLINE_MS,
  STREAM_RESET_SCOPED,
  STREAM_STOP_SCOPED,
  type ScopedBinding,
  type ScopedEndCause,
  type ScopedStreamOptions,
  type Schedule,
} from "./stream-dispatch";
import { StreamRecordReader } from "./stream-records";
import type { RpcProjectBinding } from "../project-streams";
import { logger } from "../logger";

const log = logger.child({ component: "rpc-streams" });

/** The whole answer is queued as one record, so the bound must fit the
 *  largest one the bridge may write plus its length prefix; anything smaller
 *  would reset the stream on exactly the answers this kind exists for. */
export const RPC_STREAM_MAX_QUEUED_BYTES = MAX_TRANSFER_BYTES + 4;
/** Below terminal (1) and project (0): a multi-MB answer must not
 *  head-of-line block the project stream's verbs or a live terminal. */
export const STREAM_PRIORITY_RPC = -1;

const textEncoder = new TextEncoder();
const strictDecoder = new TextDecoder("utf-8", { fatal: true });

function encodeJsonRecord(record: unknown): Uint8Array {
  return textEncoder.encode(JSON.stringify(record));
}

interface RpcBinding extends ScopedBinding<RpcProjectBinding> {
  readonly kind: "rpc";
  readonly reader: StreamRecordReader;
  readonly openedAt: number;
}

export type RpcStreamRegistryOptions = ScopedStreamOptions<RpcProjectBinding>;

/** `(peerId, "rpc", requestId) -> binding`, registered via `handlerFor("rpc")`. */
export class RpcStreamRegistry extends ScopedStreamRegistry<RpcStreamOpen, RpcBinding, RpcProjectBinding> {
  private readonly scheduleFn: Schedule;

  constructor(opts: RpcStreamRegistryOptions) {
    super({
      kinds: ["rpc"],
      cap: STREAM_MAX_RPC_STREAMS_PER_PEER,
      capMessage: "too many rpc streams for this peer",
      priority: STREAM_PRIORITY_RPC,
      resetCode: STREAM_RESET_SCOPED,
      stopCode: STREAM_STOP_SCOPED,
      maxQueuedBytes: RPC_STREAM_MAX_QUEUED_BYTES,
    }, opts);
    this.scheduleFn = opts.schedule ?? defaultSchedule;
  }

  protected idOf(open: RpcStreamOpen): string {
    return open.requestId;
  }

  protected available(project: RpcProjectBinding) {
    return project.rpc() === null
      ? { code: "NOT_ALLOWED" as const, message: "rpc streams are not served by this project" }
      : undefined;
  }

  protected createBinding(base: ScopedBinding<RpcProjectBinding>, _open: RpcStreamOpen): RpcBinding {
    let binding!: RpcBinding;
    const reader = new StreamRecordReader(
      base.stream,
      STREAM_RPC_APP_RECORD_MAX_BYTES,
      () => { if (!binding.unbound) this.opts.retirePeer(base.peerId, "protocol-violation"); },
    );
    binding = { ...base, kind: "rpc", reader, openedAt: performance.now() };
    return binding;
  }

  protected serve(binding: RpcBinding): void {
    void this.run(binding).catch((err) => {
      log.warn({ err, requestId: binding.id }, "rpc stream: unexpected failure");
      this.end(binding, "breach");
    });
  }

  /** Nothing to cancel: the core's work for a request is either shared with
   *  other askers or bounded, and the core itself drops an answer that
   *  arrives past the request's `deadlineMs`. */
  protected onEnded(_binding: RpcBinding, _cause: ScopedEndCause): void {}

  private async run(binding: RpcBinding): Promise<void> {
    const record = await this.readRequestRecord(binding);
    if (record === undefined) return;
    if (!this.stillAuthorized(binding)) return;

    const request = this.decodeRequest(binding, record);
    if (request === undefined) {
      this.refuseInline(binding, { code: "INVALID", message: "rpc record must be the request the open named" });
      return;
    }

    // Admission already checked this, but the request record can arrive up
    // to STREAM_OPEN_DEADLINE_MS later; a sender refused in between gets the
    // same correlated error answer the project stream would give it.
    const refusal = binding.project.refusalFor(binding.peerId);
    if (refusal) {
      await this.deliver(binding, request, createMessage("response", {
        requestId: request.requestId,
        ok: false,
        error: { code: refusal.code, message: refusal.message },
      }));
      return;
    }

    const server = binding.project.rpc();
    if (server === null) {
      // The project's entry detached after admission; the request never ran.
      this.refuseInline(binding, { code: "NOT_ALLOWED", message: "rpc streams are not served by this project" });
      return;
    }
    const response = await server.handle(binding.peerId, request);
    if (binding.unbound) return;
    if (response === null) {
      // Gated, or answered past the asker's deadline: a bare FIN, so the app
      // fails this call without waiting out its own timer.
      await binding.writer.finish();
      this.release(binding);
      this.stopRecv(binding);
      return;
    }
    await this.deliver(binding, request, response);
  }

  /** One record under `STREAM_OPEN_DEADLINE_MS`, the same bound as an open
   *  frame: the app writes the request right after the open, with no ack in
   *  between. On a timeout the read still holds the recv mutex, so the
   *  receive half is stopped only once it settles. */
  private async readRequestRecord(binding: RpcBinding): Promise<Uint8Array | undefined> {
    const readPromise = binding.reader.read();
    binding.pendingRead = readPromise;
    const outcome = await raceDeadline(readPromise, STREAM_OPEN_DEADLINE_MS, this.scheduleFn)
      .catch(() => "ended" as const);
    if (outcome === STREAM_DEADLINE) {
      this.diag(binding, "rpc-stream:no-request", { peerId: binding.peerId, requestId: binding.id });
      binding.writer.abort();
      this.release(binding);
      readPromise.then(() => this.stopRecv(binding), () => {});
      return undefined;
    }
    binding.pendingRead = null;
    if (outcome === "ended") {
      // The app reset or FIN'd before its request (a cancel while opening),
      // or the reader already retired the peer over a bad prefix. Either way
      // the read has settled, so recv needs no stop, but the slot must go.
      binding.writer.abort();
      this.release(binding);
      return undefined;
    }
    if (binding.unbound) {
      this.stopRecv(binding);
      return undefined;
    }
    return outcome;
  }

  /** Full Zod parse: this is the one record the stream carries, so there is
   *  no hot path to protect, and the core's handlers read `params` by hand. */
  private decodeRequest(binding: RpcBinding, record: Uint8Array): RpcRequest | undefined {
    let text: string;
    try {
      text = strictDecoder.decode(record);
    } catch {
      return undefined;
    }
    const msg = parseMessage(text);
    if (msg === null || msg.type !== "request" || msg.requestId !== binding.id) return undefined;
    return msg;
  }

  /** Writes the one answer the stream gets, FINs, and stops the receive
   *  half. A graceful end on the stream's own terms: `release`, not `end`. */
  private async deliver(binding: RpcBinding, request: RpcRequest, response: AbMessage): Promise<void> {
    if (binding.unbound) return;
    if (!binding.project.mayDeliverTo(binding.peerId)) {
      binding.writer.abort();
      this.release(binding);
      this.stopRecv(binding);
      return;
    }
    let bytes = encodeJsonRecord(response);
    const replyBytes = bytes.byteLength;
    if (replyBytes > STREAM_RPC_BRIDGE_RECORD_MAX_BYTES) {
      bytes = encodeJsonRecord(createMessage("response", {
        requestId: request.requestId,
        ok: false,
        error: {
          code: "E_RESPONSE_TOO_LARGE",
          message: `the answer to ${request.method} is ${replyBytes} bytes, over the ${STREAM_RPC_BRIDGE_RECORD_MAX_BYTES}-byte record cap`,
        },
      }));
    }
    const ok = (response as { ok?: unknown }).ok === true && bytes.byteLength === replyBytes;
    await binding.writer.send(bytes);
    this.diag(binding, "rpc-stream:answered",
      { peerId: binding.peerId, requestId: binding.id, method: request.method, ok, replyBytes });
    log.debug({ requestId: binding.id, method: request.method, ok, replyBytes,
      ms: Math.round(performance.now() - binding.openedAt) }, "rpc stream: answered");
    await binding.writer.finish();
    this.release(binding);
    this.stopRecv(binding);
  }
}
