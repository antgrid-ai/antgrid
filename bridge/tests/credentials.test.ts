import { test, expect } from "bun:test";
import { BootstrapPayloadSchema } from "../src/auth/credentials";

test("accepts an optional ownerPid and surfaces it", () => {
  const r = BootstrapPayloadSchema.safeParse({
    firstProject: { projectId: "p", projectPath: "/tmp/p", mode: "local" },
    ownerPid: 4242,
  });
  expect(r.success).toBe(true);
  if (r.success) expect(r.data.ownerPid).toBe(4242);
});

test("ownerHoldsStdin is optional and surfaced when set", () => {
  const base = { firstProject: { projectId: "p", projectPath: "/tmp/p", mode: "local" } };
  const absent = BootstrapPayloadSchema.safeParse(base);
  expect(absent.success).toBe(true);
  if (absent.success) expect(absent.data.ownerHoldsStdin).toBeUndefined();
  const set = BootstrapPayloadSchema.safeParse({ ...base, ownerHoldsStdin: true });
  expect(set.success).toBe(true);
  if (set.success) expect(set.data.ownerHoldsStdin).toBe(true);
  expect(BootstrapPayloadSchema.safeParse({ ...base, ownerHoldsStdin: "yes" }).success).toBe(false);
});

test("accepts an optional ownerBuild and surfaces it verbatim", () => {
  const r = BootstrapPayloadSchema.safeParse({
    firstProject: { projectId: "p", projectPath: "/tmp/p", mode: "local" },
    ownerBuild: "1.20662.412 (0f3b1c) 2026-08-21T00:00:00Z",
  });
  expect(r.success).toBe(true);
  // Opaque to the host — it is echoed into host.json, never interpreted.
  if (r.success) expect(r.data.ownerBuild).toBe("1.20662.412 (0f3b1c) 2026-08-21T00:00:00Z");
  // An app predating the field still boots a host.
  expect(BootstrapPayloadSchema.safeParse({ ownerPid: 1 }).success).toBe(true);
});

test("rejects a non-positive ownerPid", () => {
  for (const ownerPid of [0, -1, 1.5]) {
    const r = BootstrapPayloadSchema.safeParse({
      firstProject: { projectId: "p", projectPath: "/tmp/p", mode: "local" },
      ownerPid,
    });
    expect(r.success).toBe(false);
  }
});

// Consent is optional on the wire (an older app, the CLI, a test sends none)
// and index.ts resolves its ABSENCE to off — so the schema's job is only to
// keep a present value honest, never to supply one.
test("telemetryEnabled is optional and must be a boolean when present", () => {
  const base = { firstProject: { projectId: "p", projectPath: "/tmp/p", mode: "local" } };
  // `.success` asserted separately: `.data?.x` is undefined both for a payload
  // that parsed WITHOUT the field and for one the schema rejected outright, so
  // on its own it cannot tell "optional" from "no longer accepted".
  const absent = BootstrapPayloadSchema.safeParse(base);
  expect(absent.success).toBe(true);
  expect(absent.data?.telemetryEnabled).toBeUndefined();
  expect(BootstrapPayloadSchema.safeParse({ ...base, telemetryEnabled: true }).data?.telemetryEnabled).toBe(true);
  expect(BootstrapPayloadSchema.safeParse({ ...base, telemetryEnabled: false }).data?.telemetryEnabled).toBe(false);
  expect(BootstrapPayloadSchema.safeParse({ ...base, telemetryEnabled: "yes" }).success).toBe(false);
});
