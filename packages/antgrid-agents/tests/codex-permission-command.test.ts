import { describe, expect, it } from "bun:test";
import { CodexDriver, type CodexEndpoint } from "../src/agents/codex/chat-backend";

function setup() {
  const requests = new Map<string, (p: any, id: number) => unknown>();
  const sent: any[] = [];
  const endpoint: CodexEndpoint = {
    request: async () => ({}),
    notify: () => {},
    onNotification: () => {},
    onRequest: (m, h) => { requests.set(m, h as any); },
    onClose: () => {},
    dispose: () => {},
  };
  new CodexDriver({ sessionId: "s", endpoint, sendMessage: (m) => sent.push(m), cwd: "/p" });
  const ask = (method: string, params: unknown) => {
    void requests.get(method)!(params, 1);
    return sent.filter((m) => m.type === "agent:permission-request").at(-1)!.payload ?? sent.at(-1);
  };
  return { ask, sent };
}

function frame(m: any) {
  return m.payload ?? m;
}

describe("codex permission command fields", () => {
  it("codex string command fills command, exactness and cwd", () => {
    const { ask } = setup();
    const f = frame(ask("item/commandExecution/requestApproval", { itemId: "i", command: "bun test", cwd: "/w" }));
    expect(f.command).toBe("bun test");
    expect(f.commandExact).toBe(true);
    expect(f.cwd).toBe("/w");
    expect(f.title).toBe("Run command?");
    expect(f.detail).toBe("bun test");
  });

  it("codex array command joins with spaces", () => {
    const { ask } = setup();
    const f = frame(ask("item/commandExecution/requestApproval", { itemId: "i", command: ["git", "status"] }));
    expect(f.command).toBe("git status");
    expect(f.commandExact).toBe(true);
    expect(f.title).toBe("Run command?");
    expect(f.detail).toBe("git status");
  });

  it("stdin input is not a command", () => {
    const { ask } = setup();
    const f = frame(ask("item/commandExecution/requestApproval", { itemId: "i", kind: "writeStdin", command: "y", cwd: "/w" }));
    expect("command" in f).toBe(false);
    expect("commandExact" in f).toBe(false);
    expect("cwd" in f).toBe(false);
  });

  it("an unusable cwd drops the command", () => {
    const { ask } = setup();
    const f = frame(ask("item/commandExecution/requestApproval", { itemId: "i", command: "ls", cwd: "x".repeat(1001) }));
    expect("command" in f).toBe(false);
    expect("cwd" in f).toBe(false);
  });

  it("a network approval is never matched", () => {
    const { ask } = setup();
    const f = frame(ask("item/commandExecution/requestApproval", {
      itemId: "i", command: "bun test", cwd: "/w", networkApprovalContext: { host: "127.0.0.1", protocol: "http" },
    }));
    expect("command" in f).toBe(false);
    expect("commandExact" in f).toBe(false);
    expect("cwd" in f).toBe(false);
  });

  it("an additional-permissions approval is never matched", () => {
    const { ask } = setup();
    for (const extra of [
      { additionalPermissions: { network: { enabled: true } } },
      { proposedNetworkPolicyAmendments: [] },
      { environmentId: "remote-1" },
    ]) {
      const f = frame(ask("item/commandExecution/requestApproval", { itemId: "i", command: "git status", cwd: "/w", ...extra }));
      expect("command" in f).toBe(false);
      expect("commandExact" in f).toBe(false);
      expect("cwd" in f).toBe(false);
    }
  });

  it("the local environment tag Codex puts on every request still matches", () => {
    const { ask } = setup();
    const f = frame(ask("item/commandExecution/requestApproval", { itemId: "i", command: "git status", cwd: "/w", environmentId: "local" }));
    expect(f.command).toBe("git status");
    expect(f.commandExact).toBe(true);
    expect(f.cwd).toBe("/w");
  });

  it("codex file-change prompt carries no command", () => {
    const { ask } = setup();
    const f = frame(ask("item/fileChange/requestApproval", { itemId: "i" }));
    expect("command" in f).toBe(false);
    expect("commandExact" in f).toBe(false);
    expect("cwd" in f).toBe(false);
  });
});
