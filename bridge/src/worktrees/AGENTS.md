# Isolated sessions (`bridge/src/worktrees/`)

Paths are relative to `bridge/` unless they name another component. Read this before changing how a
checkout is created, set up, stopped or deleted, `session-manager.ts` and
`terminal-session.ts` included.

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
`win32-process.ts`, and **Stopping an agent** in `bridge/AGENTS.md`.

Two more are documented at their definitions and hold no trap worth restating:
`main` is synthesized and never persisted (`checkout-runtime-registry.ts`,
`checkout-types.ts` for the two distinct kind questions), and a rollback is not a
delete (`rollbackPrepared`).
- **`baseRef` is retained without a reader on purpose** — see its comment in
  `worktrees/checkout-types.ts`.

## Checkout setup (`worktree.setup`)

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
