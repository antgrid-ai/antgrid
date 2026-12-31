# The session bus (`bridge/src/session-bus/`)

Paths are relative to `bridge/` unless they name another component. How a message travels end to end is in
`docs/architecture.md` (The session bus).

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
