import { afterEach, beforeEach, expect, test } from "bun:test";
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { HostServer } from "../../src/host-server";
import { computeProjectId } from "../../src/project-id";
import { createMessage } from "../../src/protocol";
import type { LeadAdvertSummary } from "../../src/lead/contracts";
import { createHostPolicyFixture } from "../host-policy-fixture";

let host: HostServer;
let abDir: string;
let prevAbDir: string | undefined;
const folders: string[] = [];

beforeEach(() => {
  prevAbDir = process.env.ANTGRID_DIR;
  abDir = mkdtempSync(join(tmpdir(), "antgrid-advert-"));
  process.env.ANTGRID_DIR = abDir;
  host = createHostPolicyFixture({});
});
afterEach(async () => {
  await host.shutdown();
  if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
  rmSync(abDir, { recursive: true, force: true });
  for (const f of folders.splice(0)) rmSync(f, { recursive: true, force: true });
});

async function openTemp(): Promise<string> {
  const folder = realpathSync.native(mkdtempSync(join(tmpdir(), "antgrid-advert-proj-")));
  folders.push(folder);
  const id = computeProjectId(folder);
  await host.open(id, folder, "local");
  return id;
}

const SUMMARY: LeadAdvertSummary = {
  open: true, status: "running", sessionId: "lead1", tasks: 2, drafts: 0, unfinished: 1, needsYou: 1,
  needsYouItems: [{ taskId: "t1", title: "Dark mode", question: "Run it?", since: 5 }],
};

function stubLead(id: string, value: LeadAdvertSummary | undefined): void {
  const core = (host as any).cores.get(id).core;
  Object.defineProperty(core, "leadAdvert", { get: () => value, configurable: true });
}

async function enableRemote(): Promise<void> {
  await host.handleRemoteAccessVerb({ id: "t", type: "mobile-access:set", enabled: true });
}

test("a warm project advertises its lead summary", async () => {
  const id = await openTemp();
  await enableRemote();
  stubLead(id, SUMMARY);
  expect(host.buildProjectsAdvertisement().find((p) => p.projectId === id)?.lead).toEqual(SUMMARY);
  expect(host.list().find((p) => p.projectId === id)?.lead).toEqual(SUMMARY);
});

test("a cold project sends no lead field", async () => {
  const id = await openTemp();
  await enableRemote();
  stubLead(id, SUMMARY);
  await host.stop(id);
  const entry = host.buildProjectsAdvertisement().find((p) => p.projectId === id)!;
  expect(entry).toBeDefined();
  expect("lead" in entry).toBe(false);
});

test("a project with the lead off sends no lead field", async () => {
  // A core reads the flag from process.env when it is built; the host passes no env of its own.
  const realFlag = process.env.ANTGRID_LEAD;
  process.env.ANTGRID_LEAD = "0";
  try {
    const id = await openTemp();
    await enableRemote();
    expect((host as any).cores.get(id).core.core.lead ?? null).toBeNull();
    const entry = host.buildProjectsAdvertisement().find((p) => p.projectId === id)!;
    expect("lead" in entry).toBe(false);
    expect("lead" in host.list().find((p) => p.projectId === id)!).toBe(false);
  } finally {
    if (realFlag === undefined) delete process.env.ANTGRID_LEAD; else process.env.ANTGRID_LEAD = realFlag;
  }
});

test("the advert schema accepts the lead field", async () => {
  const full: LeadAdvertSummary = { ...SUMMARY, storeUnreadable: true };
  const msg = createMessage("agent:projects", { projects: [{ projectId: "p", running: false, lead: full }] } as never);
  const { parseMessage } = await import("../../src/protocol");
  const parsed = parseMessage(JSON.stringify(msg)) as any;
  expect(parsed?.projects?.[0]?.lead).toEqual(full);
});
