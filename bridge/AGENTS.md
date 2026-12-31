# Bridge (`bridge/src/`)

Deep reference for the bridge. Root `AGENTS.md` holds the repo-wide gotchas,
commands, and conventions — this file loads only when working under `bridge/`.

What may be written in any `AGENTS.md`, this one included, is governed by
*Maintaining these files* in the root `AGENTS.md`.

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

## Component map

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

What each area owns. Mechanism lives at the definitions in the files themselves;
what is here is identity plus the contracts that span more than one of them.

- `config.ts` — Zod schemas for `antgrid.yaml`; var interpolation (`${project.path}`, `${env.VAR}`).
- `protocol.ts` — message types as Zod discriminated union. `createMessage()`, `parseMessage()`/`parseMessageFast()`.
- `terminal-manager.ts` → `terminal-session.ts` — PTY lifecycle; manager coordinates multiple sessions. On Windows each PTY also joins a kill-on-close job (`win32-process.ts`); the invariants are under **Isolated sessions**, because what they protect is a checkout delete. `terminal-frames/source.ts` owns the authoritative VT, `delivery.ts` owns subscriptions and acknowledgments, and `history.ts` persists indexed scrollback. The app's frame application and paged-history models mirror their protocol; raw output remains bridge-internal. Both components must upgrade together: an unsupported terminal version requires an upgrade, never raw-stream fallback. Cross-engine compatibility is gated by `app/test/terminal_frame_prototype_test.dart`, also executed by desktop packaging; the bridge suite alone cannot qualify Ghostty behavior. Terminal qualification commands live in `bridge/package.json` and `evals/package.json`.
- `work-status.ts` — pure fold from outbound bus frames (+ the inbound turn-start/answer hooks) to PER-SESSION work status; `ProjectCore.workStatus` is only its rollup. One clock, injected: every transition that stamps `lastActivityAt` takes `now` as an argument rather than reading the wall clock itself, so the fold stays reproducible from its inputs alone. **This is the ONLY per-session reduction** — `SessionManager` folds nothing, it stamps this one's answer onto each `session:updated` entry via the injected `sessionWorkStatusFor`, and `ProjectCore.commitWork` calls `refreshSessionWork()` when the per-session map moves. That re-emit folds straight back in, so it terminates *only* because `foldSessions` returns the SAME state for an unchanged session set — keep that discipline. **Presence of `sessionStatuses` is the app's capability signal**: `{}` means "warm, nothing running", absent means an older bridge, so never omit it for a warm core. Read state is tracked PER CLIENT (keyed by `InboundSource`) and fed by three inbound signals — `sessionFocus`, `clientFocusState`, and `clientGone` (`onPeerOffline` for the phone, `LocalListener.onOwnerDisconnected` for the desktop). Nothing persists it on either side, and `app_shell.dart` must keep skipping `unread` when writing the status cache. The reasoning behind each rule is on the declarations in the file.
  - `/turn-start` hook (Claude, codex via its `UserPromptSubmit` hook, Copilot via its `userPromptSubmitted` hook, and opencode's in-runtime plugin when a root session goes busy) → `turnStart`: clears the block AND opens a turn.
  - chat resolve (`agent:permission-resolve`/`-question-resolve`) → `answerRequest`: same, but ONLY if something was actually pending — a resolve racing a retraction would otherwise open a turn no turn-end closes.
  - bare PTY keystroke → `userReply`: clears the block only. Typing in an idle session is not work.
  - PTY keystroke that SUBMITTED (`isSubmitKeystroke` in `keystrokes.ts`: a trailing CR, but not `\x1b\r` — alt+enter inserts a newline and may never be sent) → `userReply({submitted:true})`: also opens a turn, but only for a session in `keystrokeTurnSessions` — an agent with turn-END hooks and no turn-start (see `needsKeystrokeTurnStart` in `packages/antgrid-agents/src/agents/registry.ts`, which reads it off each agent's own `hooks.turnBoundaryEvents`). Never for Claude (its real `/turn-start` lands in time) nor for opencode (its plugin posts its own start), nor for agents without turn-end hooks — nothing would close the inferred turn. codex and Copilot are the middle case: codex's start hook is real but lands seconds after Enter, and Copilot's runs through the same shell-plus-bridge spawn, so a submit opens a PROVISIONAL turn (`provisionalTurnStart` on the hook profile → `provisionalStartSessions`/`provisionalTurns`) that `/turn-start`, `/turn-activity` or a turn end confirms, and `ProjectCore` retracts after `PROVISIONAL_TURN_GRACE_MS` if nothing did — an Enter a CLI overlay swallowed starts no turn. Unlike `keystrokeTurnSessions`, a provisional turn stays subject to `expireTurns`.
  - a lone Esc/Ctrl+C on a session whose turn is open only STARTS a check; the agent's own transcript record is what closes the turn, never the key by itself (`shouldArmInterruptConfirm` + `interrupt-confirm.ts` in `agent-core.ts`, consulted through `transcriptInterruptFor` in `packages/antgrid-agents/src/agents/registry.ts`). Codex, and Claude before 2.1.337, report a manual interrupt through no hook at all (a newer Claude's `Interrupt` hook posts `turn_interrupted`, which closes the turn directly; this check stays as the fallback), and the key alone is ambiguous — it closes a picker, a dialog or a task view as readily as it aborts a turn — so the bridge records the transcript's byte offset before the key reaches the PTY, watches only the bytes appended after it for a few seconds, and calls `closeTurn` iff a new line matches the agent's own predicate (claude and codex declare one; every other agent declares none, so a key on them does nothing). A second key while a check is already running extends it rather than starting a second reader.
  - `/handler-event` with `event:"turn_end"` → `hookTurnEnd`: the SECOND closer, and the only one not carried by a notification — codex's `notify` argv and its Stop hook fire independently. It must never clear the notifications map, and never fires for `turn_failed`.
  - `/turn-activity` (a per-tool-call catch-all, not a turn boundary) → `turnActivity`: opens the turn if it is otherwise idle, but leaves it alone when the session's own notification, or the unattributed one, already reports a turn end (`task_complete`/`idle`/`error`) — this signal is `async` and can race behind the real last Stop of a turn, with nothing else coming to close what it would reopen. Never touches notifications or `pendingRequests`.
  - `invalidateHookObservation` → `noteHookChannelLost`: a session whose hooks are written off leaves `keystrokeTurnSessions` until a `/hook-alive` ping undoes it (`noteHookChannelRestored` + `SessionManager.restoreHookObservation`). **Nothing else reconsiders an invalidation**, which is why the ping has to undo it in both places.
  - `ProjectCore`'s own unref'd interval → `expireTurns`: closes a turn nothing else ever closed (a missed interrupt key, a dropped hook) once it has gone `DEFAULT_TURN_IDLE_MS` past its `lastActivityAt`, WITHOUT recording a notification — a decay is a guess, not the agent's word that it is done, so it must not mark the session unread. Never considers a `keystrokeTurnSessions` member (cursor/copilot have no per-tool hook to repair a false close before the real one) nor a session with a pending request or a call-to-action notification (that idle time is the human's, and closing the turn underneath it would only surface once the block clears through a path that does not reopen one).

  Not every `terminal:input` frame is a keystroke. A viewer's VT engine answers
  the modes the guest turned on over the SAME channel, so a session with DEC
  1004 focus reporting or mouse tracking on gets `CSI I`/`CSI O` on every window
  focus change and a mouse report per click — `isTerminalReport` (`keystrokes.ts`)
  is what keeps those out of every "the user acted" consumer in agent-core's
  `terminal:input` case while still writing them to the PTY. The guard is the
  `break` those consumers all sit below, so one added there inherits it.
  Without it, clicking back into the window to ANSWER a blocked agent was itself
  what cleared its "needs you" dot.

  The submit gate has **three** halves and every one is required, because each rules out a different submit that starts no model turn — and a turn opened without one has nothing that can close it: `isSubmitKeystroke`, then `hasTypedContent` (a bare enter submits nothing), then `opensCommandLine` (a `/` line the CLI answers itself). The submit consumes the recorded line either way. Which agent a session runs is `s.tool ?? defaultTool`, where `defaultTool` is folded from `agent:hello` — a `SessionEntry` carries `tool` only when it OVERRODE the project's `agent.tool`, so reading the entry alone silently opted every default-spec session out of the inference.

  Two ordering rules fall out of the fold being keyed by session id: an attributed turn-start that beats its session's first `session:updated` is HELD in `pendingTurns` for exactly one session list, and a notification whose `terminalId` is not a running session (config-`terminals:` slots stamp one too) falls back to the project-wide key rather than being filed where nothing can read it. That fallback FANS OUT — `statusFor` reads it for every running session — and a turn-start clears it on the word of one session; both are accepted (losing the signal is worse than over-reporting it), and both are the reason a config-`terminals:` error dots every session on the project.
