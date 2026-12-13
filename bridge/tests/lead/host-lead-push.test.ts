import { afterEach, beforeEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { HostServer } from "../../src/host-server";
import { computeProjectId } from "../../src/project-id";
import { generateEphemeralKeypair } from "../../src/key-exchange";
import { raiseNeedsYou } from "../../src/lead/commands/tasks";
import { leadStorePath } from "../../src/lead/store";
import { createHostPolicyFixture } from "../host-policy-fixture";
import { goal, store, task } from "./wire-fixtures";

let abDir: string;
let prevAbDir: string | undefined;
let prevLead: string | undefined;
let host: HostServer | undefined;
const folders: string[] = [];

beforeEach(() => {
  prevAbDir = process.env.ANTGRID_DIR;
  // The core reads the flag from the process: the host does not hand its env down.
  prevLead = process.env.ANTGRID_LEAD;
  process.env.ANTGRID_LEAD = "1";
  abDir = mkdtempSync(join(tmpdir(), "antgrid-warm-push-"));
  process.env.ANTGRID_DIR = abDir;
});
afterEach(async () => {
  await host?.shutdown();
  host = undefined;
  if (prevLead === undefined) delete process.env.ANTGRID_LEAD; else process.env.ANTGRID_LEAD = prevLead;
  if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
  rmSync(abDir, { recursive: true, force: true });
  for (const f of folders.splice(0)) rmSync(f, { recursive: true, force: true });
});

test("a warmed project pushes a needs-you without anyone opening it", async () => {
  const h = createHostPolicyFixture({ env: { ANTGRID_LEAD: "1" } });
  host = h;
  const folder = realpathSync.native(mkdtempSync(join(tmpdir(), "antgrid-warm-push-proj-")));
  folders.push(folder);
  writeFileSync(join(folder, "antgrid.yaml"), "");
  const projectId = computeProjectId(folder);
  (h as any).seenProjects.set(projectId, { path: folder, label: "p", lastActiveAt: new Date().toISOString() });
  mkdirSync(join(abDir, "agents", projectId), { recursive: true });
  writeFileSync(leadStorePath(abDir, projectId), JSON.stringify(store({
    projectId,
    tasks: [task({ id: "t1", goals: [goal()] })],
    workers: [{
      sessionId: "w-gone", taskId: "t1", goalIds: [], tool: "claude-code", name: "W", branch: null,
      checkoutKind: "managed-worktree", startedAt: 1, wantRunning: true,
      profile: { allowedCommands: [], routineGitBase: "main", checkoutPath: "/w", gitRoots: { common: "/c", worktreeId: "w", branchFamily: "f" } },
    }],
  })));

  const phone = generateEphemeralKeypair();
  (h as any).pairedPhonesStore.upsert({
    phonePubkey: "PHONE_PK", phoneDeviceId: "phone-1",
    pairedAt: new Date().toISOString(), lastSeenAt: new Date().toISOString(),
    pushPubkey: phone.publicKey.toString("base64"), pushToken: "TOKEN", pushProvider: "fcm",
  });
  (h as any).remoteAccessPolicy.setEnabled(true);
  const delivered: unknown[] = [];
  (h as any).controlPlaneRelay = {
    deviceId: "machine-uuid",
    close: async () => {},
    establishedPeers: () => [],
    peerSession: () => null,
    accountDisowns: () => false,
    sendPushDeliver: (m: unknown) => delivered.push(m),
  };

  await (h as any).warmLeadProjects();
  const entry = (h as any).cores.get(projectId);
  expect(entry?.mode).toBe("local");
  expect(entry?.promotion).toBeUndefined();

  const lead = (entry.core as any).core.lead;
  await lead.start();
  await lead.mutate((d: any) => raiseNeedsYou(d, Date.now(), { taskId: "t1", kind: "no_proof" }));

  const deadline = Date.now() + 5000;
  while (delivered.length === 0 && Date.now() < deadline) await new Promise((r) => setTimeout(r, 25));
  expect(delivered).toHaveLength(1);
  expect(delivered[0]).toMatchObject({ pushToken: "TOKEN", provider: "fcm" });
});
