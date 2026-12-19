import { afterEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { ProjectCore } from "../src/project-core";
import { loadPairedPhones } from "../src/paired-phones";
import { generateEphemeralKeypair } from "../src/key-exchange";
import type { MessageBus } from "../src/message-bus";
import { setupSettledPush } from "../src/agent-core";
import { agentNotification, type AbMessage } from "../src/protocol";
import { busDeliverable, initialWorkStatus, reduceWorkStatus, turnOpenFor, turnStart } from "../src/work-status";

// A session that began beside a long setup run is mid-turn when the setup
// settles; the "Workspace is ready" push must reach the phone without telling
// the work reduction that turn ended.

function listed(sessionId: string): AbMessage {
  return {
    id: "m", timestamp: 0, type: "session:updated",
    sessions: [{ id: sessionId, name: sessionId, createdAt: 0, lastUsedAt: 0, archived: false, running: true }],
  } as unknown as AbMessage;
}

function setupReady(sessionId: string): AbMessage {
  return setupSettledPush(sessionId, { state: "done", stepIndex: 0, stepCount: 1 }, "p1");
}

test("both setup pushes stamp bridge origin and keep the phone's text", () => {
  expect(setupReady("s1")).toMatchObject({
    type: "notification:push", origin: "bridge", notificationType: "task_complete", message: "Workspace is ready.", sessionId: "s1", projectId: "p1",
  });
  expect(setupSettledPush("s1", { state: "failed", stepIndex: 0, stepCount: 1, message: "bun install exited 1" }, "p1", "Fix login"))
    .toMatchObject({ origin: "bridge", notificationType: "error", message: "bun install exited 1", sessionTitle: "Fix login" });
});

test("a failed setup push leaves a mid-turn session working", () => {
  const working = turnStart(reduceWorkStatus(initialWorkStatus, listed("s1")), "s1");
  const failed = setupSettledPush("s1", { state: "failed", stepIndex: 0, stepCount: 1 }, "p1");
  expect(reduceWorkStatus(working, failed)).toBe(working);
});

test("a bridge push leaves a mid-turn session working with its turn open", () => {
  const working = turnStart(reduceWorkStatus(initialWorkStatus, listed("s1")), "s1");
  expect(working.status).toBe("working");
  const after = reduceWorkStatus(working, setupReady("s1"));
  expect(after).toBe(working);
  expect(after.status).toBe("working");
  expect(turnOpenFor(after.activeTurns, "s1")).toBe(true);
  expect(busDeliverable(after, "s1")).toBe(false);
});

test("the same push from the agent still ends the turn", () => {
  const working = turnStart(reduceWorkStatus(initialWorkStatus, listed("s1")), "s1");
  const ended = reduceWorkStatus(working, { ...setupReady("s1"), origin: "agent" } as AbMessage);
  expect(turnOpenFor(ended.activeTurns, "s1")).toBe(false);
  expect(ended.status).not.toBe("working");
});

let abDir: string | undefined;
afterEach(() => { if (abDir) rmSync(abDir, { recursive: true, force: true }); });

test("ProjectCore folds nothing for the setup push but does not call it redundant", () => {
  abDir = mkdtempSync(join(tmpdir(), "antgrid-setup-push-"));
  const core = new ProjectCore({
    folder: abDir,
    mode: "local",
    identity: { deviceId: randomUUID(), deviceName: "local", createdAt: new Date().toISOString() },
  });
  const working = turnStart(reduceWorkStatus(initialWorkStatus, listed("s1")), "s1");
  (core as any)._work = working;
  (core as any).observeWorkStatus(setupReady("s1"));
  expect((core as any)._work.status).toBe("working");
  expect(turnOpenFor((core as any)._work.activeTurns, "s1")).toBe(true);
  // The push subscriber skips a push flagged redundant: this one must go out.
  expect((core as any)._lastNotificationRedundant).toBe(false);
});

test("the setup push leaves a blocked session's reason as the agent gave it", () => {
  abDir = mkdtempSync(join(tmpdir(), "antgrid-setup-push-"));
  const core = new ProjectCore({
    folder: abDir,
    mode: "local",
    identity: { deviceId: randomUUID(), deviceName: "local", createdAt: new Date().toISOString() },
  });
  (core as any)._work = turnStart(reduceWorkStatus(initialWorkStatus, listed("s1")), "s1");
  (core as any).observeWorkStatus(agentNotification({ notificationType: "permission_request", message: "Allow the edit?", sessionId: "s1" }));
  expect((core as any)._attention.get("s1")?.message).toBe("Allow the edit?");
  (core as any).observeWorkStatus(setupReady("s1"));
  expect((core as any)._attention.get("s1")?.message).toBe("Allow the edit?");
});

test("a working session's setup push reaches the phone and the session stays working", async () => {
  abDir = mkdtempSync(join(tmpdir(), "antgrid-setup-push-"));
  const folder = join(abDir, "project");
  mkdirSync(folder);
  writeFileSync(join(folder, "antgrid.yaml"), "");
  const store = loadPairedPhones(join(abDir, "state"));
  store.upsert({
    phonePubkey: "PHONE_PK", phoneDeviceId: "phone-1",
    pairedAt: new Date().toISOString(), lastSeenAt: new Date().toISOString(),
    pushPubkey: generateEphemeralKeypair().publicKey.toString("base64"), pushToken: "TOKEN", pushProvider: "fcm",
  });
  const delivered: unknown[] = [];
  let bus: MessageBus | null = null;
  const core = new ProjectCore({
    folder,
    mode: "remote",
    identity: {
      deviceId: randomUUID(), deviceName: "machine", createdAt: new Date().toISOString(),
      ed25519PublicKey: "PK", ed25519PrivateKey: "SK",
    },
    pairedPhones: store,
    remoteAccessEnabled: () => true,
    remote: {
      attachStream: (b) => { bus = b; return { detach: () => {}, sendTo: async () => "sent" as const }; },
      establishedPeers: () => [],
      peerSession: () => null,
      machineDeviceId: () => "machine-uuid",
      sendPushDeliver: (p) => delivered.push(p),
      accountDisowns: () => false,
    },
  });
  try {
    await core.start();
    bus!.publish(listed("s1"), "control");
    core.noteTurnStart("s1");
    expect(core.workStatus).toBe("working");

    bus!.publish(setupReady("s1"), "control");

    expect(delivered).toHaveLength(1);
    expect(core.workStatus).toBe("working");
    expect(turnOpenFor((core as any)._work.activeTurns, "s1")).toBe(true);
  } finally {
    await core.shutdown();
  }
});
