// Screens are Kimi Code's own trust dialog as rendered in a PTY (2.8.1 regular
// mode, 2.9.0 fullscreen), matched the way bridge/src/submit-gate.ts matches
// them: any declared prompt as a substring of one visible row.
import { describe, expect, it } from "bun:test";
import { agentSpec } from "../src/agents/registry";

const prompts = agentSpec("kimi")?.startupPrompts ?? [];
const showsStartupPrompt = (screen: string) =>
  screen.split("\n").some((row) => prompts.some((prompt) => row.includes(prompt)));

const TRUST_2_8 = `
 ──────────────────────────────────────────────────────────────
  Trust this folder?
  ↑↓ navigate · Enter select · Esc exit

  /workspace/project

  No project integrations or instructions to activate.

  Trust is remembered for this folder, including future project config changes.
  Tool approvals follow your permission settings.

   ❯ Trust and continue
     Exit
 ──────────────────────────────────────────────────────────────`;

// 2.9.0 renamed the dialog when trust moved to the git project, so a
// worktree of a trusted repository no longer asks at all.
const TRUST_2_9 = `
 ──────────────────────────────────────────────────────────────
  Trust this project?
  ↑↓ navigate · Enter select · Esc exit

  /workspace/project

  No project integrations or instructions to activate.

  Trust is remembered for this project, including future project config changes.
  Tool approvals follow your permission settings.

   ❯ Trust and continue
     Exit
 ──────────────────────────────────────────────────────────────`;

const COMPOSER = `
 ╭──────────────────────────────────────────────────────────────╮
 │  Welcome to Kimi Code!                                       │
 │  Directory: /workspace/project                               │
 │  Model:     example-model                                    │
 ╰──────────────────────────────────────────────────────────────╯
   No session yet — one will be created on your first message.
 ╭──────────────────────────────────────────────────────────────╮
 │ >                                                            │
 ╰──────────────────────────────────────────────────────────────╯
 context: 0% (0/31.3k)  example-model  …/workspace/project  main`;

describe("kimi startup prompts", () => {
  it("holds submits behind the trust dialog before 2.9", () => {
    expect(showsStartupPrompt(TRUST_2_8)).toBe(true);
  });

  it("holds submits behind the renamed trust dialog from 2.9", () => {
    expect(showsStartupPrompt(TRUST_2_9)).toBe(true);
  });

  it("does not hold submits at the composer", () => {
    expect(showsStartupPrompt(COMPOSER)).toBe(false);
  });
});
