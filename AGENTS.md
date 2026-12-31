# AGENTS.md

Antgrid is an IDE for running coding agents (Claude Code, Codex and others), with
fully encrypted remote control from a phone or another computer. It is pre-release,
working towards v1.

| Component | Path | Stack | What it does |
|---|---|---|---|
| Bridge | `bridge/` | TypeScript, Bun | Runs on the dev machine: terminals, agents, git, files, previews |
| App | `app/` | Flutter, Riverpod | Desktop and mobile UI |
| Relay | `relay/` | TypeScript, Bun | Central WebSocket: authentication, presence, policy, encrypted push. Never sees a readable payload |
| Web | `web/` | TypeScript, Hono, Postgres | Accounts, licensing, device tokens |
| Packages | `packages/` | TypeScript, Dart | Shared code, listed in `docs/architecture.md` |

**Read the `AGENTS.md` in the directory you are changing before you edit there.** Not every
tool loads it for you. The full list is at the end of this file.

## Commands

One `bun install` at the root covers every workspace except `aspire/`, which has its own
lockfile. Workspace names are not directory names: `antgrid-bridge`, `antgrid-relay`,
`antgrid-web`, `antgrid-wire`, `antgrid-agents`, `antgrid-evals`, and `@antgrid/integrations`
for `bridge/integrations`.

```bash
bun run --filter antgrid-bridge test            # also antgrid-relay, antgrid-web (needs Postgres)
bun run --filter antgrid-bridge test:parallel   # same tests, much faster; rerun a failed file alone
cd bridge && bun test tests/<name>.test.ts      # one file, from inside its workspace
npm run typecheck                               # every TypeScript workspace
cd app && flutter test                          # add -j 2 when other sessions share the machine
cd packages/antgrid_relay_client && dart test
npm run check:font-tokens                       # after UI changes in app/
npm run dup-check                               # duplicate code; dup-check:tests for tests. Not in CI
npm run sym -- <Symbol>                         # find a symbol across the repo
```

Run the suites for what you changed; `DEVELOPMENT.md` (Testing) says which. Setup, running
the stack and build traps are there too, and `docs/commands.md` has the rest. A debug app
talks to staging unless you override its URLs (Trap 5).

**Dart analysis:** use the Dart MCP tool `analyze_files` while you work, then `flutter analyze`
once as the gate. `analyze_files` reports errors only, so its "No errors" is not the gate.

## Never

- **Never run `bun test` from the repo root.** It also runs `evals/`, which starts real agents
  and relays. Use the commands above.
- **Never run two `flutter analyze` or `dart analyze` at once**, in any session. The second hangs
  forever with no output. Starting the Dart MCP server takes the same lock; calling one that is
  already running does not.
- **Never add a plaintext payload path.** Payloads leave the machine only over authenticated Iroh
  connections to an endpoint ID from the authorization snapshot (`acceptPeer`,
  `bridge/src/peer/native-host-connection.ts`). QUIC/TLS between those endpoints is the
  confidentiality layer. The one plaintext path is the token-gated `127.0.0.1` listener
  (`bridge/src/local-listener.ts`), and it stays on loopback. Push encryption
  (`bridge/src/push/seal.ts`) and central hello signing are separate and still mandatory; the
  relay never holds push decryption keys.
- **Never weaken the remote command gate.** A phone may drive a project only when all three hold:
  its account is trusted, the machine's remote-access switch is on (`remote-access-policy.ts`, the
  only authorization store; off by default), and the project is in the host's catalog
  (`seenProjects` in `host-server.ts`). That lookup and `isSafeProjectId` are the only limit on
  which project a phone may name, so they are not redundant. Loopback callers are exempt on
  purpose (`remoteFrameAllowed()` in `agent-core.ts`).
- **Never use raw Material widgets in the app.** Every surface is Carbon; see `app/AGENTS.md`.

## Ask first

