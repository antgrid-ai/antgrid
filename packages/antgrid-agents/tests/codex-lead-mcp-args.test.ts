import { afterEach, expect, test } from "bun:test";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { codexLeadMcpArgs, LEAD_MCP_ENV_VARS, inject as codex } from "../src/agents/codex/mcp";
import { inject as claude } from "../src/agents/claude-code/mcp";
import type { McpInjectCtx } from "../src/agents/types";

const command = { binary: "C:\\b\\antgrid.exe", preargs: ["mcp"] };

test("antgrid_lead forwards exactly LEAD_MCP_ENV_VARS", () => {
  expect(codexLeadMcpArgs({ command, toolNames: ["get_state", "create_task"] })).toEqual([
    "-c", 'mcp_servers.antgrid_lead.command="C:/b/antgrid.exe"',
    "-c", 'mcp_servers.antgrid_lead.args=["mcp"]',
    "-c", 'mcp_servers.antgrid_lead.env_vars=["ANTGRID_API_PORT","ANTGRID_TERMINAL_ID","ANTGRID_LEAD_SECRET","ANTGRID_MCP_PROFILE"]',
    "-c", 'mcp_servers.antgrid_lead.tools.get_state.approval_mode="approve"',
    "-c", 'mcp_servers.antgrid_lead.tools.create_task.approval_mode="approve"',
  ]);
});

test("Memory is rendered for the lead only when given, with the run id it needs and its three tools approved", () => {
  const memory = { command: { binary: "C:\\b\\antgrid.exe", preargs: ["memory-mcp"] } };
  const args = codexLeadMcpArgs({ command, toolNames: ["get_state"] }, memory);
  expect(args.slice(8)).toEqual([
    "-c", 'mcp_servers.antgrid-memory.command="C:/b/antgrid.exe"',
    "-c", 'mcp_servers.antgrid-memory.args=["memory-mcp"]',
    "-c", 'mcp_servers.antgrid-memory.env_vars=["ANTGRID_API_PORT","ANTGRID_TERMINAL_ID","ANTGRID_RUN_ID"]',
    "-c", 'mcp_servers.antgrid-memory.tools.memory_search.approval_mode="approve"',
    "-c", 'mcp_servers.antgrid-memory.tools.memory_get.approval_mode="approve"',
    "-c", 'mcp_servers.antgrid-memory.tools.memory_save.approval_mode="approve"',
  ]);
  expect(codexLeadMcpArgs({ command, toolNames: ["get_state"] }).join(" ")).not.toContain("antgrid-memory");
  expect(args.join(" ")).not.toContain("mcp_servers.antgrid.");
});

test("rejects a tool name that could split the key path", () => {
  expect(() => codexLeadMcpArgs({ command, toolNames: ["a.b"] })).toThrow();
});

test("LEAD_MCP_ENV_VARS carries no run id", () => {
  expect(LEAD_MCP_ENV_VARS as readonly string[]).not.toContain("ANTGRID_RUN_ID");
});

const dirs: string[] = [];
afterEach(() => { for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true }); });

test("the shared servers forward the worker profile marker", () => {
  const abDir = mkdtempSync(join(tmpdir(), "antgrid-lead-mcp-"));
  dirs.push(abDir);
  const ctx: McpInjectCtx = { abDir, mcpCommand: command, memoryMcpCommand: { binary: command.binary, preargs: ["memory-mcp"] } };
  expect(codex(ctx).args).toContain('mcp_servers.antgrid.env_vars=["ANTGRID_API_PORT","ANTGRID_TERMINAL_ID","ANTGRID_RUN_ID","ANTGRID_MCP_PROFILE"]');
  claude(ctx);
  const servers = JSON.parse(readFileSync(join(abDir, "mcp", "claude.json"), "utf8")).mcpServers;
  expect(servers.antgrid.env.ANTGRID_MCP_PROFILE).toBe("${ANTGRID_MCP_PROFILE}");
  expect(servers["antgrid-memory"].env.ANTGRID_MCP_PROFILE).toBe("${ANTGRID_MCP_PROFILE}");
});
