# End-to-end tests (`evals/`)

These start real bridges, relays, terminals and sometimes real agents. Run them only on purpose,
never in a sweep: `bun run --filter antgrid-evals test:evals`. Narrower suites are the
`test:evals:*` scripts in `package.json`.

- **`setupTestEnv()` is the starting point.** It starts an in-process control relay with a fake
  license gate, spawns a real bridge with an explicit loopback Iroh endpoint, enrolls an
  account-trusted app endpoint, and establishes the native payload session with its plaintext hello.
  There is no pairing frame and no WebSocket fallback for payloads.
- `createTestProject()` makes a temporary project with an `antgrid.yaml` and sample files.
- **Project verbs run on the host-owned project stream** (`openProjectStream` and `sendOnStream`,
  helpers in `support/`). State comes from `pullStateSnapshot()`; never race a live
  `agent:projects` push.
- Central authentication tests may use the WebSocket alone.
- The merge-gate suites are `tests/gate-*.test.ts`. `test:evals` runs `scenarios/` and `tests/`;
  gates that need a native DLL or the Rust relay stay separate scripts in `package.json`.