- Creating a dev worktree. When asked, use `npm run worktree`, never raw `git worktree add`, which
  leaves the checkout without dependencies or `.env`. (Worktrees the product makes for users'
  sessions are a different thing.)
- Any new difference from Carbon, and any change to `packages/carbon_flutter`.

## Conventions

- **Validate with Zod v4**: every message type and config schema.
- **A new message type has five parts**: schema in `bridge/src/protocol.ts`, the `AbMessageSchema`
  union, the `KNOWN_TYPES` set, the exported type, and a case in `handleAbMessage`
  (`bridge/src/agent-core.ts`). Miss one and it fails silently.
- **Anything that reads or writes the working tree resolves from the session's checkout**, never
  the project path, because an isolated session runs in its own git worktree. Its message type also
  goes in `CHECKOUT_VARIABLE_MESSAGE_TYPES` (`bridge/src/protocol.ts`) and in the hand-written copy
  `kCheckoutVariableMessageTypes` (`app/lib/project/project_message_classification.dart`).
  `lead:*` and session-bus frames never go there: they name a task or a session, and the bridge
  resolves the checkout.
- **Users see "Orchestrator"; code, wire and docs say `lead`.** It is read-only by instruction, not
  by construction, and Antgrid does not judge the commands its workers run. Read
  `bridge/src/lead/AGENTS.md` before changing what it or a worker may do.
- **Keep the Windows, macOS and Linux branches all working** in code that differs by OS, such as
  shell detection, clipboard and process control.
- **All first-party source is MPL-2.0**, so code may move between components. Brand assets and
  third-party material keep their own terms (`LICENSING.md`).
- **Read `DESIGN.md` before changing UI in `app/` or `web/`.** Where it is silent, Carbon's own page
  decides. An existing screen that disagrees with it is a defect, not a precedent. An agreed
  difference is recorded there in the same change.
- **When you agree a feature spec or finish user-facing work, follow `docs/roadmap.md`.**

### Shell and git

The machine is Windows with PowerShell 5.1, where `&&` fails; prefer the Bash tool. In Bash, commit
with `-m` flags, one per paragraph, or `-F <file>` when the message has backticks, which Bash would
run. PowerShell here-strings (`@'...'@`) leave a stray `@` in the subject.

### Comments

Default to none; try a clearer name or a smaller function first. A comment explains why: intent, a
constraint, a tradeoff, a workaround with its source, or something a later edit could silently
break. Never restate the code, narrate the change, refer to the conversation, or leave code
commented out. Use `TODO(owner):` only for lasting follow-ups.

## Where to read more

| Changing | Read |
|---|---|
| Bridge | `bridge/AGENTS.md` |
| Orchestrator and its workers | `bridge/src/lead/AGENTS.md` |
| Messages between agent sessions | `bridge/src/session-bus/AGENTS.md` |
| Isolated sessions, checkouts, setup | `bridge/src/worktrees/AGENTS.md` |
| App | `app/AGENTS.md`, `DESIGN.md` |
| App's relay and peer client | `packages/antgrid_relay_client/AGENTS.md` |
| Relay | `relay/AGENTS.md` |
| Web | `web/AGENTS.md`, `DESIGN.md` |
| End-to-end tests | `evals/AGENTS.md` |
| Message flow, packages, `antgrid.yaml` | `docs/architecture.md` |

## Maintaining these files

Update an `AGENTS.md` in the same commit that makes it wrong. Before adding a line, check that:

- an agent could not learn it by reading the code;
- it will still be true in three months. Point to a symbol, file or command, never a count, a value
  or a full list;
- no test in that component's own suite fails when it is broken. If one does, the reason belongs in
  a comment at the code.

Keep rules short and put the reasoning in `docs/` or at the code. Codex joins the files from the root
down to where it starts and drops everything past 32 KB, so keep this file under 10 KB and each
component's under 20 KB. `codex debug prompt-input "hi"`, run in a directory, prints what it would get.
