import { describe, expect, test } from "bun:test";
import { join } from "node:path";
import { buildChatSpawnAugment, buildLeadSpawnAugment } from "../../src/agent-core";
import { LeadRefusal } from "../../src/lead/contracts";

const lead = { mintToolSecret: (slot: string, run: string) => `secret:${slot}:${run}` };

describe("buildLeadSpawnAugment", () => {
  test("the lead augment has no args and exactly five env keys", () => {
    const aug = buildLeadSpawnAugment(lead, "slot1", 4321, "run1");
    expect(aug.args).toEqual([]);
    expect(Object.keys(aug.env).sort()).toEqual([
      "ANTGRID_ALERTS_TERMINAL_ID", "ANTGRID_API_PORT", "ANTGRID_LEAD_SECRET", "ANTGRID_MCP_PROFILE", "ANTGRID_TERMINAL_ID",
    ]);
    expect(aug.env.ANTGRID_MCP_PROFILE).toBe("lead");
    expect(aug.env.ANTGRID_API_PORT).toBe("4321");
  });

  test("the secret is minted for this slot and run, and without Memory the run id is not exported", () => {
    const aug = buildLeadSpawnAugment(lead, "slot1", 4321, "run1");
    expect(aug.env.ANTGRID_LEAD_SECRET).toBe("secret:slot1:run1");
    expect(aug.env).not.toHaveProperty("ANTGRID_RUN_ID");
    expect(aug.memoryRegistered).toBe(false);
    expect(aug.memoryWithheld).toBe(false);
  });

  test("with Memory on the launch, the run id is exported for the Memory server", () => {
    const aug = buildLeadSpawnAugment(lead, "slot1", 4321, "run1", { memory: true });
    expect(aug.env.ANTGRID_RUN_ID).toBe("run1");
    expect(aug.memoryRegistered).toBe(true);
    expect(aug.env.ANTGRID_MCP_PROFILE).toBe("lead");
  });

  test("lead augment refuses LEAD_NOT_OPEN without a port", () => {
    for (const args of [[null, "run1"], [4321, undefined]] as const) {
      try {
        buildLeadSpawnAugment(lead, "slot1", args[0], args[1]);
        throw new Error("expected a refusal");
      } catch (err) {
        expect(err).toBeInstanceOf(LeadRefusal);
        expect((err as LeadRefusal).code).toBe("LEAD_NOT_OPEN");
      }
    }
  });

  test("the lead profile always carries claudeConfigPath under the ab dir", async () => {
    const source = await Bun.file(join(import.meta.dir, "../../src/agent-core.ts")).text();
    expect(source).toContain('claudeConfigPath: join(abDir, "mcp", "claude-lead.json")');
  });

  test("a lead-owned chat augment carries ANTGRID_MCP_PROFILE=lead-worker", () => {
    const worker = buildChatSpawnAugment("claude-code", "w1", 4321, undefined, "run1", { leadWorker: true });
    expect(worker.env.ANTGRID_MCP_PROFILE).toBe("lead-worker");
    const plain = buildChatSpawnAugment("claude-code", "w1", 4321, undefined, "run1", { leadWorker: false });
    expect(plain.env).not.toHaveProperty("ANTGRID_MCP_PROFILE");
    expect(buildChatSpawnAugment("claude-code", "w1", 4321, undefined, "run1").env).not.toHaveProperty("ANTGRID_MCP_PROFILE");
  });
});
