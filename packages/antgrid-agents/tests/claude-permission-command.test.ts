import { expect, test } from "bun:test";
import { ClaudeDriver } from "../src/agents/claude-code/chat-backend";

function make(lead?: boolean) {
  const sent: any[] = [];
  let canUseTool!: any;
  const q: any = Object.assign((async function* () {})(), {
    close() {}, supportedModels: async () => [], supportedCommands: async () => [], initializationResult: async () => ({}),
  });
  const driver = new ClaudeDriver({
    sessionId: "s1",
    sendMessage: (m) => sent.push(m),
    ...(lead ? { lead: { onReadOnlyViolation: () => {} } } : {}),
    spawn: (a) => { canUseTool = a.canUseTool; return { query: q, controller: { push: () => {}, end: () => {}, isEnded: () => false } }; },
  });
  return { driver, sent, call: (...a: unknown[]) => canUseTool(...a) };
}

const permissionFrame = (sent: any[]) => sent.find((m) => m.type === "agent:permission-request");

test("claude Bash prompt carries the command", async () => {
  const h = make();
  await h.driver.start();
  void h.call("Bash", { command: "bun test" }, { toolUseID: "t1" });
  const req = permissionFrame(h.sent);
  expect(req.command).toBe("bun test");
  expect(req.commandExact).toBe(true);
  expect("cwd" in req).toBe(false);
  await h.driver.dispose();
});

test("claude multi-line Bash is not exact", async () => {
  const h = make();
  await h.driver.start();
  void h.call("Bash", { command: "a\nb" }, { toolUseID: "t2" });
  expect(permissionFrame(h.sent).commandExact).toBe(false);
  await h.driver.dispose();
});

test("claude Edit prompt carries no command", async () => {
  const h = make();
  await h.driver.start();
  void h.call("Edit", { file_path: "x" }, { toolUseID: "t3" });
  const req = permissionFrame(h.sent);
  expect(req).toBeDefined();
  expect("command" in req).toBe(false);
  await h.driver.dispose();
});

test("a lead Bash call is a card with the command, and a file-changing tool is denied", async () => {
  const h = make(true);
  await h.driver.start();
  void h.call("Bash", { command: "ls" }, { toolUseID: "t4" });
  const req = permissionFrame(h.sent);
  expect(req.command).toBe("ls");
  expect(req.options.map((o: any) => o.kind)).toEqual(["allow_once", "reject"]);
  await expect(h.call("Edit", { file_path: "a" }, { toolUseID: "t5" })).resolves.toEqual({ behavior: "deny", message: "The orchestrator cannot use this tool." });
  await h.driver.dispose();
});

test("claude PowerShell prompt carries the command and its shell", async () => {
  const h = make();
  await h.driver.start();
  void h.call("PowerShell", { command: "bun run check", description: "x" }, { toolUseID: "p1" });
  const req = permissionFrame(h.sent);
  expect(req.command).toBe("bun run check");
  expect(req.commandExact).toBe(true);
  expect(req.commandShell).toBe("powershell");
  expect("cwd" in req).toBe(false);
  await h.driver.dispose();
});

test("claude Bash prompt names the posix shell", async () => {
  const h = make();
  await h.driver.start();
  void h.call("Bash", { command: "bun test" }, { toolUseID: "b1" });
  expect(permissionFrame(h.sent).commandShell).toBe("posix");
  await h.driver.dispose();
});

test("claude multi-line PowerShell is not exact", async () => {
  const h = make();
  await h.driver.start();
  void h.call("PowerShell", { command: "a\nb" }, { toolUseID: "p2" });
  expect(permissionFrame(h.sent).commandExact).toBe(false);
  await h.driver.dispose();
});

test("claude PowerShell with a non-string command carries no command or shell", async () => {
  const h = make();
  await h.driver.start();
  void h.call("PowerShell", { command: 5 }, { toolUseID: "p3" });
  const req = permissionFrame(h.sent);
  expect("command" in req).toBe(false);
  expect("commandShell" in req).toBe(false);
  await h.driver.dispose();
});

test("a lead PowerShell call is a card with its shell", async () => {
  const h = make(true);
  await h.driver.start();
  void h.call("PowerShell", { command: "ls" }, { toolUseID: "p4" });
  const req = permissionFrame(h.sent);
  expect(req.commandShell).toBe("powershell");
  expect(req.options.map((o: any) => o.kind)).toEqual(["allow_once", "reject"]);
  await h.driver.dispose();
});
