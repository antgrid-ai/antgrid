import { describe, it, expect } from "bun:test";
import { StructuredAgentManager, type StructuredDriver } from "../src/structured/structured-manager";

function fakeDriver(overrides: Partial<StructuredDriver> = {}): StructuredDriver {
  return {
    start: async () => {}, prompt: async () => {}, cancel: async () => false, setConfig: () => {},
    resolvePermission: () => {}, resolveQuestion: () => {}, dispose: () => {},
    ...overrides,
  };
}

describe("applyWorkerMode", () => {
  it("reaches a registered driver", async () => {
    const seen: string[] = [];
    const mgr = new StructuredAgentManager({
      driverFactory: () => fakeDriver({ setWorkerMode: (m) => { seen.push(m); } }),
      sendMessage: () => {}, onAgentSession: () => {},
    });
    await mgr.startChat({ sessionId: "s1", tool: "claude-code" });
    mgr.applyWorkerMode("s1", "full");
    expect(seen).toEqual(["full"]);
  });

  it("reaches a driver whose start has not finished", async () => {
    const seen: string[] = [];
    let release!: () => void;
    const gate = new Promise<void>((r) => { release = r; });
    const mgr = new StructuredAgentManager({
      driverFactory: () => fakeDriver({ start: () => gate, setWorkerMode: (m) => { seen.push(m); } }),
      sendMessage: () => {}, onAgentSession: () => {},
    });
    const starting = mgr.startChat({ sessionId: "s1", tool: "claude-code" });
    mgr.applyWorkerMode("s1", "auto");
    release();
    await starting;
    expect(seen).toEqual(["auto"]);
  });

  it("ignores a driver without setWorkerMode and an unknown session", async () => {
    const mgr = new StructuredAgentManager({
      driverFactory: () => fakeDriver(), sendMessage: () => {}, onAgentSession: () => {},
    });
    await mgr.startChat({ sessionId: "s1", tool: "codex" });
    expect(() => mgr.applyWorkerMode("s1", "default")).not.toThrow();
    expect(() => mgr.applyWorkerMode("nope", "default")).not.toThrow();
  });
});
