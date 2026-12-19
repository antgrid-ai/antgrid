import { afterEach, beforeEach, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { ProjectCore, type ProjectCoreRemoteDeps } from "../../src/project-core";
import { loadPairedPhones } from "../../src/paired-phones";
import { generateEphemeralKeypair } from "../../src/key-exchange";
import type { ComposedPush } from "../../src/push/compose";

const cleanup: Array<() => void | Promise<unknown>> = [];
let abDir: string;
let prevAbDir: string | undefined;

beforeEach(() => {
  prevAbDir = process.env.ANTGRID_DIR;
  abDir = mkdtempSync(join(tmpdir(), "antgrid-lead-push-"));
  process.env.ANTGRID_DIR = abDir;
});
afterEach(async () => {
  for (const fn of cleanup.splice(0).reverse()) try { await fn(); } catch {}
  if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
  rmSync(abDir, { recursive: true, force: true });
});

const needsYou: ComposedPush = {
  kind: "lead", leadEvent: "needs_you", title: "Task needs you", body: "Approve? Tap to open.",
  sourceMessageId: "m1", terminalId: "LEAD", taskId: "T1",
} as never;

/** A LOCAL core: it never has a project stream, as after a host-start warm-up. */
async function localCore(opts: { machineUp: boolean; access: boolean }) {
  const folder = mkdtempSync(join(tmpdir(), "antgrid-lead-push-proj-"));
  cleanup.push(() => rmSync(folder, { recursive: true, force: true }));
  writeFileSync(join(folder, "antgrid.yaml"), "");
  const phone = generateEphemeralKeypair();
  const store = loadPairedPhones(abDir);
  store.upsert({
    phonePubkey: "PHONE_PK", phoneDeviceId: "phone-1",
    pairedAt: new Date().toISOString(), lastSeenAt: new Date().toISOString(),
    pushPubkey: phone.publicKey.toString("base64"), pushToken: "TOKEN", pushProvider: "fcm",
  });
  const delivered: unknown[] = [];
  const remote: ProjectCoreRemoteDeps = {
    attachStream: () => { throw new Error("a local core must not attach"); },
    establishedPeers: () => [],
    peerSession: () => null,
    machineDeviceId: () => "machine-uuid",
    sendPushDeliver: (m) => delivered.push(m),
    accountDisowns: () => false,
  };
  const pc = new ProjectCore({
    folder, mode: "local",
    identity: { deviceId: randomUUID(), deviceName: "local", createdAt: new Date().toISOString() },
    pairedPhones: store,
    remoteAccessEnabled: () => opts.access,
    leadPushRemote: () => (opts.machineUp ? remote : null),
  });
  cleanup.push(() => pc.shutdown());
  await pc.start();
  return { pc, delivered, send: () => (pc as any).sendLeadPush(needsYou, "lead:T1") };
}

test("a lead push from a core with no project stream is sealed and delivered", async () => {
  const { delivered, send } = await localCore({ machineUp: true, access: true });
  send();
  expect(delivered).toHaveLength(1);
  expect(delivered[0]).toMatchObject({ pushToken: "TOKEN", provider: "fcm" });
});

test("without the machine connection a lead push is dropped, not thrown", async () => {
  const { delivered, send } = await localCore({ machineUp: false, access: true });
  expect(() => send()).not.toThrow();
  expect(delivered).toHaveLength(0);
});

test("with remote access off a streamless lead push goes nowhere", async () => {
  const { delivered, send } = await localCore({ machineUp: true, access: false });
  send();
  expect(delivered).toHaveLength(0);
});
