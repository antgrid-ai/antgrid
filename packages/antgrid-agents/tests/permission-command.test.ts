import { expect, test } from "bun:test";
import { codexCommandText, shellCommandText } from "../src/structured/permission-command";
import { AgentPermissionRequestMessage } from "../src/payloads";

test("a single-line shell command is exact", () => {
  expect(shellCommandText("bun test")).toEqual({ command: "bun test", commandExact: true });
});

test("an embedded newline is never exact", () => {
  expect(shellCommandText("bun test\nrm -rf .")).toEqual({ command: "bun test\nrm -rf .", commandExact: false });
});

test("TAB is allowed, other control chars are not", () => {
  expect(shellCommandText("a\tb")?.commandExact).toBe(true);
  expect(shellCommandText("a\x1bb")?.commandExact).toBe(false);
});

test("an over-long command is truncated and not exact", () => {
  const r = shellCommandText("a".repeat(600));
  expect(r?.command.length).toBe(500);
  expect(r?.commandExact).toBe(false);
});

test("codex array command joins with spaces", () => {
  expect(codexCommandText(["git", "status", "--short"])).toEqual({ command: "git status --short", commandExact: true });
});

test("codex array with a quoted or spaced element is not commandExact", () => {
  expect(codexCommandText(["bash", "-lc", "echo hi"])).toEqual({ command: "bash -lc echo hi", commandExact: false });
});

test("non-string input yields nothing", () => {
  expect(shellCommandText(undefined)).toBeUndefined();
  expect(shellCommandText("  ")).toBeUndefined();
  expect(codexCommandText([])).toBeUndefined();
  expect(codexCommandText([1])).toBeUndefined();
});

test("the payload schema accepts and caps the new fields", () => {
  const base = { type: "agent:permission-request", sessionId: "s", permissionId: "p", title: "t", options: [] };
  const ok = AgentPermissionRequestMessage.parse({ ...base, command: "a".repeat(500), commandExact: true, cwd: "b".repeat(1000) });
  expect(ok.command?.length).toBe(500);
  expect(() => AgentPermissionRequestMessage.parse({ ...base, command: "a".repeat(501) })).toThrow();
  expect(() => AgentPermissionRequestMessage.parse({ ...base, cwd: "b".repeat(1001) })).toThrow();
});

test("the payload schema accepts only known shells", () => {
  const base = { type: "agent:permission-request", sessionId: "s", permissionId: "p", title: "t", options: [] };
  expect(AgentPermissionRequestMessage.parse({ ...base, commandShell: "posix" }).commandShell).toBe("posix");
  expect(AgentPermissionRequestMessage.parse({ ...base, commandShell: "powershell" }).commandShell).toBe("powershell");
  expect(() => AgentPermissionRequestMessage.parse({ ...base, commandShell: "cmd" })).toThrow();
});
