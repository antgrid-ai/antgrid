# AGENTS.md

This file provides guidance to Coding Agents (like Claude, Codex, etc) when working with code in this repository.

> Pre-release. Working towards v1.
> Do not create dev worktrees (`npm run worktree`) unless asked — this is about
> your own scratch checkouts, not the isolated-session worktrees the product
> manages for users.

> **Maintaining these files.** Governs the root file and every scoped
> `AGENTS.md` (`bridge/`, `app/`, `relay/`, `web/`,
> `packages/antgrid_relay_client/`); update one in the same commit that
> invalidates a fact. Two questions gate what may be written in one.
>
> **Will it be wrong after 3 months of normal work?** If yes, pin a pointer to
> its source of truth (a command like `flutter test`, a directory, or a symbol
> + file) instead of the value. Never counts, exhaustive lists, file-tree dumps
> or line numbers; if a command already reports a number, delete the number.
>
> **What fails today if someone breaks it?** If a test in that component's own
> suite fails, the reasoning is a comment at the code, not a paragraph every
> session pays for. Same-suite is the whole test: a Dart file is not in the
> bridge suite, an Android manifest is not in the Flutter suite.
>
> What survives both is what nothing catches — cross-cutting authoring rules
> (no test fails for code nobody has written yet), platform config no suite
> reads, rules about running the tests themselves, and invariants spanning two
> components so neither owns them.

## Project Overview

Antgrid is a modern agent-first IDE, focused as coding agent (Claude Code, Codex, etc.) command centre with remote control. Remote control is a fully encrypted platform for monitoring and controlling AI coding agents from mobile/desktop. All agent↔app payload traffic runs over native Iroh connections between two endpoint IDs the authorization snapshot names; QUIC/TLS 1.3 between those authorized endpoints is the confidentiality layer, with no app-layer sealing on top of it. The central WebSocket carries control frames and sealed bus blobs it cannot read; it never accepts a readable application payload.

The app should feel agent command centre, not a web dashboard. It prioritizes information density, fast scanning, and keyboard/gesture efficiency. The agent's terminal output is the primary view; files, git, and preview are supporting context.

| Component | Path | Stack | Role |
|---|---|---|---|
| **Bridge** | `bridge/` | TypeScript/Bun | Runs on dev machine: terminals (PTY), file watching, port scanning, HTTP tunneling. Entry: `src/index.ts`. |
| **Relay** | `relay/` | TypeScript/Bun | Central WebSocket control plane for authentication, presence, policy, heartbeat and encrypted push delivery. Never accepts a readable application payload; queues agents' sealed bus blobs it cannot open. Entry: `src/index.ts`. |
| **App** | `app/` | Flutter/Dart + Riverpod | Mobile/desktop UI: terminal viewer, file explorer, browser preview. |
| **Web** | `web/` | TS/Bun + Hono + Postgres | Licensing, subscriptions, OAuth device-flow, Ed25519 JWT minting, Better-Auth sign-in. Entry: `src/index.ts`. |

Shared packages in `packages/`: **`antgrid-agents`** (MPL-2.0 TypeScript agent contracts, built-in adapters, runtime and integration assets; bridge consumes its public exports), **`antgrid_relay_client`** (MPL-2.0 pure Dart central-control client plus the peer session protocol over an injected native `PeerLink`, no Flutter), **`antgrid_peer_transport`** (MPL-2.0 native transport and authorization leases, shared by app/CLI), **`antgrid_eval_client`** (E2E eval fixtures), **`carbon_flutter`** (MPL-2.0 independent Flutter implementation of the Carbon Design System with its own gallery in `example/`; the app consumes it by path through `app/lib/design/ab_carbon.dart`), **`antgrid-wire`** (MPL-2.0 TS session-frame type names, stream-open records, and relay control-envelope Zod schemas, shared by bridge/relay/web/evals; the Dart client mirrors it **by hand**). Full breakdown, the message flow and the `antgrid.yaml` schema: `docs/architecture.md`.

## Gotchas (read before editing)

