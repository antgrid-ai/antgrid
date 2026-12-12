// bridge/tests/safety/outbound-pipeline.test.ts
import { describe, expect, it } from "bun:test";
import { authorizeInstruction, createAuthorization } from "../../src/safety/authorization";
import { runOutboundPipeline, type OutboundLine, type OutboundPipelineDeps } from "../../src/safety/outbound-pipeline";
import type { SnapshotOutcome } from "../../src/safety/snapshot";

const PROJECT = "/proj";
const HARD = "mkfs.ext4 /dev/sdb";
// A HARD hit with no soft warning riding along, so an approved line has nothing to snapshot.
const HARD_ALONE = ":(){ :|:& };:";
const SOFT = "git reset --hard HEAD";

function setup(over: Partial<OutboundPipelineDeps> = {}) {
  const order: string[] = [];
  const prepared: unknown[][] = [];
  const released: SnapshotOutcome[][] = [];
  const outcomes: SnapshotOutcome[] = [{ status: "nothing", action: "reset_hard", trigger: "t", detail: "d" }];
  const deps: OutboundPipelineDeps = {
    checkRunaway: () => { order.push("runaway"); return null; },
    prepareSnapshots: async (...a) => { order.push("prepare"); prepared.push(a); return outcomes; },
    releaseOutcomes: (o) => { order.push("release"); released.push(o); },
    stillCurrent: () => { order.push("stillCurrent"); return true; },
    ...over,
  };
  return { deps, order, prepared, released, outcomes };
}

const line = (probe: string, over: Partial<OutboundLine> = {}): OutboundLine => ({
  sessionId: "s1", probe, written: probe, projectPath: PROJECT, auth: createAuthorization(), ...over,
});

describe("runOutboundPipeline", () => {
  it("a HARD hit stops before partition, runaway and snapshot", async () => {
    const t = setup();
    const v = await runOutboundPipeline(t.deps, line(HARD));
    expect(v.kind).toBe("hard");
    expect(t.order).toEqual([]);
  });

  it("an approved HARD line passes and is not snapshotted for its HARD hit", async () => {
    const t = setup();
    const v = await runOutboundPipeline(t.deps, line(HARD_ALONE, { hardApproved: true }));
    expect(v.kind).toBe("pass");
    expect(t.order).not.toContain("prepare");
  });

  it("a runaway refusal happens before any snapshot", async () => {
    const t = setup({ checkRunaway: () => "cap" });
    const v = await runOutboundPipeline(t.deps, line(SOFT));
    expect(v).toEqual({ kind: "runaway", reason: "cap" });
    expect(t.order).toEqual([]);
  });

  it("soft warnings snapshot the written text against the session checkout", async () => {
    const t = setup();
    const v = await runOutboundPipeline(t.deps, line(SOFT, { written: "written text", projectPath: "/checkout" }));
    expect(v.kind).toBe("pass");
    expect(t.prepared).toEqual([["s1", "written text", "/checkout"]]);
    if (v.kind === "pass") {
      expect(v.warn.length).toBeGreaterThan(0);
      expect(v.snapshots).toBe(t.outcomes);
    }
  });

  it("no warnings, no snapshot pass", async () => {
    const t = setup();
    const v = await runOutboundPipeline(t.deps, line("ls -la"));
    expect(v).toEqual({ kind: "pass", warn: [], authorized: [], snapshots: [] });
    expect(t.prepared).toEqual([]);
  });

  it("authorized warnings still snapshot", async () => {
    const auth = createAuthorization();
    authorizeInstruction(auth, "go ahead and run git reset --hard HEAD", PROJECT);
    const t = setup();
    const v = await runOutboundPipeline(t.deps, line(SOFT, { auth }));
    expect(v.kind).toBe("pass");
    if (v.kind === "pass") {
      expect(v.authorized.length).toBeGreaterThan(0);
      expect(v.warn).toHaveLength(0);
    }
    expect(t.order).toContain("prepare");
  });

  it("a target gone after the snapshot releases what was taken and returns gone", async () => {
    const t = setup({ stillCurrent: () => false });
    const v = await runOutboundPipeline(t.deps, line(SOFT));
    expect(v).toEqual({ kind: "gone" });
    expect(t.released).toEqual([t.outcomes]);
  });

  it("pathText defaults to probe", async () => {
    const t = setup();
    const withDefault = await runOutboundPipeline(t.deps, line("cat /etc/passwd > /tmp/x; rm /etc/hosts"));
    const explicit = await runOutboundPipeline(setup().deps, line("cat /etc/passwd > /tmp/x; rm /etc/hosts", {
      pathText: "cat /etc/passwd > /tmp/x; rm /etc/hosts",
    }));
    expect(withDefault).toEqual(explicit);
    const blind = await runOutboundPipeline(setup().deps, line("rm /etc/hosts", { pathText: "nothing here" }));
    const seen = await runOutboundPipeline(setup().deps, line("rm /etc/hosts"));
    expect(blind.kind === "pass" && blind.warn).toEqual([]);
    expect(seen.kind === "pass" && seen.warn.length).toBe(1);
  });

  it("order: floor, runaway, snapshot, presence", async () => {
    const t = setup();
    await runOutboundPipeline(t.deps, line(SOFT));
    expect(t.order).toEqual(["runaway", "prepare", "stillCurrent"]);
  });
});
