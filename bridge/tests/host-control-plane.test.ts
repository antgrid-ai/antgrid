import { createHostPolicyFixture } from "./host-policy-fixture";
import { test, expect, beforeEach, afterEach, spyOn } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { HostServer, type HostRemoteConfig, type RemoteRuntime } from "../src/host-server";
import { installFakeSession } from "./fake-session";
import { MessageBus } from "../src/message-bus";
import { createMessage } from "../src/protocol";
import { SessionBusRepoKeys } from "../src/session-bus/repo-key";
import { bundledPluginPath } from "antgrid-agents/assets";
import { hostFilePath, readHostFile } from "../src/host-discovery";

// --- shared fakes (mirror host-server.test.ts) -----------------------------

function fakeRemoteConfig(): HostRemoteConfig {
  return {
    relayUrl: "ws://127.0.0.1:1",
    licenseApiUrl: "http://127.0.0.1:1",
    identity: { deviceId: "dev-1", deviceName: "dev-1", createdAt: "2026-01-01T00:00:00.000Z" },
    auth: { clientId: "cid", clientSecret: "secret", deviceUuid: "uuid-1", userId: "user-1", endpointSecret: Buffer.alloc(32, 1).toString("base64") },
    onAuthRevoked: () => {},
  };
}

function fakeRuntime(): RemoteRuntime {
  return { maint: { getToken: () => "tok", stop: () => {} } };
}

let host: HostServer | null = null;

// Isolate ANTGRID_DIR so startControlPlane() / paired-phones store write to a
// temp dir, never the real ~/.antgrid (mirrors host-server.test.ts).
let prevAbDir: string | undefined;
let abDir: string | undefined;

beforeEach(() => {
  prevAbDir = process.env.ANTGRID_DIR;
  abDir = mkdtempSync(join(tmpdir(), "antgrid-cp-abdir-"));
  process.env.ANTGRID_DIR = abDir;
});

afterEach(async () => {
  await host?.shutdown();
  host = null;
  if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
  if (abDir) rmSync(abDir, { recursive: true, force: true });
});

test("opens one control-plane registration equal to the bare deviceUuid", async () => {
  host = createHostPolicyFixture({
    remote: fakeRemoteConfig(),
    remoteRuntimeFactory: () => Promise.resolve(fakeRuntime()),
  });
  await host.startControlPlane();
  // The control-plane relay registers with the BARE deviceUuid — no projectId
  // suffix — so its registrationId is exactly the deviceUuid.
  expect(host.controlPlaneRegistrationId).toBe("uuid-1");
  await host.shutdown();
  host = null;
  expect(true).toBe(true);
});

test("startControlPlane updates hook scripts a project installed under an earlier version", async () => {
  const installed = join(abDir!, "agent-assets", "a".repeat(64), "hooks", "on-stop");
  mkdirSync(dirname(installed), { recursive: true });
  writeFileSync(installed, "old");
  host = createHostPolicyFixture({});
  await host.startControlPlane();
  expect(readFileSync(installed, "utf8")).toBe(readFileSync(bundledPluginPath(abDir!, "hooks", "on-stop"), "utf8"));
});

test("startControlPlane echoes the app's ownerBuild into host.json", async () => {
  // The app refuses to attach to a host whose stamp is not its own — that is how
  // it notices a Store update replaced it while the previous install's host
  // stayed alive. The host never interprets the value, so the only contract is
  // that it comes back out byte-for-byte, and is absent when nobody supplied one.
  host = createHostPolicyFixture({ ownerBuild: "1.20662.412 (0f3b1c)" });
  await host.startControlPlane();
  expect(readHostFile(hostFilePath())?.ownerBuild).toBe("1.20662.412 (0f3b1c)");
  await host.shutdown();

  host = createHostPolicyFixture({});
  await host.startControlPlane();
  expect(readHostFile(hostFilePath())?.ownerBuild).toBeUndefined();
});

test("control plane heartbeats the current relayUrl on authenticate (keeps inventory fresh)", async () => {
  // The always-on control plane is the registration a phone's autoOpen dials, so
  // it must publish the CURRENT relay_url to the account inventory — else a
  // machine whose LAN IP changed keeps advertising a dead address and the phone
  // can never reach it (the bug this guards). RelayClient fires onAuthenticated
  // on every (re)connect; here we invoke that wired closure directly (no live
  // relay) and assert the heartbeat POST carries the configured relayUrl.
  const calls: Array<{ url: string; body: any }> = [];
  const fetchSpy = spyOn(globalThis, "fetch").mockImplementation((async (
    input: any,
    init: any,
  ) => {
    calls.push({ url: String(input), body: JSON.parse(init?.body ?? "{}") });
    return new Response(null, { status: 200 });
  }) as unknown as typeof fetch);
  try {
    host = createHostPolicyFixture({
      remote: fakeRemoteConfig(),
      remoteRuntimeFactory: () => Promise.resolve(fakeRuntime()),
    });
    await host.startControlPlane();

    // Invoke the onAuthenticated closure built in startRemoteControlPlane.
    const client = (host as any).controlPlaneRelay;
    expect(client).not.toBeNull();
    await client.hostOptions.central.onAuthenticated();

    const hb = calls.find((c) => c.url.endsWith("/account/devices/me/heartbeat"));
    expect(hb).toBeDefined();
    expect(hb!.body.deviceUuid).toBe("uuid-1");
    expect(hb!.body.relayUrl).toBe(fakeRemoteConfig().relayUrl);
    // Fresh ANTGRID_DIR → the machine switch defaults to off, so the reported
    // flag must be false (not the old hardcoded-true).
    expect(hb!.body.mobileAccessEnabled).toBe(false);
  } finally {
    fetchSpy.mockRestore();
  }
});

