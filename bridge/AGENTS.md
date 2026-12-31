# Bridge (`bridge/`)

Repo-wide commands and rules are in the root `AGENTS.md`, and so is *Maintaining these files*, which
governs what may be written here. File names are relative to `bridge/src/`; paths that start with
`src/` are relative to `bridge/`.

**Read the matching file before you change:**

| Area | Read |
|---|---|
| The Orchestrator, its workers, or what either may do | `bridge/src/lead/AGENTS.md` |
| Messages and requests between agent sessions | `bridge/src/session-bus/AGENTS.md` |
| Creating, setting up, stopping or deleting an isolated session's checkout | `bridge/src/worktrees/AGENTS.md` |
| A file marked **[internals]** below | its entry in `docs/bridge-internals.md` |

## Agent adapters

Agent definitions and runtime live in the MPL-2.0 workspace package
`packages/antgrid-agents`. Its `src/agents/registry.ts` is the built-in registration
entry point; `src/contracts.ts` and `package.json` describe the public interface.
Bridge imports public package exports only. Provider invocation, storage knowledge,
hooks, and SDK behavior belong in the package; bridge owns authorization, checkout
selection, process containment, transport, and session persistence.

Compose the registry and host services in `src/agent-host.ts`; bridge consumers
use `src/agent-runtime.ts` for the resulting runtime.
Hook command resolution stays in bridge because development and compiled entrypoints
differ. Provider assets are embedded and materialized by `antgrid-agents/assets`;
external agent runtimes require real files, not paths inside Bun's executable.

The tools advertisement still separates installed `tools[]` from the full
`agents[]` catalog. The app uses the catalog to describe agents without a matching
local probe. Keep persisted provider IDs and hook aliases stable across releases;
hook aliases are part of existing trusted command fingerprints.

Run package tests as well as bridge tests when changing adapters:
`bun run --filter antgrid-agents test` and
`bun run --filter antgrid-agents typecheck`.

## Sessions, status and terminals

- `terminal-manager.ts` → `terminal-session.ts` — PTY lifecycle; manager coordinates multiple sessions. On Windows each PTY also joins a kill-on-close job (`win32-process.ts`); the invariants are in `src/worktrees/AGENTS.md`, because what they protect is a checkout delete. `terminal-frames/source.ts` owns the authoritative VT, `delivery.ts` owns subscriptions and acknowledgments, and `history.ts` persists indexed scrollback. The app's frame application and paged-history models mirror their protocol; raw output remains bridge-internal. Both components must upgrade together: an unsupported terminal version requires an upgrade, never raw-stream fallback. Cross-engine compatibility is gated by `app/test/terminal_frame_prototype_test.dart`, also executed by desktop packaging; the bridge suite alone cannot qualify Ghostty behavior. Terminal qualification commands live in `bridge/package.json` and `evals/package.json`.
- `work-status.ts` **[internals]** — the only per-session work status. `ProjectCore.workStatus` is its
  rollup, and `SessionManager` stamps its answer onto each session.
  - Every transition takes `now` as an argument; never read the clock inside it.
  - `foldSessions` must return the same state for an unchanged session set, or the re-emit never ends.
  - A warm core always sends `sessionStatuses`: `{}` means nothing is running, absent means an older bridge.
  - Never open a turn that nothing can close. A key press or a timeout is a guess, not the agent's word.
  - `app_shell.dart` must keep skipping `unread` when it writes the status cache.
- A viewer's terminal engine also sends `terminal:input` (focus and mouse reports). `isTerminalReport`
  (`keystrokes.ts`) keeps those out of anything that means "the user acted", so add such code below
  that check.
- `terminal-links/` — plain-text path and URL detection for terminal frames and history pages, plus the path vetting behind `file:resolve-path`. The `antgrid-path:`/`antgrid-url:` grammar is mirrored by hand in `app/lib/util/terminal_links.dart`, and the fork's hover join copies the slack/line rule; no suite spans them. No fs call may precede `isRefusedPathShape` and, on win32, the local-volume check (a stat of a UNC or mapped network path does network I/O with zero clicks and can leak NTLM credentials).

## Files and git

