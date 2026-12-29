# Agent adapters

This MPL-2.0 workspace owns built-in agent definitions, provider implementations,
normalized event schemas, shared chat state, and external integration assets.
The bridge owns account authorization, encrypted transport, checkout selection,
process containment, and durable session state.

Public exports are declared in `package.json`. Import `antgrid-agents/contracts`
for adapter interfaces without loading provider SDKs, `antgrid-agents/builtins`
for the trusted built-in registry, and `antgrid-agents/assets` to materialize
integration files. Package code must never import bridge internals.

The host creates `createAgentRuntime({ registry, host })` from
`antgrid-agents/runtime`. Each runtime snapshots its definitions and binds logging,
state storage, hook resolution, and process services to its own operations.
Hosts exposing session tools also provide `mcpCommand()`, and may provide
`memoryMcpCommand()` for the independent `antgrid-memory` server. The optional adapter
`mcp.inject` operation receives those commands and supplies its own configuration
or arguments. Hook and MCP injection fail independently, so losing one does not
remove the other integration.

Adapters may opt into validated model-visible hook output through
`HookProfile.stdout`. The bridge requests settings with inherited live caller
identity, while the adapter validates the reply and emits its fixed provider
format. Codex uses this for static memory guidance at `SessionStart`; OpenCode
uses its terminal plugin's `context` session hook and the same guidance asset.
Neither path injects memory records. Disabled, paused or unavailable memory
produces no guidance; saves still recheck settings in the memory service.

Terminal adapters
receive semantic conversation intent and a host-selected working directory;
their launch preparation may be asynchronous. Raw shell input remains distinct
from ordinary argv. Resources allocated during preparation belong to the run and
must be released on cancellation, failed dispatch, or termination.

Adapter authors use `contracts`, `events`, `registry`, and `runtime` as the
extension boundary. Register an `AgentDefinition` with `apiVersion: AGENT_API_VERSION`,
a stable hook alias (or null), and a `create(host)` factory. Runtime construction
rejects incompatible API versions and invalid registrations. The public-only
example in `tests/fixtures/service-adapter.ts` demonstrates a non-CLI adapter.

`cli` is optional. An adapter can implement asynchronous `discover` and
`prepareTerminal`, and provide headless `run` or update `check`/`apply` operations.
Conversation, approval, and observation capabilities describe behavior; CLI flags
live under `cli`. Headless operations declare their history guarantee and return
normalized usage. Availability does not require an executable path.

Register resources with the supplied run scope immediately after allocation,
including resources allocated before preparation completes. Observe its abort
signal and emit through its guarded sink. Teardown waits for tracked acquisition
and cleanup, attempts every cleanup, and retains failures. Terminal `attach`
represents readiness; adapter prompt delivery runs after attachment. Driver
`start()` resolves readiness and reports native identity through its callback.

Register built-ins in `src/agents/registry.ts`. Native IDs and hook aliases must
remain stable across releases because saved sessions and trusted hook commands
refer to them. The registry validates duplicate IDs and aliases. Dynamic plugin
installation and loading are intentionally outside this package's current scope.

Normalized payload schemas live in `src/payloads.ts`; bridge composes its wire
metadata around those schemas. Runtime events retain event IDs and timestamps,
including historical replay timestamps. Replays remain atomic batches.

Assets use Bun text imports so compiled executables carry their contents.
`materializeAgentAssets` writes content-addressed files into host-selected storage.
Do not delete an old content directory while an external agent may still use it.
`refreshInstalledHooks` updates the `hooks/` scripts inside those old directories,
because project settings files written by the installer keep pointing at them.

Run tests and typechecks from the workspace root:

```text
bun run --filter antgrid-agents test
bun run --filter antgrid-agents typecheck
bun run --filter antgrid-agents smoke:assets
bun run --filter antgrid-bridge test
bun run --filter antgrid-bridge typecheck
```

`scripts/smoke-assets.ts` can be compiled with Bun and run from a temporary
directory outside the checkout to verify external Bun and Node asset loading.

OpenCode requires **2.0.0 or later** in both terminal and chat mode. Unsupported
versions fail before the session starts with an `opencode upgrade --major` instruction.
Chat uses the native V2 client and API; terminals use `--standalone` so each
process retains its own Antgrid MCP identity. Native config, plugins, instructions,
permissions, providers and credentials remain owned by OpenCode.

To verify against a real binary, set `OPENCODE_SMOKE_BINARY` to its absolute path
and run `bun run --filter antgrid-agents smoke:opencode`. The opt-in smoke test
uses isolated configuration and storage, a local model fixture and local MCP
fixtures. It verifies native user plugins, Antgrid's V2 terminal plugin, streaming
chat, permissions, forms, forks, revert and transcript storage across restarts
without paid model calls. The native smoke has been verified with OpenCode 2.2.5.