test("mobile-access:set immediately pushes a heartbeat reflecting the new state", async () => {
  // Regression test: toggling mobile access on used to only mutate local state
  // (mobile-access-policy.json) and never told the account inventory — the DB's
  // relayUrl/mobileAccessEnabled stayed stale until an unrelated relay reconnect.
  const calls: Array<{ url: string; body: any }> = [];
  const fetchSpy = spyOn(globalThis, "fetch").mockImplementation((async (
    input: any,
    init: any,
  ) => {
    calls.push({ url: String(input), body: JSON.parse(init?.body ?? "{}") });
    return new Response(null, { status: 200 });
  }) as unknown as typeof fetch);
  try {
    host = createHostPolicyFixture({
      remote: fakeRemoteConfig(),
      remoteRuntimeFactory: () => Promise.resolve(fakeRuntime()),
    });
    await host.startControlPlane();
    calls.length = 0; // drop the connect-time heartbeat; only the toggle-driven one matters

    const res = await host.handleRemoteAccessVerb({
      id: "req-1",
      type: "mobile-access:set",
      enabled: true,
    });
    expect(res.ok).toBe(true);

    const hb = calls.find((c) => c.url.endsWith("/account/devices/me/heartbeat"));
    expect(hb).toBeDefined();
    expect(hb!.body.mobileAccessEnabled).toBe(true);
  } finally {
    fetchSpy.mockRestore();
  }
});

test("native handshake re-advertises to the established session", async () => {
  // The native handshake is the first point at which the app can consume the
  // advert, so it must trigger a fresh snapshot for that session.
  host = createHostPolicyFixture({
    remote: fakeRemoteConfig(),
    remoteRuntimeFactory: () => Promise.resolve(fakeRuntime()),
  });
  await host.startControlPlane();

  const client = (host as any).controlPlaneRelay;
  const bus = (host as any).controlPlaneBus as MessageBus;
  expect(client).not.toBeNull();

  host.pairedPhones.upsert({
    phonePubkey: "pub-1",
    phoneDeviceId: "phone-1",
    pairedAt: "x",
    lastSeenAt: "x",
  });

  const delivered: any[] = [];
  bus.subscribe({ deliver: (msg) => delivered.push(msg) });

  // Mirrors relay-client.ts's `peer-online` handler: the session is reachable
  // again (→ phonePubkey via phoneEd25519ByDeviceId) before the callback fires.
  installFakeSession(client, "phone-1");
  (client as any).phoneEd25519ByDeviceId.set("phone-1", "pub-1");
  client.hostOptions.native.onHandshakeComplete?.({ peerId: "phone-1" });

  const advert = delivered.find((m) => m.type === "agent:projects");
  expect(advert).toBeDefined();
});

test("no remote config → no control-plane relay opened", async () => {
  host = createHostPolicyFixture({}); // local-only
  await host.startControlPlane();
  expect(host.controlPlaneRegistrationId).toBeNull();
});

// Build a standalone HostServer with just the fields the control-plane advert
// recompute reads — no live relay/runtime. The advert is the machine switch
// applied to the seen catalog, so those two are all it needs.
function standaloneForSnapshot(opts: {
  mobileAccess?: boolean;
  seen?: Array<[string, { path: string; label: string; lastActiveAt: string }]>;
}): HostServer {
  const standalone = Object.create(HostServer.prototype) as HostServer;
  (standalone as any).seenProjects = new Map(opts.seen ?? []);
  (standalone as any).cores = new Map();
  (standalone as any).streamIds = new Map();
  (standalone as any).remoteAccessPolicy = { isEnabled: () => opts.mobileAccess ?? false };
  (standalone as any).repoKeys = new SessionBusRepoKeys();
  return standalone;
}

// The app's RelayTransport.connect() fires a `state.snapshot` RPC to seed its
// replay cache. The control-plane bus must answer it (like the data plane) or
// the durable handshake adverts (agent:tools / agent:projects) never reach a
// late-subscribing ControlPlaneClient and the first picker render shows no tools.
test("control-plane state.snapshot answers with both advert types (welcome-replay)", async () => {
  const standalone = standaloneForSnapshot({});
  const bus = new MessageBus();
  // A stale empty projects frame from the handshake push (REPLAY_TYPES → cached).
  bus.publish(createMessage("agent:projects", { projects: [] }), "control");

  const delivered: any[] = [];
  bus.subscribe({ deliver: (m) => delivered.push(m) });

  const req = createMessage("request", {
    requestId: "r0",
    method: "state.snapshot",
    params: { types: ["*"] },
  });
  standalone.dispatchControlPlaneInbound(req as any, "control", bus);
  await new Promise((r) => setTimeout(r, 0)); // flush dispatchRpc microtask

  const res = delivered.find((m) => m.type === "response") as any;
  expect(res?.ok).toBe(true);
  expect(res.requestId).toBe("r0");
  const types = (res.result.frames as any[]).map((f) => f.type).sort();
  expect(types).toEqual(["agent:projects", "agent:tools"]);
});

