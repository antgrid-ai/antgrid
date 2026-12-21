import { describe, it, expect } from "bun:test";
import { StructuredAgentManager, type StructuredDriver } from "../src/structured/structured-manager";

function makeManager(driver: Partial<StructuredDriver>) {
  const full: StructuredDriver = {
    start: async () => {},
    prompt: async () => {},
    cancel: async () => false,
    setConfig: () => {},
    resolvePermission: () => {},
    resolveQuestion: () => {},
    dispose: () => {},
    ...driver,
  };
  return new StructuredAgentManager({ driverFactory: () => full, sendMessage: () => {}, onAgentSession: () => {} });
}

describe("StructuredAgentManager.beginCompaction", () => {
  it("returns the driver's finished promise when it reports one", async () => {
    const finished = Promise.resolve();
    const manager = makeManager({ beginCompaction: () => ({ finished }) });
    await manager.startChat({ sessionId: "s1", tool: "claude-code" });
    expect((await manager.beginCompaction("s1")).finished).toBe(finished);
  });

  it("falls back to compact() for a driver with no end signal", async () => {
    let compacted = 0;
    const manager = makeManager({ compact: async () => { compacted++; } });
    await manager.startChat({ sessionId: "s1", tool: "codex" });
    expect(await manager.beginCompaction("s1")).toEqual({});
    expect(compacted).toBe(1);
  });

  it("rejects for a driver that cannot compact and for an unknown session", async () => {
    const manager = makeManager({});
    await manager.startChat({ sessionId: "s1", tool: "opencode" });
    await expect(manager.beginCompaction("s1")).rejects.toThrow("does not support compact");
    await expect(manager.compact("s1")).rejects.toThrow("does not support compact");
    await expect(manager.beginCompaction("nope")).rejects.toThrow("not started");
  });
});
