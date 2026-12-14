// Screens are Kimi Code's own startup dialogs as rendered in a PTY (2.8.1
// regular mode, 2.9.0 fullscreen, 2.10.0 pickers at 44 columns), matched the
// way bridge/src/submit-gate.ts matches them: any declared prompt as a
// substring of one visible row.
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

// Shown once per home when tui.toml pins tui_mode = "regular". Enter rewrites
// tui.toml to fullscreen and the held line is gone.
const FULLSCREEN_PICKER_2_10 = `
 ──────────────────────────────────────────
  Fullscreen mode is here
  ↑↓ navigate · Enter select · Esc cancel

  Kimi Code CLI now officially supports
  fullscreen mode. Switch to get mouse
  support and a tidier transcript.

   ❯ Switch to fullscreen
     Keep regular mode ← current
     Change it anytime in /settings → TUI
     mode

 ──────────────────────────────────────────
 Never Ask  example-model  …/project`;

// Shown while the model catalog names an upgrade for the current model that
// model-migrations.json has not acknowledged. Enter switches the model and
// saves it as default_model in config.toml.
const MIGRATION_PICKER_2_10 = `
 ──────────────────────────────────────────
  Model migration available
  ↑↓ navigate · Enter select · Esc cancel

  Example migration notice.

   ❯ Switch to example-model-2
     Keep current model ← current

 ──────────────────────────────────────────
 Never Ask  example-model  …/project`;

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

// The notices 2.9+ prints beside the composer are not choices.
const COMPOSER_WITH_NOTICES_2_10 = `
 ✦ Example will be retired on 2026-12-31 - Switch models before then
   Run /model and select another available model

   No session yet — one will be created on your first message.

   Kimi Code now starts in fullscreen by default.
   To keep the conversation in your terminal's scrollback, choose Regular in /settings → TUI mode.
 ╭────────────────────────────────────────╮
 │ >                                      │
 ╰────────────────────────────────────────╯
 Never Ask  example-model  …/project`;

describe("kimi startup prompts", () => {
  it("holds submits behind the trust dialog before 2.9", () => {
    expect(showsStartupPrompt(TRUST_2_8)).toBe(true);
  });

  it("holds submits behind the renamed trust dialog from 2.9", () => {
    expect(showsStartupPrompt(TRUST_2_9)).toBe(true);
  });

  it("holds submits behind the fullscreen-mode picker", () => {
    expect(showsStartupPrompt(FULLSCREEN_PICKER_2_10)).toBe(true);
  });

  it("holds submits behind the model-migration picker", () => {
    expect(showsStartupPrompt(MIGRATION_PICKER_2_10)).toBe(true);
  });

  it("does not hold submits at the composer", () => {
    expect(showsStartupPrompt(COMPOSER)).toBe(false);
    expect(showsStartupPrompt(COMPOSER_WITH_NOTICES_2_10)).toBe(false);
  });
});