test("control-plane retry refreshes tools after installation", async () => {
  const standalone = standaloneForSnapshot({});
  let installed = false;
  let cached: Awaited<ReturnType<HostServer["buildToolsAdvertisement"]>> = [];
  standalone.buildToolsAdvertisement = async (opts = {}) => {
    if (opts.refresh) cached = installed
      ? [{ tool: "codex", label: "Codex", path: "codex", chatCapable: true }]
      : [];
    return cached;
  };
  const bus = new MessageBus();
  const replies: any[] = [];
  bus.subscribe({ deliver: (m) => { if (m.type === "response") replies.push(m); } });
  async function scan(id: string) {
    standalone.dispatchControlPlaneInbound(createMessage("request", {
      requestId: id, method: "state.snapshot", params: { types: ["agent:tools"] },
    }) as any, "control", bus);
    await new Promise((r) => setTimeout(r, 0));
    return replies.find((r) => r.requestId === id).result.frames
      .find((f: any) => f.type === "agent:tools").tools;
  }
  expect(await scan("before")).toEqual([]);
  installed = true;
  expect((await scan("after")).map((t: any) => t.tool)).toEqual(["codex"]);
});

test("a control-plane pull whose tool scan fails still answers", async () => {
  const standalone = standaloneForSnapshot({});
  standalone.buildToolsAdvertisement = async () => {
    throw new Error("scan failed");
  };
  const bus = new MessageBus();
  const replies: any[] = [];
  bus.subscribe({ deliver: (m) => { if (m.type === "response") replies.push(m); } });

  standalone.dispatchControlPlaneInbound(createMessage("request", {
    requestId: "r-fail", method: "state.snapshot", params: { types: ["*"] },
  }) as any, "control", bus);
  await new Promise((r) => setTimeout(r, 0));

  expect(replies).toHaveLength(1);
  expect(replies[0].ok).toBe(true);
  const types = (replies[0].result.frames as any[]).map((f) => f.type);
  expect(types).toContain("agent:projects");
  expect(types).not.toContain("agent:tools");
});

// The app's second, tree-only pull cannot carry an advert, so it is not a
// reason to re-derive the catalog.
test("a control-plane pull that asks for no advert type recomputes nothing", async () => {
  const standalone = standaloneForSnapshot({
    mobileAccess: true,
    seen: [["proj-1", { path: "/p/proj-1", label: "proj-1", lastActiveAt: "2026-01-01T00:00:00.000Z" }]],
  });
  const bus = new MessageBus();
  const delivered: any[] = [];
  bus.subscribe({ deliver: (m) => delivered.push(m) });

  standalone.dispatchControlPlaneInbound(createMessage("request", {
    requestId: "r-tree",
    method: "state.snapshot",
    params: { types: ["tree:full"] },
  }) as any, "control", bus);
  await new Promise((r) => setTimeout(r, 0));

  expect(delivered.map((m) => m.type)).toEqual(["response"]);
  expect((delivered[0] as any).result.frames).toEqual([]);
});

// The bug: the handshake push can run before the catalog is ready, caching an
// empty `agent:projects`. The snapshot pull must RECOMPUTE so
// a project that became visible after the push still reaches the phone — replay
// alone (plus the bus's payload-dedup) would echo the empty frame forever.
test("control-plane state.snapshot RECOMPUTES projects (project visible after the empty handshake push appears)", async () => {
  const standalone = standaloneForSnapshot({
    mobileAccess: true,
    seen: [["proj-1", { path: "/p/proj-1", label: "proj-1", lastActiveAt: "2026-01-01T00:00:00.000Z" }]],
  });
  const bus = new MessageBus();
  // Simulate the empty handshake push that the replay-only path would be stuck on.
  bus.publish(createMessage("agent:projects", { projects: [] }), "control");

  const delivered: any[] = [];
  bus.subscribe({ deliver: (m) => delivered.push(m) });

  const req = createMessage("request", {
    requestId: "r1",
    method: "state.snapshot",
    params: { types: ["agent:projects"] },
  });
  standalone.dispatchControlPlaneInbound(req as any, "control", bus);
  await new Promise((r) => setTimeout(r, 0));

  const res = delivered.find((m) => m.type === "response") as any;
  expect(res?.ok).toBe(true);
  const projectsFrame = (res.result.frames as any[]).find((f) => f.type === "agent:projects");
  expect(projectsFrame.projects.map((p: any) => p.projectId)).toEqual(["proj-1"]);
});