- `file-watcher.ts` → `file-tree.ts` — Chokidar watching with .gitignore support.
- `file-search.ts` — ripgrep when present, else `git grep --untracked`. Both are handed the abDir as an exclude, and it is load-bearing rather than cosmetic: every managed worktree lives under it, so a project root that CONTAINS the state dir would otherwise report the isolated checkouts' files as main's own hits. The exclusion is anchored at the search root (ripgrep leans on the spawn's `cwd` for that) and dropped when it does not lie inside — a searcher rooted at a worktree sits under the state dir and must not anchor an exclude at its own ancestor.
- `worktrees/` — managed checkouts for isolated sessions: Git lifecycle (`worktree-manager.ts`), the durable record (`checkout-store.ts`), repository identity (`project-resolver.ts`). See `src/worktrees/AGENTS.md`.
- `git-scheduler.ts`, `git-fetch.ts`, `git-dir-watcher.ts` **[internals]** — background git.
  - Unprompted git runs only for a checkout some client is showing, through the host's one
    `GitScheduler`. Never add a per-core interval that spawns git.
  - Never run a fetch with `cwd` inside an isolated worktree; on Windows it blocks deleting it.
  - Publish any change to git state through `publishGitState` or `refreshAndPublish`, and never gate
    the send on whether the read changed.

## Remote connections

`peer-session-owner.ts` owns peer session establishment.
`central-control-client.ts` owns signed central authentication, presence,
policy invalidation, encrypted push delivery and sealed bus frames it cannot open
(it holds no bus keys). It has no binary payload API and
cannot reset native payload sessions. `peer/native-host-connection.ts` composes
these boundaries with `peer/endpoint-lifecycle.ts` and preserves remote
command source semantics. Project readiness is host-local; the central socket
has no stream registration or readable payload frames.
The controller and local bridge retain distinct protected enrollment records;
endpoint seeds must never be written to an ordinary bridge file.
Desktop lifecycle resume notifies the existing host through owner-bearer
`POST /peer-resume` (`control-listener.ts`), with no body. It refreshes the
lease and retries a blocked endpoint but fences nothing, because the desktop
reports window focus as a resume; a suspend is bounded by the lease's
wall-clock deadline instead.
Keep that contract mirrored in the app's `HostControlClient` lifecycle caller.

- `central-control-client.ts` owns the machine control WebSocket. A single signed v3 `hello` authenticates it; `welcome` alone resets backoff. It carries presence, policy invalidation, heartbeat, encrypted push delivery and sealed bus frames it cannot open. `SUPERSEDED` is terminal for that central socket and never tears down an authoritative native lease or reports auth revocation.
- `peer-session-owner.ts` + `peer/native-host-connection.ts` own Iroh payloads and session establishment; `project-streams.ts`'s `ProjectStreamRegistry` (constructed in `peer-session-owner.ts`'s constructor, `this.projectStreams`) owns the host-local project bindings themselves. The session stream's I/O is the same `StreamRecordWriter`/`StreamRecordReader` pair as every other stream: one JSON record per frame, dispatched on its own `type` (`receiveSessionRecord`, `peer-session-owner.ts`) — a `session:*` type is a session frame, anything else is one `AbMessage` of the control plane. Central reconnects and presence changes cannot close or establish native sessions — a live session has no in-place rekey (`docs/protocol/peer-session.md` §3): a dead peer surfaces as the Iroh connection's `closed()` (QUIC idle), which retires the peer, and the bridge never pings. Host resume and authorization recheck are required capabilities of every `RemoteHostConnection`.
- `project-streams.ts` **[internals]** — one native stream per project.
  - `mayDeliver` is the outbound authorization check. It is read again on every frame and must fail closed.
  - Terminal, tunnel, upload and rpc streams all admit through one `ScopedStreamRegistry`
    (`peer/stream-dispatch.ts`).
- `relay-slot.ts` **[internals]** — a phone reaches us on a slot per machine. Routing and session maps use
  the slot; anything keyed by the account's device uses `baseSlotDeviceId`. Stripping the slot never
  widens admission.
- `host-server.ts`, `paired-phones.ts` **[internals]** — device trust and the remote-access switch.
  - The rule itself is in the root `AGENTS.md` (Never). `paired-phones.ts` holds identity, push and
    last-seen only, and `antgrid phones remove` does not revoke access.
  - The switch gates both directions: inbound at `remoteFrameAllowed()`, outbound at `mayDeliver`.
    Inbound alone is not enough. Gate the send, never detach the stream.
  - A rejected verb answers `control:result {ok:false,error}`, never silence.
- `tunnel-manager.ts` **[internals]** — previews. Traffic is raw TCP on its own streams, never parsed and
  never on the bus. The bridge never resets an upstream socket on its own initiative.
