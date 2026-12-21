// Screens are Mistral Vibe 3.2.7's own sign-in migration views, laid out as
// its client-e2e goldens render them (client-e2e/goldens/oidc_migration at
// v3.2.7; vibe/cli-rust/src/ui/oidc_migration.rs word-wraps the note to the
// box's inner width), matched the way bridge/src/submit-gate.ts matches them:
// any declared prompt as a substring of one visible row.
import { describe, expect, it } from "bun:test";
import { agentSpec } from "../src/agents/registry";

const prompts = agentSpec("mistral-vibe")?.startupPrompts ?? [];
const showsStartupPrompt = (screen: string) =>
  screen.split("\n").some((row) => prompts.some((prompt) => row.includes(prompt)));

// 3.2.5+, for a legacy Vibe API key once the server rolls the migration out
// as forced. It replaces the composer, ignores typed text, and Enter starts a
// browser sign-in, so a released submit is dropped and opens a sign-in page.
const FORCED_SIGN_IN = `
              Mistral Vibe v9.9.9
              example-model[medium] · Pro
              Type /help for more information
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ Sign in with your Mistral account                                                                                    │
│                                                                                                                      │
│ Legacy Vibe API keys are retiring — press Enter to sign in with your Mistral account.                                │
│                                                                                                                      │
│  Sign in now — Sign in with your browser or device code                                                              │
│                                                                                                                      │
│ Enter sign in  Ctrl+C quit                                                                                           │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
/workspace/project                                                                                     ctx        0/600k`;

const FORCED_SIGN_IN_44 = `
┌──────────────────────────────────────────┐
│ Sign in with your Mistral account        │
│                                          │
│ Legacy Vibe API keys are retiring —      │
│ press Enter to sign in with your Mistral │
│ account.                                 │
│                                          │
│  Sign in now — Sign in with your browser │
│                                          │
│ Enter sign in  Ctrl+C quit               │
└──────────────────────────────────────────┘
/workspace/project       ctx        0/600k`;

// What Enter on either migration prompt opens while the browser sign-in runs.
const SIGNING_IN = `
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ Switching to Mistral account sign-in                                                                                 │
│                                                                                                                      │
│ Open: https://auth.example.com/device                                                                                │
│ Code: ABCD-1234                                                                                                      │
│                                                                                                                      │
│ Waiting for authorization...                                                                                         │
│                                                                                                                      │
│ c copy  Esc cancel                                                                                                   │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
/workspace/project                                                                                     ctx        0/600k`;

// The soft offer needs no hold: typing dismisses it and the text lands in the
// composer (client-e2e/scenarios/oidc_migration/prompt_typing_dismisses.py).
// Its pay-as-you-go note opens with the forced prompt's title, which is why
// the forced prompt is held on its own note instead.
const SOFT_OFFER = `
┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ Switch to Mistral account sign-in                                                                                    │
│                                                                                                                      │
│ Sign in with your Mistral account so we can deliver remote control and other upcoming features.                      │
│                                                                                                                      │
│  Switch now — Sign in with your browser or device code                                                               │
│                                                                                                                      │
│ Enter select  Esc later                                                                                              │
└──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
/workspace/project                                                                                     ctx        0/600k`;

const COMPOSER = `
              Mistral Vibe v9.9.9
              example-model · Pro
              Type /help for more information
──────────────────────────────────────────────────────────────────────────────────────────────────────── accept edits ─
>
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
← sessions · /workspace/project                                                                        ctx        0/202k`;

describe("mistral-vibe startup prompts", () => {
  it("holds submits behind the forced sign-in migration", () => {
    expect(showsStartupPrompt(FORCED_SIGN_IN)).toBe(true);
    expect(showsStartupPrompt(FORCED_SIGN_IN_44)).toBe(true);
  });

  it("holds submits while the migration sign-in is running", () => {
    expect(showsStartupPrompt(SIGNING_IN)).toBe(true);
  });

  it("does not hold submits behind the dismissible migration offer or at the composer", () => {
    expect(showsStartupPrompt(SOFT_OFFER)).toBe(false);
    expect(showsStartupPrompt(COMPOSER)).toBe(false);
  });
});