- `port-scanner.ts` — platform-specific dev-port detection (polling).
- `tunnel-manager.ts` — maps ports→preview URLs; only emits `preview:url` for proxies with `browser: true`. An unchanged entry is not re-pushed, so anything recorded while `connState.suppressed` is ALSO tracked in `undelivered` and re-pushed on the next unsuppressed pass; the app's `PreviewService` registers a `preview:snapshot:request` hydrator per checkout, which is how a checkout whose bundle is built after the connect-time replay learns its ports at all. Preview traffic never rides the bus and is never parsed: the phone listens on `localhost:<port>` and each accepted TCP connection is ONE `tunnel-tcp` QUIC stream, admitted by `TunnelStreamRegistry` (`peer/tunnel-streams.ts`) and exposed to it as `TunnelStreamServer`/`TunnelAdmission` (`docs/protocol/peer-session.md` §1c has the wire shape; `AgentCore.tunnelStreams.admit` the admission order). `TunnelManager.serveTcp` dials `localhost` and pipes raw bytes (`tunnel-tcp.ts`); `probeTcp` answers whether a port is up and speaks TLS, with nothing piped. Half-close is not modelled: an end in either direction winds the connection down, and the bridge never resets an upstream socket on its own initiative (a Node dev server with no socket error listener dies of an unhandled ECONNRESET): after the app side ends it stops relaying, keeps reading and discarding, and half-closes once the upstream ends or `TCP_END_DRAIN_MS` passes, destroying only a socket that has not closed after `TCP_END_DESTROY_MS`. An upstream still streaming when the browser gives up can still see a reset, exactly as from a real browser. Pacing is pause/resume on both sockets, awaited through the writer and the raw reader. Every forward of one peer ends when that peer is dropped (`ScopedStreamRegistry.dropPeer` → `onEnded`), so nothing here needs its own peer-loss hook. Everything else is documented at its own definition in the file.
- `file-watcher.ts` → `file-tree.ts` — Chokidar watching with .gitignore support.
- `terminal-links/` — plain-text path and URL detection for terminal frames and history pages, plus the path vetting behind `file:resolve-path`. The `antgrid-path:`/`antgrid-url:` grammar is mirrored by hand in `app/lib/util/terminal_links.dart`, and the fork's hover join copies the slack/line rule; no suite spans them. No fs call may precede `isRefusedPathShape` and, on win32, the local-volume check (a stat of a UNC or mapped network path does network I/O with zero clicks and can leak NTLM credentials).
- `file-search.ts` — ripgrep when present, else `git grep --untracked`. Both are handed the abDir as an exclude, and it is load-bearing rather than cosmetic: every managed worktree lives under it, so a project root that CONTAINS the state dir would otherwise report the isolated checkouts' files as main's own hits. The exclusion is anchored at the search root (ripgrep leans on the spawn's `cwd` for that) and dropped when it does not lie inside — a searcher rooted at a worktree sits under the state dir and must not anchor an exclude at its own ancestor.
- `worktrees/` — managed checkouts for isolated sessions: Git lifecycle (`worktree-manager.ts`), the durable record (`checkout-store.ts`), repository identity (`project-resolver.ts`). See **Isolated sessions** below.
- `git-scheduler.ts`, `git-fetch.ts`, `git-dir-watcher.ts` — background git. **Unprompted git runs only for a checkout some client is showing** (`visibleCheckouts` in `agent-core.ts`): its `client:view-state` lease, or for a client without one the checkout of the session it focused. A hidden checkout's watchers only mark it dirty, and it is read when next shown. Reads a client or user asked for — a verb, a reconnect's resync, a hydrator — go straight to git and publish regardless. Background reads and fetches go through the host's one `GitScheduler` (`HostServer` hands it to each core), the machine-wide budget, so never add a per-core interval that spawns git unconditionally. A fetch never runs with `cwd` inside an isolated worktree: it is the longest-lived git child there is, and on Windows it blocks that worktree's `git worktree remove`. Any new path that changes git state publishes through `publishGitState`/`refreshAndPublish` — never gate a send on whether the read changed, which is what left the app stale until Refresh. The app's half is `viewLeaseBinderProvider` (`app/lib/providers/view_lease.dart`) and `ProjectSession.setViewLease`, which must declare the lease on a stream (re)open before anything that reads as a legacy focus; no suite spans the two.
- `scheduler/` owns machine-level occurrence claims and history independently of project selection. `HostServer.startScheduler` runs only within a desktop owner's lifetime; the app mirrors its public models and machine RPC operation names by hand. Schedule ownership in `CheckoutRecord.scheduleOwnerId` outlives individual sessions: forgetting a project must refuse while that ownership exists, and schedule deletion releases ownership without deleting the workspace. The scheduler store lives outside the per-project store directories.
- `key-exchange.ts` — the X25519 ECDH primitive behind `push/seal.ts` (per-push sealing to the phone's push pubkey). The peer payload path carries no app-layer sealing of its own, since QUIC/TLS between authorized Iroh endpoints is its confidentiality layer — see `docs/protocol/peer-session.md` for that session protocol.
- `central-control-client.ts` owns the machine control WebSocket. A single signed v3 `hello` authenticates it; `welcome` alone resets backoff. It carries presence, policy invalidation, heartbeat, encrypted push delivery and sealed bus frames it cannot open. `SUPERSEDED` is terminal for that central socket and never tears down an authoritative native lease or reports auth revocation.
- `peer-session-owner.ts` + `peer/native-host-connection.ts` own Iroh payloads and session establishment; `project-streams.ts`'s `ProjectStreamRegistry` (constructed in `peer-session-owner.ts`'s constructor, `this.projectStreams`) owns the host-local project bindings themselves. The session stream's I/O is the same `StreamRecordWriter`/`StreamRecordReader` pair as every other stream: one JSON record per frame, dispatched on its own `type` (`receiveSessionRecord`, `peer-session-owner.ts`) — a `session:*` type is a session frame, anything else is one `AbMessage` of the control plane. Central reconnects and presence changes cannot close or establish native sessions — a live session has no in-place rekey (`docs/protocol/peer-session.md` §3): a dead peer surfaces as the Iroh connection's `closed()` (QUIC idle), which retires the peer, and the bridge never pings. Host resume and authorization recheck are required capabilities of every `RemoteHostConnection`.
- `relay-slot.ts` — re-export of `antgrid-wire`'s slot helpers (one TS copy, shared with the relay). The phone reaches us on a per-machine SLOT (`<accountDeviceUuid>#<machineDeviceUuid>`; see `packages/antgrid_relay_client/AGENTS.md`). The slot is the ROUTE address — the `sessions` map key, the `phoneEd25519ByDeviceId` key and the capacity check all stay on it, so two devices on one account are two sessions and not a takeover. Everything keyed by the ACCOUNT device instead uses `baseSlotDeviceId`: the authorization-lease lookups in `acceptPeer`/`authorized` (`peer/native-host-connection.ts`) and the `pairedPhones` upsert/`touchLastSeen` in `admitPeer` (`peer-session-owner.ts`) — stripping the slot never widens admission, since the lease itself is still keyed by endpoint ID (`docs/protocol/peer-session.md` §1). The relay's own `peer-online`/`peer-offline` presence fan-out never drives native peer selection or online state; `native-host-connection.ts` forwards it only to a registered session-bus handler (`BusHandler.onPresence`). A native peer's online/offline state is derived from that peer's own Iroh session lifecycle (`ProjectStreamRegistry.notifyPeerOnline`/`notifyPeerOffline`), so a sibling account slot's connect/disconnect on the relay can no longer repoint our reply address or suppress our stream.
- `project-streams.ts` — gives each project its OWN native QUIC bidi stream: a project record carries no session-stream wrapper, and the session stream itself carries only machine control-plane frames. `ProjectStreamRegistry.attach(bus, opts)` returns `StreamHandle{detach, sendTo, deliverableTo, terminalHooks?}` — no host-minted id, because the stream itself (admitted by `projectId` off the open frame) is the binding. **`opts.mayDeliver` is the OUTBOUND authorization hook**, re-read on every bus frame, so callers controlled by a policy switch must fail closed. `stream-ready {projectId}` is BOTH the Hazard-J ready notice on the session stream (gates the app's project-stream open: too-early is refused in-band `NOT_READY`, never parked) AND the bridge's own first record on an admitted project stream, which is what makes the bind itself observable — there is no separate ack. An admitted stream that overflows resets only that stream (the app reopens and resyncs); an app record over the stream's cap is a protocol violation, and that or a peer proven unauthorized retires the whole connection. Tunnel (preview) traffic carries no bus frames — it rides its own per-connection QUIC streams (`docs/protocol/peer-session.md` §1c) — so `attachStream`'s `opts.tunnels` (a `TunnelStreamServer`) and `projectBinding(projectId)` are how `TunnelStreamRegistry` reaches a project's admission and outbound-authorization hooks. `peer/upload-streams.ts`'s `UploadStreamRegistry` is the same shape: a remote file upload rides its own `upload` stream rather than the project stream's bus frames, and `attachStream`'s `opts.uploads` plus the same `projectBinding` are its admission and delivery hooks. `peer/rpc-streams.ts`'s `RpcStreamRegistry` carries one `request` per stream: `attachStream`'s `opts.rpc` (`RpcStreamServer`) answers it through the same authorization path as the project stream's request arm, and a project without one refuses the open `NOT_ALLOWED`, which the app answers by falling back to the project stream. All four (terminal, tunnel, upload, rpc) admit through one `ScopedStreamRegistry` (`peer/stream-dispatch.ts`), which owns their shared cap/catalog/binding gate and teardown; each kind supplies only its own open-frame shape, cap constant and body.
- `host-server.ts` + `paired-phones.ts` — machine-level device trust. `HostServer.startRemoteControlPlane()` owns the single machine `NativeHostConnection` (bare `deviceUuid`, the only registration shape); project cores attach as streams via `remoteDepsFor(projectId)`, which is now a thin passthrough to `ProjectStreamRegistry.attach` — no per-project id to allocate or track. Project readiness publishes `stream-ready {projectId}` on the session stream (a raw project-stream open before this arrives is refused in-band `NOT_READY`), and `buildProjectsAdvertisement` (`agent:projects`) still lists every dialable project so a reconnecting phone knows what it may open a stream for; stopped projects start on demand. `startCore` re-advertises unconditionally: an open no phone asked for (restart re-open, desktop-side open) lands AFTER the handshake advert, and nothing else announces it. A rejected verb returns `control:result {ok:false,error}`, never a silent drop. The authorization rule is repo-wide — see **Conventions** in the root `AGENTS.md` — but three bridge-side details are not. The switch is read live via `remoteAccessEnabled()`, so `mobile-access:set` takes effect without restarting a core (the verbs and `agents/mobile-access-policy.json` keep the old spelling on purpose: both cross a version boundary the rename cannot reach). It gates the stream in BOTH directions — inbound at `remoteFrameAllowed()`, outbound at the stream's `mayDeliver` (`attachRelayStream`) — and inbound alone is not enough, because a project the phone cold-started opens as a `mode:"remote"` core with no `PromotionHandle`, so `demoteAllPromoted()` never touches it and it would keep streaming terminal/tree/git at the phone. Gating at the send rather than at detach is deliberate: the core and its stream stay alive, so flipping the switch back on resumes delivery with no re-attach and no destroyed work.
- `auth/` — in-memory OAuth (no on-disk store). `credentials.ts` parses one JSON line from stdin into a `BootstrapPayload` (`local | remote`, 10s idle timeout) written by the app on spawn; `oauth-client.ts` mints tokens via `POST /api/auth/oauth2/token` and `startTokenMaintenance` re-mints at 80% of TTL. An `invalid_client` verdict means the cached pair is dead: emit `auth_revoked` to stderr and exit 4 (why that is keyed on the ERROR CODE rather than the status is documented on the callback in `oauth-client.ts`). Two consequences are cross-file and belong here. Credentials reach the host only ONCE, via the stdin bootstrap, so a host left running on a rotated-away pair can never recover on its own — the app respawns it when the account device changes (`local_host_warmup.dart`). And **the boot-time control-plane mint, and every background retry of it, is exempt from the exit** (`fatalRevokeArmed`, disarmed across each `attemptRemoteControlPlane()` in `host-server.ts`): host.json and the ready marker are already out by then, so exiting would have the app's supervisor respawn straight back into the same dead pair — a permanent crash loop that also takes down the loopback plane local work depends on. A revoke there stops the retries and serves loopback-only; a verdict from token maintenance of a runtime that came up is still fatal.
- `crash-reporting.ts` — Sentry (`@sentry/bun`) for the HOST process only, into the same self-hosted errex project as the app. **Consent is the one gate the file cannot state on its own**: it arrives on the stdin bootstrap as `telemetryEnabled`, the app reads the SAME setting that decides its own Sentry init (so one install cannot report from one half and not the other), and its ABSENCE means off — a CLI or test host has nobody who consented. It is fixed for the host's lifetime, which is the same restart-scoped gate the app applies to itself, not an oversight. `SENTRY_DSN` is baked in at build time by `--define`, exactly like `LICENSE_API_URL`; errex issues SLUGS while the JS SDKs require a NUMERIC project id, so the DSN that works for the app does NOT work here. Everything else is documented at its definition in the file: which integrations are excluded and why, why `OnUncaughtException`/`OnUnhandledRejection` are KEPT and what `index.ts` owes them, the scrubber's lockstep with `app/lib/analytics/crash_reporting.dart`, and why the `hook` subcommand is uninstrumented.
- `mcp/server.ts` — the Antgrid MCP server, and it ships as a bridge SUBCOMMAND (`antgrid-bridge mcp`, registered hidden in `index.ts`) rather than as a script an installer points at: the shipped bridge is a compiled single-file executable, so `process.execPath` plus a subcommand is the only self-invocation available — the same shape `worktree-setup` and the hook command use, and `resolveMcpCommand` (`hook-command.ts`) is `resolveHookCommand`'s sibling over one `resolveBridgeCommand`. That is what lets it be INJECTED per spawn, by `augmentAgentLaunch` off each spec's `AgentSpec.mcp`, exactly the way hook configs already are — so a session the app started has the tools with no `antgrid setup` ever run on the machine, and an agent that declares no profile gets none. `integrations/setup.ts` (via `antgrid-agents/project-integrations`) still writes the same `antgrid` entry for a session started OUTSIDE the bridge, and generates it from the same resolver so the two entries cannot desync. Two invariants the code says less loudly than they deserve: stdout is the JSON-RPC transport, so `cli/mcp.ts` moves the root logger to stderr BEFORE the server module loads (pino's default destination is fd 1, and one line there surfaces as an agent-side "server failed to initialize" with nothing in our logs); and `getApiUrl` reads `ANTGRID_API_PORT` from the environment ALONE, with no `api.port` fallback — the per-agent opt-in `HookProfile.portFileFallback` expresses has nothing to key on here, since nothing in the invocation names who spawned it, and the comment there says what a universal one would hand out. Each agent's carrier is measured against a real binary, never guessed: `AgentSpec.mcp` and `McpInjectCtx` (`packages/antgrid-agents/src/agents/types.ts`) hold the rules every profile follows, each profile's `mcp.ts` its own mechanism. No entry names a port or terminal id, so one config serves every terminal on the machine. The terminal id is what makes that safe rather than merely convenient: the loopback API is per CORE while an isolated session runs in a managed worktree, so the server puts its slot on every request and `api-server.ts` resolves the CALLER's checkout from it (`AgentContext.checkoutFor`, wired to the same `terminalOwner` lookup the message plane routes terminal frames by). A named command is looked up in that checkout's own `antgrid.yaml` and run in its tree, and a terminal belonging to another checkout answers as not found rather than as content — an agent must not run its build against another session's uncommitted work, nor read that session's conversation. Chat launches use the same per-session MCP identity through `buildChatSpawnAugment`; provider drivers translate the augmentation into their native structured transports.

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

## The session bus (`src/session-bus/`)

The agent-to-agent plane: one session on one machine reaching another. This is
the set of invariants a future edit breaks silently.

- **Where a cross-machine frame leaves and arrives.** Leaving: the coordinator's
  `send` hands the frame to `RelayBusTransport` (`session-bus/relay-transport.ts`),
  which seals it to the recipient machine's bus key from the account directory
  and sends it as `bus:send` on the central socket; the relay queues ciphertext
  it cannot open. Arriving: `bus:deliver` is opened and its signature and header
  verified. An id already in `bus_seen` is re-acked with the stored verdict and
  never re-applied; otherwise `HostServer.handleBusInbound` applies the gates
  that need local state: the remote-access switch, agent reach (the lead-context
  exemption stays), a held session, and warming a cold project. Its verdict,
  applied or refused, is recorded in `bus_seen` before the signed ack goes out;
  a defer records nothing and sends no ack, so the relay redelivers on drain.
  Project streams drop bus frames, and nothing off this machine is ever sent
  unsealed. A send that cannot leave is HELD and retried, never dropped, and
  the agent is told so: rung `held` with its reason. Of the transport's
  conditions only the remote-access switch refuses up front.
- **The machine's remote-access switch gates the bus in BOTH directions, and the
  two halves must stay in lockstep.** Outbound is `offMachineSendAllowed`, wired
  into `session-bus/api.ts` and checked again by `RelayBusTransport.send`;
  inbound is `HostServer.handleBusInbound` (`host-server.ts`), which refuses
  relay-origin bus mail while the switch is off. Gating one and not the other ships a machine that can speak
  and cannot be answered, because the peer's reply dies at our own inbound gate.
- **The remote half of the directory arrives over the bus and by nothing
  else.** `DirectoryRefresher` (`session-bus/directory-refresh.ts`) asks each
  account machine for a session-bearing `machine.capability-card` as a sealed
  bus request; the rows come only from a response signed by the machine they
  describe. `RemoteDirectoryCache.ingest` re-validates every row and
  `sanitizeRow` is the only way a peer's text reaches an agent. Never add a
  loopback or app-fed way to write rows. Rows carry `asOf` and expire on
  `REMOTE_ROWS_TTL_MS` (`session-bus/constants.ts`), a refresh interval and
  not a lease.
- **Agent reach is one local switch plus the requester's orchestrator role.**
  The switch is `agent-reach-policy.ts` (a boolean, default on); `effectiveReachLevel`
  (`session-bus/request-policy.ts`) maps it to `off` | `on`. On allows reads and
  notifications; control methods additionally need the REQUESTING machine to be an
  orchestrator in this machine's directory. Local off always wins. The
  orchestrator grant is the one account-held bit: only the owner's account
  session can raise it (from the app, on web); the loopback verbs
  `bus-grants:get` and `bus-grants:lower` read and lower it, and there is
  deliberately no raise verb, because a credential that lives on this machine
  must not elevate it. A directory refresh that raises it logs a warn.
- **Bus requests are answered by `HostServer.dispatchBusRequest`, never by
  `dispatchControlPlaneInbound`.** Order: body parse, method allowlist, the
  per-machine rate (charged before any refusal, so refusals are bounded too),
  then `busRequestVerdict` over method x role x level. The requester's role is
  the directory's `orchestrator` for the sealed sender, never anything the
  request carries. The methods are `BUS_READ_METHODS` and
  `BUS_CONTROL_METHODS` in `session-bus/request-policy.ts`; `sessions.list`
  rows go through the `busSessionRow` allowlist, so a new session field stays
  local until chosen. `scheduler.*` is never a method, and `session.create`
  takes no command, args or approval policy and never inherits the last-used
  chat permission mode. A mutation warms its project `local` from this host's
  catalog, then calls the `*SessionForBus` seams on the core; `session.start`
  refuses a session a person made with bypass, a custom command or a chat mode
  the agent does not list as gated, checked in the same step as the start.
  Answers go only to the asker, and one that cannot be sealed becomes
  `RESPONSE_TOO_LARGE`. The pair budgets do not apply to requests. The sending half is `POST
  /session-bus/request`.
- **What each rung is witnessed by, and `delivered` means the recipient's
  store, not its agent.** `held` is a local fact: the frame never left. `relayed`
  is the relay's `bus:receipt` and says only that ciphertext is queued. The one
  honest "delivered" is the recipient bridge's signed `bus:ack`, which it sends
  after the frame is recorded in its own store and verified here against the
  directory key; it says nothing about whether the agent has read it. A
  `refused` verdict (also stored, so a resend gets the same answer) names the
  fact the recipient lacked. An unacked frame is resent by the sender's outbox
  until its TTL, so the receiver must stay idempotent. Logs carry ids, byte
  counts and outcome codes, never a key, blob or body; take a log line out of
  either survivor and a frame that goes nowhere is silent again.
- **An artifact id from the other machine is a reference, not a handle.**
  `coordinator.onFetch` answers a `session-bus:fetch`; nothing sends one, so the
  requester half of cross-machine fetch does not exist. Every surface has to say
  so — `publish_artifact`'s description and the note card — because an id
  offered as fetchable that then is not teaches the reader to distrust the whole
  list.
- **A bus address is matched on machine + session; the project id is a LABEL.**
  `addressesSameSession` (`session-bus/address.ts`) is what `handleInbound`
  gates on, and `handleBusInbound` (`host-server.ts`) finds the target project
  from the session id alone. One checkout can be open as more than one project — a
  managed worktree opened in its own right hashes to an id of its own — so the
  two machines legitimately hold different project ids for the same session, and
  comparing them refused every frame forever over a display string. `sameAddress`
  stays strict and stays correct for a session the app names on this bridge's
  own row: both sides of that comparison come from one record. When the ids do
  differ, the bridge says so once (`the other machine addresses session … as
  project …`) — routing no longer depends on it, but the row still renders it.
- **One coordinator answers for every project a host has open, which is what
  makes the machine+session matching above load-bearing rather than academic:**
  a frame from another machine may name a session in any project this machine
  holds, because `addressesSameSession` is machine+session and never
  machine+session+project. What bounds WHO may do that is the relay path: the
  sender must be a machine the account directory vouches for (its signature
  checked against the directory key), and `HostServer.handleBusInbound` refuses
  everything while the remote-access switch is off. A session id is
  `crypto.randomUUID()` (`session-manager.ts`), so naming one is guessing a
  UUID, never enumerating a small keyspace. Project streams no longer carry bus
  frames, so there is no per-project admission step on this path and no route
  table a peer could re-point; what an admitted machine may NAME is every
  session on this one.
- **Every delivery into an agent is rendered, and lands where a boundary is
  observable.** `session-bus/delivery.ts` wraps the other agent's content as
  fenced data — never raw, never a bare instruction — and `delivery-queue.ts`
  holds the line until `busDeliverable` (`work-status.ts`) says the session is
  clear. `DeliveryKindSchema` there is the whole set of queued kinds. An adapter
  that declares no turn-start silently skips the turn half of that gate.
- **The Capability Card travels on the address and may only ever be FENCED.**
  It is `SessionMemberCardSchema` on `SessionMemberRefSchema` (`protocol.ts`),
  observed by that machine's own bridge (`capability-card.ts`), and it is what
  answers OS + repo for a machine this bridge can never reach. Its values are a
  hostname and a repo path — precisely what `authorizeInstruction` reads as a
  grant — so no template may put it in a wrapper, and any kind that carries it
  must stay on the `injectReply` path rather than reaching `instruct`.
- **The no-progress halt is per (sender, target) PAIR** — two agents can trade
  messages that advance nothing forever; a per-machine ceiling would let one
  session spend another's budget, and a per-session one would let a halted pair
  carry on through a third. `session-bus/pair-budget.ts` is pure and the host
  holds the one store (beside the directory), because a halt "cleared only by a
  human" has to outlive a restart. The record is MIRRORED per end, never shared:
  the two ends can be on two machines, so each charges its own copy — outbound in
  `SessionBusCoordinator.message`, inbound in its `onMessage` — and an edit that
  drops either half leaves each end counting only what IT sent, which doubles
  both ceilings and halts one side of a pair without the other. REFUSAL stays in
  `message` alone, the single point every verb leaves through; a gate in the
  loopback API or the MCP tools instead would be one a new caller could be
  written around without noticing. A caller may ASK the same
  question read-only through `SessionBusCoordinator.pairRefusal`, which charges
  nothing and exists so the verb layer can order its own ladder (a halted pair
  aimed at a stopped session has to hear about the halt, which only a human
  lifts). It never replaces the check inside `message`.
- **Nothing on the delivery path may log a character of what was said** — not
  message text, not a summary, not a thrown adapter error's message. A log line
  carries `lineKey`'s digest instead; why a digest and never a prefix is written
  at `line-key.ts`. `session-bus-logging.test.ts` scans the path it drives, so a
  new log site anywhere else is on you.
- **`/session-bus/*` in `api-server.ts` is the loopback route table**, keyed off
  `?terminalId=` — which is what says whose session a request is about, and the
  same slot that resolves an isolated session's checkout. Bus frames route by
  `sessionId` on the project stream, so nothing here carries a `checkoutId` (the
  comment above `session:setup` in `protocol.ts` is the standing reason).

Known gap: artifacts (`session-bus/artifact-store.ts`) are session-scoped with no
cross-context fetch, and are reclaimed only by the delete of the session that
published them — nothing bounds them by age or total size while it lives.

- **The Lead is not a bus member.** `list_sessions` and peer adverts never show it or its workers, a delivery to either is `UNKNOWN_PEER`, and lead-made workers have no bus send tool. Bus lines never lift or narrow what a worker may do for a task: task authorization has one feed, the Lead service (`src/lead/task-authorization.ts`).

## The MCP subcommand

`src/mcp/server.ts` and its `antgrid-bridge mcp` entry are described under
**Adding an agent** (the `mcp/server.ts` bullet): how it is self-invoked, how
`augmentAgentLaunch` injects it per spawn from `AgentSpec.mcp`, and why stdout
and `ANTGRID_API_PORT` are what they are. One thing the session bus adds to it:

- **A tool is DISPATCHED by name, not by whether this process believes the call
  can succeed.** The server holds one tool table and evaluates nothing about the
  caller, so a call it cannot answer must still reach the bridge and be refused
  there — the refusal is the bridge's to author, never the server's to guess.
- **One other table: the Lead profile.** `ANTGRID_MCP_PROFILE=lead` makes the same subcommand serve the `antgrid_lead` server instead of the shared table, only to the project's current Lead. Every call goes to `/lead/tool` with a per-run secret (`ANTGRID_LEAD_SECRET`, minted at each Lead start, held in memory) checked by `resolveLeadCaller` (`src/lead/caller.ts`); the bridge, not the subcommand, writes the `NOT_THE_LEAD` refusal. Never add a Lead tool to the shared table, and never let a worker's MCP config select the Lead profile.

## Isolated sessions (`src/worktrees/`)

The routing model — which message types carry a `checkoutId`, and the app-side set
they are mirrored into by hand — is in `docs/architecture.md`. This is the
host-side lifecycle: what owns what, and where each invariant is written down.

`WorktreeManager` owns managed-worktree lifecycle alone and DERIVES the worktree
path; it accepts one from neither a client nor `SessionManager`. `CheckoutStore`
is the durable record, `CheckoutRuntimeRegistry` the in-memory index of the
per-checkout services `prepareCheckoutRuntime` (`agent-core.ts`) builds.
`project-resolver.ts` answers "which repository is this folder", and it must keep
ANSWERING rather than throwing for a non-repository: `HostServer.open` runs it
first for every project on the machine, Git-backed or not.

- **A managed checkout is state in three places, and only one of them is in the
  project's store dir.** `agents/<projectId>/sessions.json` (`SessionManager`)
  holds the session→checkout binding; `checkouts.json`, in that SAME dir
  (`CheckoutStore`), holds the path and branch; the worktree itself lives under
  `<abDir>/wt/<repo-label>-<4>/<word-pair>-<4>` (`checkout-names.ts`, readable on
  purpose and capped for Windows MAX_PATH) and its branch is an `antgrid/*` ref
  in the user's own repository. Erasing the store dir destroys the only map from
  a session to the two things outside it, so a project-forget must reclaim those
  FIRST — afterwards nothing on the machine says which `wt/` directories and
  `antgrid/*` branches were ours. The readable root name is derived from the
  repository FOLDER, so it cannot be recomputed once that folder is gone:
  removal reads `CheckoutRecord.path`, and `WorktreeManager.projectRoots` keeps
  the pre-rename `wt/<projectId>/` as a candidate for older checkouts.

The rest of the lifecycle is a set of named invariants, each documented at its
own definition and each gated by a test that fails when you break it. Named here
so you know they exist; read the reasoning where it lives.

`worktree-manager.ts` — **nothing deletes a directory it has not proved is its
own** (two projects can share a worktree root; both sweeps gate on
`readCheckoutOwner`, and reclaim removes recorded paths one at a time, never a
blanket `rm`); **`git worktree remove` is the point of no return** and nothing
after it may throw, which is why a kept branch is logged rather than raised and
why `inspect` reads rev-list's EXIT CODE; **a delete Git cannot finish, Antgrid
finishes itself** (`reclaimOwnedPath`, guarded on the path being under
`<abDir>/wt/`, never on store metadata); **naming a holder is why that failure
has its own code** — `WORKTREE_DELETE_HELD` must never gain a
`friendlyErrorCopy` arm in the app or the clause goes silent; **eviction is
wired only into a delete the user just asked for**, never the reconcile sweep,
and a caller acting on a timer passes `evictHolders: false`; **reconcile
may only DELETE on a complete store read**, and **an unowned row whose worktree is gone
must be pruned** (`isStranded` needs both signals). Gated by
`worktree-shared-root`, `worktree-reclaim`, `worktree-reconcile` and
`worktree-manager-failures`.

`session-manager.ts` — **the dirty/unpushed refusal is duplicated on purpose and
must stay in lockstep** with `WorktreeManager.removeNow`, which closes the race
under the project lock; the cold path (`HostServer.deleteColdSession`) has no
preflight and leans entirely on the manager's copy. **A delete is advertised and
refuses**: `SessionManager.deleting` is one in-memory set feeding both the wire
flag and `isCheckoutDeleting`, and its three orderings are load-bearing. Gated by
`session-delete-in-flight`.

**Runtime teardown precedes `git worktree remove`, always, and must take whole
process TREES with it** — Windows walks parent links so the tree kill must be
issued before the leader dies, POSIX needs `processGroupSpawn()` as a
precondition, and orphans are reached only by the kill-on-close job assigned the
instant a pid exists. `terminal-session.ts` (`killProcessTree`),
`win32-process.ts`, and **Stopping an agent** above.

Two more are documented at their definitions and hold no trap worth restating:
`main` is synthesized and never persisted (`checkout-runtime-registry.ts`,
`checkout-types.ts` for the two distinct kind questions), and a rollback is not a
delete (`rollbackPrepared`).
- **`baseRef` is retained without a reader on purpose** — see its comment in
  `worktrees/checkout-types.ts`.

### Checkout setup (`worktree.setup`)

The config schema, the variable table and the `ANTGRID_*` contract are in
`docs/architecture.md`. This is the host-side lifecycle: `CheckoutSetupRunner`
(`worktrees/checkout-setup.ts`) resolves the checkout's own block into a plan
file and runs the whole thing in ONE PTY — the bridge re-invoked under the
hidden `worktree-setup` subcommand (`cli/worktree-setup.ts`), because the
shipped bridge is a compiled single-file executable and `process.execPath` plus
a subcommand is the only self-invocation that works, the same shape
`resolveHookCommand` relies on. One PTY per step would reset the scrollback of
the step that actually failed.

- **Setup runs before the checkout's `services`, and the deferral is the point.**
  `prepareCheckoutRuntime(checkout, { deferServices: true })` holds back the
  `services` block ALONE — watchers, port detection and tunnels still start.
  Auto-starting `bun run dev` against an empty `node_modules` is a guaranteed
  failure the user then has to read past. The deferral and the run are taken
  TOGETHER or not at all, so `runCheckoutSetup` MUST report exactly one of
  `done`/`failed`/`skipped` for every run it is handed — a runner that returned
  nothing leaves that checkout with no services at all. The gate, the empty-steps
  case and the create-reply ordering are on `checkoutSetupPolicy`
  (`session-manager.ts`) and in `checkout-setup.ts`.

The rest of the lifecycle is documented at its definitions and gated by
`checkout-setup.test.ts`: **a `running` state is never persisted** and
`interrupted` is DERIVED from a marker's absence, gated on the checkout still
declaring a block (`DURABLE_SETUP_STATES` in `checkout-types.ts`,
`checkoutSetupPolicy` and the recovery loop in `session-manager.ts`); **the setup
PTY stays in `configuredTerminalIds`** or a Windows delete breaks on its open
handle, and `agent-core`'s `setupTerminalIds` is what still identifies it after
`finish()` has dropped the run; **`suppressOscTitle` must never be set on it**
because step transitions ride the OSC 2 channel that flag suppresses
(`checkout-setup.ts`), while `suppressOscNotifications` IS set.

Three couplings reach into `app/` and so are gated by nothing on this side:
- The setup PTY carries no `type`, which is not the same as hidden — the app's
  ad-hoc list selects by EXCLUDING `agent` and `service`, so `terminal_list_view.dart`
  must keep dropping every id a session's `setup.terminalId` claims, or the user
  gets an interactive tab over a live `bun install` with a close button.
- Its owner row in `terminalOwners` SURVIVES its exit, unlike every other
  terminal's: `sendStatus` routes by that row, so dropping it prunes the
  transcript the banner's "View setup log" reads — exactly when the run failed.
- **The start gate lives on the bridge, in memory.** Under `startAgent:
  afterSetup` (the default `immediate` seeds the gate open and records nothing), a
  `session:start` during a
  run records `pendingStart` (with its `initialPrompt`) and replies `ok: true`; a
  start carrying NO prompt never clears one already queued, because the app gates
  its auto-start paths on `sessionStartQueued` and this is the backstop for the
  path that forgets to. The queue is not the app's so a user who creates a
  session on a phone and locks the screen comes back to a running agent. The
  prompt is never persisted. `session:setup` (`skip`/`cancel`/`rerun`) is the
  only verb over it.

## The project Lead (`src/lead/`)

Users see it as the Orchestrator: every user- and agent-visible word says orchestrator, and worker branches start `orchestrator/`. Code, wire frames, storage and these docs keep `lead`.

- **Off switch.** `leadEnabled()` (`src/lead/enabled.ts`) is the one gate: `ANTGRID_LEAD=0` in the
  bridge's environment means no Lead service, `leadCapable: false` on every descriptor, `/lead/tool`
  answering 503 and every `lead:request` refused `LEAD_DISABLED`. Anything new for the Lead goes
  behind the same function.
- **Containment is best effort and belongs to the vendor CLIs.** The Lead's posture and
  the workers' isolation rest on each CLI's own sandbox, permission and hook settings; Antgrid adds
  no sandbox of its own. Known vendor limits, not fixed here: on Windows Codex's network and
  loopback are not contained, a worker can write the temp directory and its own git admin
  directory and objects, and Codex can spawn sub-agents. Do not write docs or UI copy that promise
  more than that.
- **The Lead is read-only by instruction and the vendor's judgment, not by construction.** It has
  the vendor's shell, web access, the user's MCP servers (minus the session bus, which would make it
  a bus peer, and Claude in Chrome) and Antgrid Memory (the Lead profile in the agents package).
  A Claude Lead runs in Auto, or Default when Auto is unavailable, with its read tools and its own
  Lead tools never asked and no edit, write or agent-spawning tool; a Codex Lead runs in a
  read-only sandbox with on-request approvals judged by Codex's reviewer. Antgrid builds no sandbox
  around it. The bridge's `read_file`/`list_files`/`search` tools still refuse `.git` internals and
  `~/.antgrid*` (`src/lead/read-tools.ts`), but its own shell does not: it can read what the user
  can, reach the bridge's loopback API and read its token, and web pages and MCP results can try to
  steer it. The kept guards (user-quoted tasks and goals, cited proofs, the destructive floor on
  its own sends) are the Lead's tool path and do not depend on the shell. A Lead that does not
  start in an accepted posture (no edit tools, no bus server, Lead server present, mode Auto or
  Default; a Codex thread read-only) is not started.
- **A Lead reads no instruction files.** `CLAUDE.md` and `AGENTS.md` are written for the agents that
  change code, and those still read them. Claude gets `claudeMdExcludes`, Codex
  `project_doc_max_bytes: 0`. Two files have no off switch in the vendor CLIs and still load: a
  managed `CLAUDE.md`, and Codex's own `~/.codex/AGENTS.md`.
- **Custom instructions reach only the Lead, and authorize nothing.** The user's text
  (`src/custom-instructions.ts`, one file per machine, read on every use) is added to a Lead line
  as it is handed over. It is never stored in the outbox, a user message or `taskAuthorization`,
  and never shown to a worker or logged. An unreadable file is not an empty text: it is neither
  reported as removed nor written over. `lead.customInstructionsRead` records the copy this
  conversation has read, so anything new that gives the Lead a fresh conversation must clear it.
  The phone RPC passes the same gate as Memory's (`authorizeNativeApp`). The length limit is
  mirrored by hand as `kCustomInstructionsMax` in `app/lib/lead/custom_instructions.dart`.
- **A user message may back any number of tasks, except one the user put on a task.** That one
  backs no other (`heldByOwnerElsewhere`), whichever tool asks. A message behind a live project
  decision is never evicted or cut while the decision lives.
- **A Lead permission request is a Lead card.** A request the Lead's vendor raises (a
  command its Auto judgment or Codex's reviewer leaves to a person, or any call outside the
  allowlist in Default) becomes an approval of kind `lead_prompt`: `taskId` null, `workerId` the
  Lead's session id. The user answers it through `answer_approval`, unjudged, exactly like a worker
  prompt; the Lead cannot reword it and is not woken for it.
  A request without an allow-once and reject pair is rejected at once, and a Codex Lead's MCP form
  or link elicitation is declined: neither becomes a card.
- **Loopback routes refuse the Lead.** The scheduler (`resolveSchedulerCaller`,
  `src/scheduler-caller.ts`) and `/commands/:name/run` refuse the Lead row and lead-made workers.
  `/memory/*` serves the Lead like any session (`resolveMemoryCaller`, `src/memory.ts`).
  `/session-bus/*` refuses the Lead row and refuses only bus sends from
  lead-made workers. Every route binds the caller by terminal plus live run id. A new loopback
  route that names a caller session must decide the Lead row and workers explicitly.
- **One authorization feed.** Which lines reach a worker and which approvals exist come from the
  Lead service's store (`taskAuthorization`).
  Nothing else (bus lines, schedules, MCP) may widen them. The outbound floor (`gateOutbound`) holds HARD lines
  for the user even when the Lead sends them. `lead_answer` is the only new authorizing `via`;
  `answer` and `plan_ok` never authorize.
- **Antgrid does not look at the commands a worker runs.** A worker runs in the Lead's worker mode,
  computed fresh by `workerModeFor` (`src/lead/worker-mode.ts`): the project setting (Auto,
  Default or Full; default Auto), or Default when the store cannot place the task. Auto is the
  vendor's own judgment, Default the vendor's own default (it asks before edits and commands), Full
  no prompts. A request the vendor raises in any mode becomes a worker prompt card for the user,
  shown as the vendor raised it with Allow once or Deny; the bridge neither judges, classifies nor
  auto-answers it, and it does not wake the Lead (the card shows in the STATE block as waiting for
  the user). Codex Auto escalations are judged by Codex's own reviewer and Codex Full never asks;
  those are documented vendor limits, as is a worker publishing on its own where its tool allows
  it. Workers get no `Bash(...)` rules and no hooks of Antgrid's. What the bridge still holds is
  the Lead's own text to a worker (`gateOutbound`'s hard line).
- **Workers do the work; the Lead checks their claims.** The bridge never runs a proof, a final
  check, a merge or a push. A goal states the confirmation it expects (`expects`); the worker runs
  whatever is needed and says so in its end-of-turn report; the Lead marks the goal done only with
  a citation that appears verbatim in a report of that task's workers (the one check the bridge
  keeps: it anchors the Lead's claim to a worker's words, it does not judge the work), and asks the
  worker when the report lacks the confirmation. Merge goals and pull request goals are proved the
  same way, with git in the Lead's own shell as its look at the branches. A task whose worker merges into
  a base checked out in the user's folder writes outside its copy; a Codex sandbox may block that or
  ask the user. That is a vendor limit, not something Antgrid works around.