- `key-exchange.ts` — the X25519 ECDH primitive behind `push/seal.ts` (per-push sealing to the phone's push pubkey). The peer payload path carries no app-layer sealing of its own, since QUIC/TLS between authorized Iroh endpoints is its confidentiality layer — see `docs/protocol/peer-session.md` for that session protocol.

## Host process

- `config.ts` — Zod schemas for `antgrid.yaml`; var interpolation (`${project.path}`, `${env.VAR}`).
- `protocol.ts` — message types as Zod discriminated union. `createMessage()`, `parseMessage()`/`parseMessageFast()`.
- `port-detector.ts` — finds dev servers in what terminals print, and `detector/ports.ts` guesses a
  framework's default port.
- `scheduler/` owns machine-level occurrence claims and history independently of project selection. `HostServer.startScheduler` runs only within a desktop owner's lifetime; the app mirrors its public models and machine RPC operation names by hand. Schedule ownership in `CheckoutRecord.scheduleOwnerId` outlives individual sessions: forgetting a project must refuse while that ownership exists, and schedule deletion releases ownership without deleting the workspace. The scheduler store lives outside the per-project store directories.
- `auth/` **[internals]** — tokens in memory only. Credentials arrive once, on stdin. An
  `invalid_client` answer exits with code 4, except while the control plane is starting up, where
  exiting would put the app in a restart loop.
- `crash-reporting.ts` **[internals]** — the host process only, and only with consent: `telemetryEnabled`
  arrives on stdin, and if it is absent, reporting is off. The scrubber stays in step with
  `app/lib/analytics/crash_reporting.dart`.

## The MCP subcommand

`mcp/server.ts` **[internals]** ships as `antgrid-bridge mcp`, and `augmentAgentLaunch` adds it to each
agent launch from `AgentSpec.mcp`.

- **stdout is the JSON-RPC transport**, so nothing may log there.
- `getApiUrl` reads `ANTGRID_API_PORT` from the environment alone; never add a fallback.
- **An agent reaches only its own checkout.** Every request names the caller's terminal, and
  `api-server.ts` resolves the checkout from it.
- Check how each agent takes its MCP config against the real binary, never by guessing.
- **A tool is DISPATCHED by name, not by whether this process believes the call
  can succeed.** The server holds one tool table and evaluates nothing about the
  caller, so a call it cannot answer must still reach the bridge and be refused
  there — the refusal is the bridge's to author, never the server's to guess.
- **One other table: the Lead profile.** `ANTGRID_MCP_PROFILE=lead` makes the same subcommand serve the `antgrid_lead` server instead of the shared table, only to the project's current Lead. Every call goes to `/lead/tool` with a per-run secret (`ANTGRID_LEAD_SECRET`, minted at each Lead start, held in memory) checked by `resolveLeadCaller` (`src/lead/caller.ts`); the bridge, not the subcommand, writes the `NOT_THE_LEAD` refusal. Never add a Lead tool to the shared table, and never let a worker's MCP config select the Lead profile.

## Windows ConPTY

`pty-native-lib.ts` loads Microsoft's `conpty.dll` + `OpenConsole.exe` (why: the
comment there). Nothing in this suite supplies them: `scripts/fetch-conpty.ts`
fills the gitignored `bridge/.native/` from `scripts/conpty/conpty-pin.json`
during setup and worktree provisioning, and desktop CI stages them beside the
compiled exe. A checkout without them falls back to the inbox host with a
warning, and the passthrough test skips.

## Stopping an agent

Every teardown path asks the agent to leave and then sweeps unconditionally. The
reason the ask exists is external to this repo, so it is stated here: Claude Code
withdraws its `fullscreenBootPending[pid]` canary from `~/.claude.json` in a
`process.on("exit")` hook, and a stale entry silently disables the fullscreen
renderer MACHINE-WIDE, for every project, until the file is hand-edited
(`packages/antgrid-agents/src/agents/registry.ts`). Neither `TerminateProcess` nor `SIGKILL` runs one.

The ladder itself is documented at each definition — `TerminalSession.close`
(`terminal-session.ts`), `gracefulBudget` and the same-id respawn's exit
bookkeeping (`terminal-manager.ts`), `AgentSpec.gracefulExit` (`packages/antgrid-agents/src/agents/types.ts`),
`snapshotDescendants` / `survivingProcesses` and their null contract
(`win32-process.ts`), `AGENT_GRACE_MS` for how the budgets nest. Chat mode has no
PTY and so no ladder: codex's ask is its stdin closing (`agents/codex/spawn.ts`).

`terminal-graceful-exit.test.ts` gates all of it, and five of its cases PARSE the
source rather than run it — close is not `async` and assigns its tree-kill promise
before any suspension, nothing returns between the grace and the sweep, the grace
is refused unless the sweep is job-backed, and the agents layer takes no runtime
import. Break the shape and a test names the
invariant, which is why the reasoning lives beside the code rather than here.