- **Environment is Windows + PowerShell.** Prefer the Bash tool for documented commands; in PS 5.1 `&&` fails (use `;`), paths are backslashed.
- **Git commits via the Bash tool: use `-m` flags (repeat per paragraph), never PowerShell `@'...'@` here-strings** — the Bash tool is bash, so `@'...'@` leaves a stray `@` in the subject (has shipped to remote more than once). For the same reason a message quoting an identifier in backticks needs `-F <file>`: inside a double-quoted `-m` bash substitutes the backticked word away and the commit lands with a hole where the name was.
- **Bun workspace filter names ≠ directory names**: `antgrid-bridge`/`-relay`/`-web`/`-wire`/`-evals`, not `bridge`/`relay`/etc. `bridge/integrations` breaks even that pattern — it is `@antgrid/integrations`. One root `bun install` covers every workspace — but **not** `aspire/`, a separate Bun project with its own lockfile that needs its own install.
- **NEVER run `flutter analyze` (or `dart analyze`) concurrently — it deadlocks silently.** `flutter/bin/internal/shared.bat` takes a startup lock in a sleepless `GOTO` retry loop with stderr sent to `NUL`, so the second invocation spins forever emitting nothing and never times out; `dart.bat` calls the same script. Two agents analyzing at once is enough, and **starting a `dart mcp-server` counts**: `.mcp.json` resolves `dart` to `flutter/bin/dart.bat`, which `CALL`s the same `shared.bat`, so a session coming up while an analyze runs can hang on that lock. Only calls into an already-running server are exempt — its analyzer is also per-session and retained, not shared (see Test, typecheck, lint).
- **No Material visual artifacts in the app.** Use `packages/carbon_flutter` components inside an `AbCarbonScope` — see Design Rules.
- **`copyWith`: never combine `clearX: true` with an explicit value for the same field.** It's ambiguous and bug-prone.
- **Run tests via `bun run test` / `npm run test` (per-workspace), NEVER bare `bun test` from repo root** — root recurses stale worktree copies + the E2E `evals/` (real agents/relays/PTYs) into one port space → flaky, minutes-long runs. Evals run explicitly: `bun run --filter antgrid-evals test:evals`.
- **`flutter_launcher_icons` corrupts `app/ios/Runner.xcodeproj/project.pbxproj` on every run** — it writes `ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS = AppIcon` into the Runner target's Release and Profile configs. The setting is a boolean; it is confusing it with `ASSETCATALOG_COMPILER_APPICON_NAME`. Reset the two lines to `YES` after `npm run gen:icons` — the wrong value has already been committed once, and neither `flutter analyze` nor `flutter test` sees it.
- **A failed Windows CMake configure poisons `app/build/` permanently.** The install-prefix block in `app/windows/CMakeLists.txt` sits *after* `include(flutter/generated_plugins.cmake)`, and `CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT` is true only on the FIRST configure — so one plugin error (a missing JDK will do it — `DEVELOPMENT.md` has the setup and the `LNK1104` symptom) leaves the prefix at `C:/Program Files/antgrid` and no later successful configure ever corrects it. Symptom is a clean compile that dies in INSTALL with "cannot create directory … Maybe need administrative privileges", which reads like a permissions problem and is not. Fix the plugin error, then delete `app/build/windows` — re-running the build alone cannot recover.
- **Encryption & command-exec boundaries are non-negotiable** — see Conventions.

## Commands

Bun workspace: one root `bun install` covers every workspace listed in the root `package.json`'s `workspaces` array. Workspace scripts run from root via `bun run --filter <name> <script>`; the `cd <subdir>` forms also work (Bun walks up to the workspace root).