- **A folder task shares the user's folder.** A task made with `noBranch` runs its one worker in the
  project folder itself (checkout kind `project`, no gitRoots, no worktree). Nothing but the
  worker's instruction and the vendor mode keeps it from writing there, so it is a documented limit
  like the rest of containment. The Lead starts one on the user's words like any other task, a direct
  question included; the bridge refuses only a base, a new branch or a merge or pull
  request goal on it (`NO_BRANCH_TASK`), and closing it never removes the folder.
- **A session the user hands over stays the user's.** It runs as the task's agent in its own folder,
  on its own branch and with its own conversation, and goes back when the task is closed or
  cancelled, the Lead closes or the user takes it back (`src/lead/commands/hand-over.ts`). Code in `src/lead/` that deletes or
  archives a session, or removes a folder or a branch, must leave these rows out. Ask `workerPlace` where an
  agent may work: `checkoutKind` alone cannot tell a handed-over session from an agent that only
  reads. Taking a session writes the store before its row and giving it back writes the row first,
  so a crash in between leaves it with the user, never contained with nobody managing it. Codex cannot commit in the project
  folder from inside its sandbox (the git directory there is the user's own), so that commit
  becomes a permission request; do not widen its writable roots for it.
- **A stop after a goal is told to the agent, not forced on it.** Nothing pauses an agent that works
  on past one. A `user` stop is the user's: the Lead passes, weakens, removes or drops it only with
  their words from a message recorded after the stop was set (`userStopWords`,
  `src/lead/commands/tasks.ts`), because the message that asked for the stop would otherwise do.
- **Evidence is a path the report named, copied by the bridge.** `mark_goal_done` evidence passes
  only when each cited string occurs verbatim in a report of the task and resolves, without
  symlinks, inside a worker's folder or the task's evidence inbox (`src/lead/evidence.ts`). The app
  reads the copy by evidence id through `get_evidence`; a path never crosses the wire and the reply
  is never cached by the request replay.
- **The report that proves a goal is kept as a file.** It goes to
  `lead-answers/<taskId>.json` beside the store (`src/lead/answers.ts`) as the agent's own Markdown,
  with the ids of the goals it proved; which goal it settles is read from those, never from the text.
  The app does look in the text for the "Not verified" and "Not done" lines, by the labels
  `src/lead/templates.ts` asks agents for.
  The app reads it for every task, but `get_state` gives it to the Lead only for a `noBranch` task,
  where the report is the result. A kept report alone does not make a task answered: `isAnswered`
  (`src/lead/contracts.ts`) also needs `noBranch`, and is mirrored by hand in the app's `LeadTaskModel`.
  `start_worker` with `earlierTaskIds` puts the whole of it in the new agent's folder as a file
  (`src/lead/earlier-answers.ts`), in the user's own folder too when the new task has no branch.
- **Changed files come from each copy's own reflog, not from `base...HEAD`** (`src/lead/changes.ts`):
  agents merge branches shared with other tasks into their copies, which a comparison with the base
  counts as theirs. The reflog goes with the copy, so a turn end saves the result to
  `lead-changes/<taskId>.json` while the copy exists, and a diff runs in the project folder. The app
  sends a file id from the list, never a path or commit. The counts are for the app alone: nothing the
  Lead reads carries them.
- **A tracker is written only on the user's words.** `propose_todos` with a tracker source needs
  `askedBy` and `askedQuote` from an authorizing user message (`NOT_ASKED` otherwise); an update to
  the tracker is a worker goal, or the Lead's own call through the user's connectors when the user
  asked. A link shown to the user opens through the disclosed hyperlink path.
- **Quiet pushes never cover what needs the user.** `lead.quietPushes` can name only the done and
  worker-exit kinds, and `eventForKind` in `push.ts` maps the worker-exit needs-you card to the
  mutable one: that card stays in the app, only its push is the user's to drop. `push.ts` always
  sends approvals, questions, every other needs-you kind and Lead stopped or unavailable.
- **An unanswered question waits.** `ask_user` has no timeout and no assumed answer: the card stays
  open, the open cards are capped (three in the chat and three per task), and only the work that
  depends on it waits. On a finished task it holds neither keep going nor the cleanup timer, and is
  resolved when the task closes.
- **No imposed ending.** How a task ends comes from the user's words as goals the Lead writes (stay
  on the worker's branch, merge into a named branch, push, open a pull request). When a task is
  done the Lead is woken: if the user already said how it ends it adds that goal (`add_goal` reopens
  a done, unclosed task, `reopenedAfterDone`) and tells the worker; otherwise it asks with
  `ask_user`, which accepts a done task, and acts only on the answer. A task with no ending goal is
  done when its goals are proven. There are no hand-off cards or merge/PR buttons.
- **One worker per task.** `startWorker` refuses a second non-gone row for a task; a stopped row
  must be restarted, or handed to a fresh agent with `stop_worker` then `restart_worker` with
  `fresh: true` (same copy and branch, empty conversation, any installed `tool`). Parallel
  work is separate tasks. `MAX_WORKERS_PER_LEAD` stays as the cost guard.
- **The Lead is given tools and facts, not flows.** A command refuses only for a kept guard (user-quoted
  words, cited proof, the destructive floor, user-only actions, caps) or a real conflict such as two
  live writers on one branch. A rule that would only suit one or two flows belongs in
  `lead-instructions.ts` as guidance, and event and tool text states facts and what a tool refuses,
  not the next call. No freeze runs on a clock. The one close that does is the cleanup timer: it closes a
  done or cancelled task with nothing open on it (approval, needs-you card other than
  `lead_question` or `cleanup_held`, a worker's question) once the user's period has passed since it
  finished or since the user last answered a card on it or cited it (an answer must reach the Lead
  before the task can close), on the hourly tick and once at start-up, whether or not the Lead is
  open. `cleanup-rules.ts` owns the period and the grace given after a long absence or a shorter
  period. Besides it, the Lead's own wakes and the return after a usage limit are the only timers.
- **Ready for review is not Done.** A `done` task that is not closed is shown as Ready for review,
  or as Answered when `isAnswered` says so; the timer treats both alike. Only the user or the cleanup
  timer closes it, and only a closed one is Done. A closed done or
  cancelled task that had started is also written to the done record beside the store (`done-log.ts`),
  which outlives pruning; `list_done` pages it with or without an open Lead.
- **At the agent limit an idle finished agent gives way.** Starting one stops the agent of a done or
  cancelled task (copy and row kept), never one mid-turn or in the user's control.
- **A worker stall is a notice, not a hold.** A turn that ended to wait (on the user, or on its own
  background work, `BackgroundWaits`) is not counted. After several turn ends without progress the Lead is
  told (`no_progress`, again after every further run of turns without progress) and decides; nothing blocks it from messaging the worker. The only hold
  left is the user's `lead_stopped`.
- **Copy cleanup never deletes a named branch.** A task's `newBranch` is the user's own branch
  name, so removing its copy keeps the branch even when it reads as merged (an empty new branch is
  an ancestor of its base). A clean copy loses its folder; its branch goes only when its work is in
  the base or a done merge goal's target, otherwise the branch is kept. A change that is only line
  endings counts as clean (`copyDirty`). A dirty copy, one the task does not own and one whose
  commits are on no branch are kept whole. A removal Windows holds is retried on each tick; the timer's card waits a
  day, a manual Close raises it at once. Each tick also looks again at the kept copies of closed tasks
  (`recheckKeptCopies`): one goes only after a day removable at one commit, and never while any session row on it,
  anyone's, is running or unarchived; the timer's retry of a held copy waits for that too. A folder that is missing while its record exists stays, since a drive can be
  unplugged. Only the user removes what would lose something (`list_kept_copies`, `remove_kept_copy`, refused once
  the folder differs from what they were shown); uncommitted or loose work always keeps its branch.
- **Store mutations are claim, work, commit.** The store lock is never held across git, a session
  start or a delete; the commit step re-reads the task, because one held across an await is stale.
- **Restart is not a crash.** `beginShutdown()` runs before sessions close, and `start()` resumes
  workers and withdraws prompts that died with the process.
- Worker branches are `lead/<task>/<worker>`, or `antgrid-lead/…` when a branch named `lead`
  exists (`src/lead/branch-names.ts`), or the user's named new branch (`task.newBranch`), made from
  its base by the normal new-session worktree flow; an existing name is refused `BRANCH_EXISTS`.
- `lead dump` prints a project's `lead.json` with every text field replaced by its length; use it
  for a store problem instead of reading the file.
- The gate is `bun run --filter antgrid-evals test:evals:lead`; its scripted drivers load only
  under `ANTGRID_EVAL_TEST=1` with a script path. `test:evals:lead-live` drives real agents and
  runs only with `ANTGRID_LIVE_LEAD=1`.
