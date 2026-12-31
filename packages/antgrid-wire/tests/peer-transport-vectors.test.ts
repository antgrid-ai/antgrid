import { expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { buildPeerTransportVectors } from "../scripts/gen-peer-transport-vectors";
import {
  MAX_TRANSFER_BYTES,
  PEER_MAX_BRIDGE_RECORD_BYTES,
  PEER_MAX_RECORD_BYTES,
  PEER_QUIC_KEEP_ALIVE_INTERVAL_MS,
  PEER_QUIC_MAX_IDLE_TIMEOUT_MS,
  SESSION_FRAME_TYPES,
  STREAM_MAX_RPC_STREAMS_PER_PEER,
  STREAM_MAX_UPLOAD_STREAMS_PER_PEER,
  STREAM_PROJECT_APP_RECORD_MAX_BYTES,
  STREAM_PROJECT_BRIDGE_RECORD_MAX_BYTES,
  STREAM_RPC_APP_RECORD_MAX_BYTES,
  STREAM_RPC_BRIDGE_RECORD_MAX_BYTES,
  STREAM_TERMINAL_APP_RECORD_MAX_BYTES,
  STREAM_TERMINAL_BRIDGE_RECORD_MAX_BYTES,
  STREAM_TUNNEL_TCP_RECORD_MAX_BYTES,
  STREAM_UPLOAD_BRIDGE_RECORD_MAX_BYTES,
  STREAM_UPLOAD_MAX_FILE_NAME_LENGTH,
  STREAM_UPLOAD_MAX_MIME_TYPE_LENGTH,
  StreamOpen,
  StreamRefused,
  StreamRefusedCode,
  isSessionFrameType,
} from "../src/index";

const fixturePath = resolve(
  import.meta.dir,
  "../../../evals/fixtures/peer-transport-vectors.json",
);
const fixture = JSON.parse(readFileSync(fixturePath, "utf8"));

test("peer transport fixture is a clean generator product", () => {
  expect(fixture).toEqual(buildPeerTransportVectors());
});

test("peer transport fixture's sessionRecords cover every session-frame type and pin recordHex/frameId", () => {
  const { sessionRecords } = fixture;
  expect(sessionRecords.maxAppRecordBytes).toBe(PEER_MAX_RECORD_BYTES);
  expect(sessionRecords.maxBridgeRecordBytes).toBe(PEER_MAX_BRIDGE_RECORD_BYTES);
  expect(sessionRecords.types).toEqual(SESSION_FRAME_TYPES);
  for (const sample of sessionRecords.samples as Array<
    { name: string; json: string; session: boolean; recordHex: string; frameId: string }
  >) {
    const jsonBytes = Buffer.from(sample.json, "utf8");
    const lenPrefix = Buffer.alloc(4);
    lenPrefix.writeUInt32BE(jsonBytes.length, 0);
    expect(sample.recordHex, sample.name).toBe(Buffer.concat([lenPrefix, jsonBytes]).toString("hex"));
    expect(sample.frameId, sample.name).toBe(
      createHash("sha256").update(jsonBytes).digest("hex").slice(0, 24),
    );
    expect(sample.session, sample.name).toBe(isSessionFrameType(JSON.parse(sample.json).type));
  }
});

test("peer transport fixture covers every stream-open kind and refusal code", () => {
  const streamOpen = fixture.streamOpen;
  expect(streamOpen.opens.map((o: { name: string }) => o.name)).toEqual([
    "session",
    "project",
    "terminal",
    "terminal-with-checkout",
    "tunnel-tcp",
    "upload",
    "upload-with-checkout-and-mime",
    "rpc",
  ]);
  for (const sample of streamOpen.opens) {
    expect(StreamOpen.parse(sample.json)).toEqual(sample.json);
  }
  expect(streamOpen.refusals.map((r: { name: string }) => r.name)).toEqual([
    "not-ready",
    "not-allowed",
    "cap-exceeded",
    "invalid",
  ]);
  for (const sample of streamOpen.refusals) {
    expect(StreamRefused.parse(sample.json)).toEqual(sample.json);
  }
  // Derived from the schema, not a hand list: a kind or code added to
  // stream-open.ts without a vector must fail here, since the fixture is the
  // Dart mirror's only cross-check.
  const kinds = StreamOpen.options.map((o) => o.shape.kind.value);
  expect(
    new Set(streamOpen.opens.map((o: { json: { kind: string } }) => o.json.kind)),
  ).toEqual(new Set(kinds));
  expect(
    streamOpen.refusals.map((r: { json: { code: string } }) => r.json.code),
  ).toEqual(StreamRefusedCode.options);
});

test("peer transport fixture's projectRecords covers both directions plus the transfer cap", () => {
  // The Dart mirror (kStreamProjectAppRecordMaxBytes /
  // kStreamProjectBridgeRecordMaxBytes) has no import to cross-check against,
  // only this JSON.
  expect(fixture.streamOpen.projectRecords).toEqual({
    appMaxRecordBytes: STREAM_PROJECT_APP_RECORD_MAX_BYTES,
    bridgeMaxRecordBytes: STREAM_PROJECT_BRIDGE_RECORD_MAX_BYTES,
    maxTransferBytes: MAX_TRANSFER_BYTES,
  });
});

test("peer transport fixture's terminalRecords and tunnelRecords equal the wire package's own constants", () => {
  // The generator imports these constants directly, so this mostly guards
  // against the fixture going stale relative to a regenerate — the Dart
  // mirror has no import to cross-check against, only this JSON.
  expect(fixture.streamOpen.terminalRecords).toEqual({
    appMaxRecordBytes: STREAM_TERMINAL_APP_RECORD_MAX_BYTES,
    bridgeMaxRecordBytes: STREAM_TERMINAL_BRIDGE_RECORD_MAX_BYTES,
  });
  expect(fixture.streamOpen.tunnelRecords).toEqual({
    maxRecordBytes: STREAM_TUNNEL_TCP_RECORD_MAX_BYTES,
  });
});

test("peer transport fixture's caps.maxUploadStreamsPerPeer and uploadRecords equal the wire package's own constants", () => {
  expect(fixture.streamOpen.caps.maxUploadStreamsPerPeer).toBe(STREAM_MAX_UPLOAD_STREAMS_PER_PEER);
  expect(fixture.streamOpen.uploadRecords).toEqual({
    bridgeMaxRecordBytes: STREAM_UPLOAD_BRIDGE_RECORD_MAX_BYTES,
    maxFileNameLength: STREAM_UPLOAD_MAX_FILE_NAME_LENGTH,
    maxMimeTypeLength: STREAM_UPLOAD_MAX_MIME_TYPE_LENGTH,
  });
});

test("peer transport fixture's caps.maxRpcStreamsPerPeer and rpcRecords equal the wire package's own constants", () => {
  expect(fixture.streamOpen.caps.maxRpcStreamsPerPeer).toBe(STREAM_MAX_RPC_STREAMS_PER_PEER);
  expect(fixture.streamOpen.rpcRecords).toEqual({
    appMaxRecordBytes: STREAM_RPC_APP_RECORD_MAX_BYTES,
    bridgeMaxRecordBytes: STREAM_RPC_BRIDGE_RECORD_MAX_BYTES,
  });
});

test("peer transport fixture's rejectedOpens cover every rpc rejection row", () => {
  const names = fixture.streamOpen.rejectedOpens.map((o: { name: string }) => o.name);
  for (const expected of ["rpc-missing-request", "rpc-with-checkout", "rpc-overlong-id"]) {
    expect(names, `missing rejectedOpens row: ${expected}`).toContain(expected);
  }
});

test("peer transport fixture's rejectedOpens cover every upload rejection row named in the contract", () => {
  const names = fixture.streamOpen.rejectedOpens.map((o: { name: string }) => o.name);
  for (const expected of [
    "upload-missing-size",
    "upload-negative-size",
    "upload-fractional-size",
    "upload-string-size",
    "upload-empty-file-name",
    "upload-overlong-file-name",
    "upload-null-mime",
    "upload-empty-checkout",
    "upload-extra-field",
  ]) {
    expect(names, `missing rejectedOpens row: ${expected}`).toContain(expected);
  }
});

test("peer transport fixture's streamOpen.labels match every kind's own registry label", () => {
  const labels = fixture.streamOpen.labels as Array<{ name: string; open: unknown; streamKind: string; streamId: string }>;
  const byName = new Map(labels.map((l) => [l.name, l]));
  expect(byName.get("session")).toMatchObject({ streamKind: "session", streamId: "0" });
  expect(byName.get("project")).toMatchObject({ streamKind: "project", streamId: "proj-1" });
  expect(byName.get("terminal")).toMatchObject({ streamKind: "terminal", streamId: "req-1" });
  expect(byName.get("tunnel-tcp")).toMatchObject({ streamKind: "tunnel-tcp", streamId: "conn-1" });
  expect(byName.get("upload")).toMatchObject({ streamKind: "upload", streamId: "req-1" });
  expect(byName.get("rpc")).toMatchObject({ streamKind: "rpc", streamId: "rpc-1" });
  // Every label's `open` must itself be a valid StreamOpen — the generator
  // hand-writes these labels (the bridge depends on this package, so its
  // streamLabelOf can't be imported here), so this is the only check that they
  // stay in sync with it.
  for (const label of labels) {
    expect(StreamOpen.safeParse(label.open).success, label.name).toBe(true);
  }
});

test("peer transport fixture's rejected stream-open frames are rejected", () => {
  const streamOpen = fixture.streamOpen;
  expect(streamOpen.rejectedOpens.length).toBeGreaterThan(0);
  for (const sample of streamOpen.rejectedOpens) {
    expect(StreamOpen.safeParse(sample.json).success, sample.name).toBe(false);
  }
  expect(streamOpen.rejectedRefusals.length).toBeGreaterThan(0);
  for (const sample of streamOpen.rejectedRefusals) {
    expect(StreamRefused.safeParse(sample.json).success, sample.name).toBe(false);
  }
});

test("fixture's quic block equals PEER_QUIC_KEEP_ALIVE_INTERVAL_MS/PEER_QUIC_MAX_IDLE_TIMEOUT_MS", () => {
  // Neither binding exposes a transport config, so these are iroh 1.0's own
  // defaults, recorded rather than set — this is the Dart mirror's only
  // cross-check, same as every other quic/stream-open constant here.
  expect(fixture.quic).toEqual({
    keepAliveIntervalMs: PEER_QUIC_KEEP_ALIVE_INTERVAL_MS,
    maxIdleTimeoutMs: PEER_QUIC_MAX_IDLE_TIMEOUT_MS,
  });
});

test("the fixture carries no fragmentation or flow-control blocks", () => {
  expect(fixture.fragmentation).toBeUndefined();
  expect(fixture.flowControl).toBeUndefined();
});
