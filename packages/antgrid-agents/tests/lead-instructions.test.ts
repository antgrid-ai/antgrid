import { expect, test } from "bun:test";
import { buildLeadInstructions, LEAD_INSTRUCTIONS_VERSION } from "../src/lead-instructions";

test("the tool line matches the names passed in", () => {
  const text = buildLeadInstructions(["get_state", "create_task"]);
  expect(text).toContain("- Use the antgrid_lead tools: get_state, create_task.");
  expect(text).not.toContain("{tools}");
});

test("the text names no removed tool", () => {
  const text = buildLeadInstructions(["get_state"]);
  for (const name of ["get_worker", "add_allowed_command", "move_task", "pause_task", "resume_task", "cancel_task",
    "rename_task", "drop_goal", "give_back", "get_history", "get_changes", "undo"]) {
    expect(text).not.toContain(name);
  }
});

test("the text is the contract text", () => {
  const text = buildLeadInstructions(["get_state"]);
  expect(text.startsWith("You are the project lead for this repository in Antgrid.")).toBe(true);
  expect(text.endsWith("- Never try to get around a refusal from a tool. Read its message and follow it.")).toBe(true);
  expect(text).not.toContain("\r");
  expect(text).not.toContain("`");
  expect(text).not.toContain("${");
  expect(LEAD_INSTRUCTIONS_VERSION).toBe(1);
});

test("rejects an empty or malformed tool list", () => {
  expect(() => buildLeadInstructions([])).toThrow();
  expect(() => buildLeadInstructions(["a.b"])).toThrow();
});
