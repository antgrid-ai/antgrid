import type { AbMessage, RpcRequest } from "../protocol";

/** Answers the one `request` an `rpc` peer stream carries. The stream registry
 *  owns admission and delivery; the server owns the same per-request
 *  authorization and deadline checks as the project stream's request arm. */
export interface RpcStreamServer {
  /** The response to write, or null to end the stream unanswered (gated, or
   *  past `deadlineMs`). Never rejects. */
  handle(peerId: string, request: RpcRequest): Promise<AbMessage | null>;
}
