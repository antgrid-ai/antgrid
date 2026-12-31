# The project Lead (`bridge/src/lead/`)

The Lead plans, starts workers and reports to the user; the workers change code. Read
this before changing anything here, or any code elsewhere that decides what the Lead or
one of its workers may do. Paths are relative to `bridge/` unless they name another component.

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
  computed fresh by `workerModeFor` (`src/lead/worker-mode.ts`), so a change reaches running workers
  at once: the project setting (Auto,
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
- **A session the user hands over stays the user's.** Only the user hands one over. It runs as the
  task's agent in its own folder, on its own branch and beside its uncommitted changes, and goes back
  when the task is closed or cancelled, the Lead closes or the user takes it back
  (`src/lead/commands/hand-over.ts`). Code that deletes or archives a session, or removes a folder or a
  branch, must leave these rows out. Ask `workerPlace` where an agent may work: `checkoutKind` alone
  cannot tell a handed-over session from an agent that only reads. Taking a session writes the store
  before its row and giving it back writes the row first, so a crash in between leaves it with the
  user. Codex cannot commit in the project folder from inside its sandbox (the git directory there is
  the user's own), so that commit becomes a permission request; do not widen its writable roots for it.
- **A stop after a goal is told to the agent, not forced on it.** Nothing pauses an agent that works
  on past one. A `user` stop is the user's: the Lead passes, weakens, removes or drops it only with
  their words from a message recorded after the stop was set (`userStopWords`,
  `src/lead/commands/tasks.ts`), because the message that asked for the stop would otherwise do.
- **Evidence is a path the report named, copied by the bridge.** A goal that needs a
  file as proof is marked `needsEvidence`. `mark_goal_done` evidence passes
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
  or as Answered when `isAnswered` says so (something to read, so it is not counted for review); the
  timer treats both alike. Only the user or the cleanup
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