`aspire/` is **outside** that array — its own Bun project with its own lockfile, so a root install leaves it empty. Install in the directory (it also needs a one-time `aspire init`; see `npm run aspire`). The antgrid.ai site is a separate repo, [antgrid-ai/antgrid-site](https://github.com/antgrid-ai/antgrid-site).

### Dev & setup
```bash
npm run setup        # Idempotent: per-service .env (shared RELAY_INTERNAL_SECRET),
                     # prisma migrate deploy, seed dev user + active "pro" sub.
npm run aspire       # DEFAULT launcher: full stack under Aspire dashboard (unified
                     # logs/OTel). One-time: `aspire init` + `npm install` in aspire/.
npm run dev          # Fallback: all services concurrently (scripts/dev.ts)
npm run dev:agent | dev:relay | dev:web | dev:app   # Per-service
cd app && flutter run -d windows        # App directly (or -d macos, -d linux)

# App URL defaults are build-mode aware: debug/profile → *.staging.antgrid.ai,
# release → *.antgrid.ai (see app/lib/config/environment.dart). To point a debug
# build at the LOCAL aspire/dev stack instead of staging, pass both overrides:
cd app && flutter run -d windows \
  --dart-define=RELAY_URL=ws://localhost:3000 \
  --dart-define=LICENSE_API_URL=http://localhost:8787
```

### Everything else — `docs/commands.md`
Worktree provisioning (`npm run worktree`, never raw `git worktree add` — it
leaves the checkout missing `node_modules`/`.env`/prisma and untestable), the
read-only probes `npm run wt` and `npm run sym -- <Symbol>` (prefer them over
hand-rolled `git rev-parse`/`merge-base`/per-file `git grep`), the bridge CLI
and phone management, `dev-grant`, and the web migrate/keygen commands.

### Test, typecheck, lint
The full gate set, per workspace (never bare `bun test` from root — see Gotchas):
```bash
bun run --filter antgrid-bridge test     # also: antgrid-relay, antgrid-web
bun run --filter antgrid-bridge test:parallel  # the same tests in parts at once, much faster;
                                         # re-run a failed file alone before blaming a change
bun run --filter antgrid-evals test:evals   # E2E; explicit only, never in a sweep
cd app && flutter test                   # -j 2 when other sessions are live — see below
cd packages/antgrid_relay_client && dart test
npm run check:font-tokens                # Fails on raw `fontSize:` literals in app/lib (see Design Rules)
npm run dup-check                        # jscpd over source; fails above .jscpd.json's threshold
npm run dup-check:tests                  # same over tests and evals (.jscpd-tests.json)
```
Not in CI. Scope either to a directory with `npm run dup-check -- <path>`; the
threshold is a percentage of whatever was scanned, so a narrow scope can fail
where the full run passes — read the clone list, not the exit code, there.
**`flutter test` sizes its own parallelism and is not session-aware** — with no
`-j` it runs `max(1, cores/2)` testers, each a separate Dart VM loading the whole
suite. Pass `-j 2` when other sessions share the machine. (Ignored for
integration tests.)

**Dart analysis — MCP tool while iterating, CLI to gate.** Implementers iterate
with `analyze_files`; the controller gates once with `flutter analyze`, which
cannot run concurrently (see the startup-lock gotcha). `analyze_files` reports
ERRORS ONLY — warnings and infos surface only in the CLI run, so never take an
agent's "No errors" as the gate. The MCP server is faster, not cheaper: its
analyzer is per-session and retained, where `flutter analyze` is transient.
`DEVELOPMENT.md` carries the mechanism and how to measure it.

## Conventions (MUST / NEVER)

- **Zod everywhere** — all message types and config schemas use Zod v4 for runtime validation.
- **Adding a message type** requires ALL of: schema in `protocol.ts` → add to `AbMessageSchema` union → add to `KNOWN_TYPES` set → export the type → handle in `handleAbMessage`'s switch (`bridge/src/agent-core.ts`). Miss one and it silently fails. If the type reads or writes the working tree, it also belongs in `CHECKOUT_VARIABLE_MESSAGE_TYPES` — see below.
- **Checkout-scoped routing** — an isolated session runs in a managed git worktree, so anything filesystem-variable (files, tree, search, Git, commands, preview, terminals, the safety floor and its snapshots) must resolve from the session's checkout, never from the project path. `CHECKOUT_VARIABLE_MESSAGE_TYPES` (`bridge/src/protocol.ts`) is the authoritative set and is mirrored BY HAND as `kCheckoutVariableMessageTypes` (`app/lib/project/project_message_classification.dart`); the two drifting apart is silent. `WORKTREE_SESSIONS_SUPPORTED` (`bridge/src/worktree-capability.ts`) is the kill switch. `lead:*` frames are project-scoped and never checkout-variable: the Lead service resolves each worker's checkout itself.
- **Session-bus frames route by `sessionId` on the project stream, never by checkout.** The bridge resolves the checkout from the session, so nothing in that family joins `CHECKOUT_VARIABLE_MESSAGE_TYPES`.
- **Command execution is gated by account membership AND one machine-level remote-access switch, not by origin.** A phone is trusted the moment the bridge resolves its identity from the signed-in user's account inventory (no pairing ceremony); trust alone is NOT enough. A remote phone may drive project X iff it is account-trusted **AND** the machine's remote-access boolean is on (`remote-access-policy.ts`, the sole authorization store — `paired-phones.ts` is identity/push/last-seen only) **AND** X is in the host's project catalog (`seenProjects` in `host-server.ts`). Default is off on a fresh install; off is machine-wide and immediate. That catalog lookup plus `isSafeProjectId` are the *only* thing bounding which projectId a phone may name — nothing backs them up, so never refactor them away as redundant. Loopback/local callers are exempt by design (`remoteFrameAllowed()` in `agent-core.ts`): the desktop drives its own machine with the switch off. The `antgrid phones remove` CLI is **not** a revocation — see `docs/commands.md`. The project Lead's shell is the vendor CLI's own, judged by the vendor and not by Antgrid (see the next bullet); a phone reaches the Lead only through the same frames as everything else.
- **The project Lead is read-only by instruction and never a bus peer.** Users see it as the Orchestrator; code, wire and docs say Lead. It plans and talks; workers change code in their own copies (or in the session the user handed over, see below), one worker per task, and do the rest of the work too: they run the checks, merge, push and open pull requests when a goal asks. The bridge never merges, pushes or runs a proof. The Lead proves a goal by quoting the worker's end-of-turn report, which must say what the goal expects, and checks branches with git in its own shell; when a report lacks the expected confirmation it asks the worker. How a task ends comes from the user's words (leave it on the worker's branch, merge into a branch, open a pull request), or from an `ask_user` question after the task is done; the Lead only proposes and a worker carries it out. An unanswered `ask_user` is never an answer: the card stays open and only dependent work waits, though it does not keep a finished task from being marked Done. A finished task is shown as Ready for review, or as Answered when it ran without a branch and its report was kept (something to read, nothing to review, so it is not counted for review); only the user, or the timer after the user's period, marks it Done. A task may run without a branch in the user's own folder (`noBranch`): read-only by instruction and the vendor's mode only, so it shares that folder with the user and other agents, and it takes no merge or pull request goal; the Lead starts one on the user's words, a direct question included. The user, and only the user, can hand a running session of theirs over to a task: the same session goes on in chat as that task's worker, in its own folder, on its own branch and beside its uncommitted changes. It stays theirs, so nothing the Lead does and no end of the task deletes, archives or cleans it up; it is only given back. The user may step in on any worker and type to it, from a phone too. A goal that needs a file as proof (`needsEvidence`) counts only a path that appears verbatim in a report on the task, inside a worker's folder or the task's evidence inbox; the bridge copies it and the app fetches it by id, never by path. Tracker import and a tracker update happen only on the user's words; the update is the Lead's one allowed write, through the user's own connectors. Per-project quiet pushes can mute only done and worker-exit pushes (the worker-exit card still waits in the app); approvals, questions and every other needs-you kind are always pushed. Workers run in the Lead's worker mode (Auto, Default or Full; default Auto; the user sets it per project and a change reaches running workers at once): Auto is the vendor's own judgment, Default the vendor's own default (it asks before edits and commands), Full no prompts. Antgrid does not look at the commands a worker runs in any mode: a request the vendor raises becomes a card for the user, shown unjudged, and the bridge neither answers it nor checks for publishing, so a worker whose tool allows it may publish on its own, a documented limit (as are Codex Auto escalations judged by Codex's own reviewer and Codex Full never asking). The Lead itself has the vendor's shell, web access, the user's MCP servers (minus the session bus and Claude in Chrome) and Antgrid Memory. A Claude Lead runs in Auto (Default when Auto is unavailable) with its read tools and its own Lead tools never asked; a Codex Lead runs in a read-only sandbox with on-request approvals judged by Codex's reviewer. A permission request the Lead's vendor raises becomes a Lead card the user answers unjudged; a form or link an MCP server asks a Codex Lead to fill in is declined. The limits are honest ones: the Lead is read-only by instruction and the vendor's judgment, not by construction; its shell can reach the bridge's loopback API and read its token; web pages and MCP results can try to steer it; the kept guards (user-quoted tasks and goals, cited proofs, the destructive floor on the Lead's own sends) still apply. The Lead reads no `CLAUDE.md` or `AGENTS.md` (its workers do); the user's custom instructions, one text per machine, say how they like to work, reach only the Lead, and never start work or allow a merge, push or pull request. `ANTGRID_LEAD=0` turns it off on a machine. Containment is best effort: the Lead's posture and the workers' isolation rely on the vendor CLIs' own sandbox and permission settings, and known vendor gaps (for example Codex network and loopback on Windows, a writable temp directory, a worker's own git admin directory) are documented limits, not something Antgrid patches. Invariants and the review rule for its command path: `bridge/AGENTS.md` (The project Lead).
- **NEVER add a plaintext payload path.** Off-machine payloads travel only over authenticated Iroh connections to an endpoint ID from the authorization snapshot (`acceptPeer`, `bridge/src/peer/native-host-connection.ts`) — QUIC/TLS between the two authorized endpoints is the confidentiality layer, so there is no app-layer session key left to make optional. The token-gated `127.0.0.1` listener (`bridge/src/local-listener.ts`) is the one plaintext path, and it must stay loopback-bound. Push notification encryption (`bridge/src/push/seal.ts`, `key-exchange.ts`, `push_open.dart`) and central hello signing (`relay-epoch.ts`, relay-auth) are separate and still mandatory; the relay never holds push decryption keys.
- **All first-party source is MPL-2.0**, `relay/` and `web/` included, so code may move freely between components. Brand assets and third-party material keep their separate terms (`LICENSING.md` is the map).
- **Platform-aware code** — port scanning, shell detection, clipboard all branch per OS (Linux/macOS/Windows). Keep all three branches working.
- **Eval harness** — E2E tests use `setupTestEnv()`: it starts an in-process control relay with a fake license gate, spawns a real bridge with an explicit loopback Iroh endpoint, enrolls an account-trusted app endpoint, and establishes the native payload session with its plaintext hello (no pairing frame or WebSocket payload fallback). `createTestProject()` makes temporary projects with antgrid.yaml and sample files. Project verbs run on the host-owned project stream (`openProjectStream`/`sendOnStream`, helpers in `evals/support/`), and state comes from `pullStateSnapshot()`; never race a live `agent:projects` push. Central authentication tests may use the WebSocket alone. The merge-gate suites live at `evals/tests/gate-*.test.ts`; `test:evals` runs the self-contained `scenarios/` + `tests/` sweep, while native-DLL and Rust-relay gates stay explicit in `evals/package.json`.

## Design Rules (app and web UI)

**Read `DESIGN.md` before adding or changing any UI in `app/` or `web/`.** The
product follows the Carbon Design System; that file condenses Carbon's rules and
lists the only places we differ on purpose. Where it is silent, Carbon's own
page decides. An existing screen that disagrees with it is a defect, not a
precedent.

- A new difference from Carbon needs the user's agreement and an entry in that
  file's "Where we differ from Carbon", in the same change.
- How the app and the web implement it lives in `app/AGENTS.md` (Design Rules)
  and `web/AGENTS.md`.

## Public roadmap maintenance

The public roadmap is `src/data/roadmap-entries.ts` in [antgrid-ai/antgrid-site](https://github.com/antgrid-ai/antgrid-site);
keep it aligned with user-facing work. After agreeing a new feature spec, offer a
PR containing the spec here and a companion antgrid-site PR adding its roadmap
entry; proceed without asking again when PR creation is already authorized.
Follow existing spec conventions and reference agreed specifications rather than
duplicating them. Update the corresponding entry in an antgrid-site PR opened
alongside the implementation PR. Set completed features to `done` there once the
implementation PR merges; link the implementation PR for context. Published
release links can be added during release follow-up and are not required for
completion.
Internal changes and routine fixes need no new entry unless they materially affect
an existing item. Refresh review dates only after checking the relevant plans;
write public outcomes without speculative delivery promises.

## Code Comments

Comments are permanent docs for the next reader, not a log of this chat — write them as if the conversation that produced them never happened.

**Comment WHY, never WHAT.** Code already shows what it does; a comment earns its place only by explaining intent, a non-obvious constraint, a tradeoff, or a gotcha invisible in the code.
- ✅ `// Bare deviceUuid, not registrationId — pairing is machine-level (see paired-phones.ts)`
- ❌ `// loop over phones and check if allowed`

**Never:** conversational or instructional residue ("rebuild now", "as discussed", "per your request"); change narration ("was 5, now 10" — that's git's job); restating the line below; commented-out code (delete it, git remembers).

**Sparingly:** the reason behind a non-obvious choice or an external-bug workaround (link the source); invariants a future edit could silently break ("keep in lockstep with web's jwt-bearer.ts"); `TODO(owner): <actionable>` for durable follow-ups only — never a note to the current reviewer.

**Default to no comment.** If the code needs prose to be understood, first reach for a clearer name or a smaller function.

---

## Architecture (deep reference)

`docs/architecture.md` — message flow, the shared-package breakdown, and the
`antgrid.yaml` schema.

### Per-component deep reference
Each file below loads only when you work under its directory — read it before
editing that component; the repo-wide rules stay in this file.
- `bridge/AGENTS.md` — PTY/terminals, relay-client v3 auth, native streams, host server, OAuth bootstrap, isolated checkouts.
- `relay/AGENTS.md` — hello verification order, epochs, routing, streams, license gate, error contract.
- `app/AGENTS.md` — providers, ConnectionSupervisor, per-project services/registry, account auth.
- `packages/antgrid_relay_client/AGENTS.md` — relay service + MachineSession (NOT under `app/`, so it loads separately).
- `web/AGENTS.md` — Prisma/Better-Auth, device + JWT routes, the two pricing axes.
