import { expect, test } from "bun:test";
import { buildLeadInstructions } from "../src/lead-instructions";

test("the tool line matches the names passed in", () => {
  const text = buildLeadInstructions(["get_state", "create_task"]);
  expect(text).toContain("- Use the antgrid_lead tools: get_state, create_task.");
  expect(text).not.toContain("{tools}");
});

test("the text names no removed tool", () => {
  const text = buildLeadInstructions(["get_state"]);
  for (const name of ["get_worker", "add_allowed_command", "move_task", "pause_task", "resume_task", "cancel_task",
    "rename_task", "drop_goal", "give_back", "get_history", "get_changes", "update_plan", "set_now", "bind_message"]) {
    expect(text).not.toContain(name);
  }
});

test("the text carries no template residue", () => {
  const text = buildLeadInstructions(["get_state"]);
  expect(text).not.toContain("\r");
  expect(text).not.toContain("`");
  expect(text).not.toContain("${");
});

test("rejects an empty or malformed tool list", () => {
  expect(() => buildLeadInstructions([])).toThrow();
  expect(() => buildLeadInstructions(["a.b"])).toThrow();
});

// Special cases pile up one at a time; a new one should replace or sharpen a principle, not extend the list.
test("the text stays short enough to be read as principles", () => {
  expect(buildLeadInstructions(["get_state"]).length).toBeLessThan(18_500);
});
