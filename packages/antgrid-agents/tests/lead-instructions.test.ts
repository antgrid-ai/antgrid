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

test("the first instruction leaves files and method to the agent", () => {
  const text = buildLeadInstructions(["get_state"]);
  expect(text).toContain("Start one agent per task.");
  expect(text).toContain("Do not add files or a method of your own; the agent makes its own plan.");
  expect(text).not.toContain("files likely involved");
  expect(text).not.toContain("usually one or two");
});

test("a stall is answered with the lead's own levers", () => {
  const text = buildLeadInstructions(["get_state"]);
  expect(text).toContain("call update_plan to record what changes before you send to or start any agent");
  expect(text).toContain("Never tell the agent how to build it.");
  expect(text).not.toContain("different approach");
});

test("integrate and the plan ask for outcomes, not steps", () => {
  const text = buildLeadInstructions(["get_state"]);
  expect(text).toContain("the agent's branch must contain the latest base branch");
  expect(text).toContain("Antgrid merges only by fast-forward");
  expect(text).toContain("a plan of one step per goal that says what it delivers and in what order, not how to build it");
  expect(text).not.toContain("merge the base branch into its own branch");
  expect(text).not.toContain("a plan of a few steps per goal");
});

test("the text says the lead cannot push or open pull requests", () => {
  const text = buildLeadInstructions(["get_state"]);
  expect(text).toContain("- Neither you nor the agents can push, open pull requests or publish anything;");
});

test("the text covers questions, turn outcomes and the merge base", () => {
  const text = buildLeadInstructions(["get_state"]);
  expect(text).toContain("Each report says how the agent's turn ended.");
  expect(text).toContain("When an agent asks the user a question, Antgrid shows it to the user on a card and tells you.");
  expect(text).toContain("pass base with that branch and their words");
  expect(text).toContain("Leave the how to the agent.");
});
