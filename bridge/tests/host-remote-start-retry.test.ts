import { createHostPolicyFixture } from "./host-policy-fixture";
import { test, expect, beforeEach, afterEach } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { HostServer, type HostRemoteConfig, type RemoteRuntime } from "../src/host-server";
import type { RemoteHostConnection } from "../src/remote-host-connection";

// A host spawned while offline fails its boot mint. Nothing reachable from a
// phone can restart the remote control plane (every such verb arrives THROUGH
// it), so the host must retry on its own.

const RETRY = { baseMs: 5, capMs: 20 };

function remoteConfig(onAuthRevoked: () => void = () => {}): HostRemoteConfig {
  return {
    relayUrl: "ws://127.0.0.1:1",
    licenseApiUrl: "http://127.0.0.1:1",
    identity: { deviceId: "dev-1", deviceName: "dev-1", createdAt: "2026-01-01T00:00:00.000Z" },
    auth: { clientId: "cid", clientSecret: "secret", deviceUuid: "uuid-1", userId: "user-1", endpointSecret: "endpoint-secret" },
    onAuthRevoked,
  };
}

function fakeRuntime(onStop: () => void = () => {}): RemoteRuntime {
  return { maint: { getToken: () => "tok", stop: onStop } };
}

function countingRelayFactory() {
  const counts = { built: 0, connected: 0 };
  const factory = (): RemoteHostConnection => {
    counts.built++;
    return {
      deviceId: "dev-1",
      hasEstablishedSession: () => false,
      establishedPeers: () => [],
      peerSession: () => null,
      setBus: () => {},
      connect: () => { counts.connected++; },
      close: () => {},
    } as unknown as RemoteHostConnection;
  };
  return { counts, factory };
}

const offline = () => Promise.reject(new Error("Unable to connect. Is the computer able to access the url?"));

async function waitFor(predicate: () => boolean, timeoutMs = 2_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate()) {
    if (Date.now() > deadline) throw new Error("condition not reached");
    await Bun.sleep(5);
  }
}

let host: HostServer | null = null;
let prevAbDir: string | undefined;
let abDir: string | undefined;

beforeEach(() => {
  prevAbDir = process.env.ANTGRID_DIR;
  abDir = mkdtempSync(join(tmpdir(), "antgrid-remote-retry-"));
  process.env.ANTGRID_DIR = abDir;
});

afterEach(async () => {
  await host?.shutdown();
  host = null;
  if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
  if (abDir) rmSync(abDir, { recursive: true, force: true });
});

test("a boot mint that fails offline is retried until the control plane opens", async () => {
  let mints = 0;
  const relay = countingRelayFactory();
  host = createHostPolicyFixture({
    remote: remoteConfig(),
    remoteStartRetryMs: RETRY,
    remoteRuntimeFactory: () => (++mints <= 2 ? offline() : Promise.resolve(fakeRuntime())),
    remoteHostFactory: relay.factory,
  });
  await host.startControlPlane();
  expect(relay.counts.connected).toBe(0);

  await waitFor(() => relay.counts.connected === 1);
  expect(mints).toBe(3);
  // Up now: no further attempts.
  await Bun.sleep(RETRY.capMs * 3);
  expect(mints).toBe(3);
  expect(relay.counts.connected).toBe(1);
});

// A fatal verdict here would kill the host after host.json and the ready marker
// have gone out, so the app's supervisor would respawn it into the same dead
// credentials forever, taking the working loopback plane down with it.
test("a revoke verdict during the boot mint stops the retries without exiting", async () => {
  let mints = 0;
  let fatal = 0;
  host = createHostPolicyFixture({
    remote: remoteConfig(() => fatal++),
    remoteStartRetryMs: RETRY,
    remoteRuntimeFactory: (cfg) => {
      mints++;
      cfg.onAuthRevoked();
      return Promise.reject(new Error("oauth: invalid_client"));
    },
  });
  await host.startControlPlane();
  await Bun.sleep(RETRY.capMs * 3);
  expect(mints).toBe(1);
  expect(fatal).toBe(0);
});

test("a revoke verdict on a retry is not fatal either", async () => {
  let mints = 0;
  let fatal = 0;
  host = createHostPolicyFixture({
    remote: remoteConfig(() => fatal++),
    remoteStartRetryMs: RETRY,
    remoteRuntimeFactory: (cfg) => {
      if (++mints === 1) return offline();
      cfg.onAuthRevoked();
      return Promise.reject(new Error("oauth: invalid_client"));
    },
  });
  await host.startControlPlane();
  await waitFor(() => mints === 2);
  await Bun.sleep(RETRY.capMs * 3);
  expect(mints).toBe(2);
  expect(fatal).toBe(0);
});

test("app focus runs a pending retry at once instead of waiting out the backoff", async () => {
  let mints = 0;
  const relay = countingRelayFactory();
  host = createHostPolicyFixture({
    remote: remoteConfig(),
    remoteStartRetryMs: { baseMs: 60_000, capMs: 60_000 },
    remoteRuntimeFactory: () => (++mints === 1 ? offline() : Promise.resolve(fakeRuntime())),
    remoteHostFactory: relay.factory,
  });
  await host.startControlPlane();
  expect(relay.counts.connected).toBe(0);

  host.notePeerResume();
  await waitFor(() => relay.counts.connected === 1);
  expect(mints).toBe(2);
});

test("shutdown cancels a pending retry", async () => {
  let mints = 0;
  host = createHostPolicyFixture({
    remote: remoteConfig(),
    remoteStartRetryMs: RETRY,
    remoteRuntimeFactory: () => { mints++; return offline(); },
  });
  await host.startControlPlane();
  await host.shutdown();
  host = null;
  const after = mints;
  await Bun.sleep(RETRY.capMs * 3);
  expect(mints).toBe(after);
});

test("a start still minting at shutdown opens no client and stops its runtime", async () => {
  let release!: (rt: RemoteRuntime) => void;
  let mints = 0;
  let stopped = 0;
  const relay = countingRelayFactory();
  host = createHostPolicyFixture({
    remote: remoteConfig(),
    remoteStartRetryMs: RETRY,
    remoteRuntimeFactory: () => {
      if (++mints === 1) return offline();
      return new Promise<RemoteRuntime>((resolve) => { release = resolve; });
    },
    remoteHostFactory: relay.factory,
  });
  await host.startControlPlane();
  await waitFor(() => mints === 2);
  await host.shutdown();
  host = null;
  release(fakeRuntime(() => stopped++));
  await Bun.sleep(RETRY.capMs * 3);
  expect(relay.counts.built + relay.counts.connected).toBe(0);
  expect(stopped).toBe(1);
  expect(mints).toBe(2);
});
