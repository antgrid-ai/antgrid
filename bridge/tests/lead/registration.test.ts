import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { AbMessageSchema, CHECKOUT_VARIABLE_MESSAGE_TYPES, createMessage, parseMessage } from "../../src/protocol";
import { DeliveryKindSchema } from "../../src/session-bus/delivery-queue";
import { LeadDeliveryKindSchema } from "../../src/lead/templates";

const src = (rel: string) => readFileSync(join(import.meta.dir, "../../src", rel), "utf8");
const LEAD_TYPES = ["lead:request", "lead:result", "lead:state", "lead:notice"] as const;

function block(text: string, start: string): string {
  const i = text.indexOf(start);
  expect(i).toBeGreaterThanOrEqual(0);
  return text.slice(i, text.indexOf("]);", i));
}

describe("lead message registration", () => {
  test("the lead types are in KNOWN_TYPES, the union and handled by a case in agent-core", () => {
    const known = block(src("protocol.ts"), "const KNOWN_TYPES = new Set<string>([");
    const union = block(src("protocol.ts"), "export const AbMessageSchema = z.discriminatedUnion(");
    const core = src("agent-core.ts");
    for (const type of LEAD_TYPES) {
      expect(known).toContain(`"${type}"`);
      expect(core).toContain(`case "${type}"`);
    }
    for (const name of ["LeadRequestMessage", "LeadResultMessage", "LeadStateMessage", "LeadNoticeMessage"]) {
      expect(union).toContain(name);
    }
    expect(AbMessageSchema.options.map((o) => o.shape.type.value)).toEqual(expect.arrayContaining([...LEAD_TYPES]));
  });

  test("a lead frame survives the wire parse", () => {
    const raw = JSON.stringify(createMessage("lead:request", { requestId: "r1", action: { kind: "open", tool: "claude-code" } } as never));
    expect(parseMessage(raw)?.type).toBe("lead:request");
  });

  test("a handler:* frame parses to null", () => {
    const frame = { id: "x", timestamp: 0, projectId: "p", terminalId: "t" };
    expect(parseMessage(JSON.stringify({ ...frame, type: "handler:configure", armed: true }))).toBeNull();
    expect(parseMessage(JSON.stringify({ ...frame, type: "handler:status", sessions: [], snapshots: [] }))).toBeNull();
  });

  test("lead:state is replayed to a late subscriber", () => {
    expect(block(src("message-bus.ts"), "const REPLAY_TYPES: ReadonlySet<string> = new Set([")).toContain('"lead:state"');
  });

  test("the lead types are not checkout-variable", () => {
    for (const type of LEAD_TYPES) expect(CHECKOUT_VARIABLE_MESSAGE_TYPES.has(type)).toBe(false);
  });

  test("the session row and the agent descriptor carry the lead fields", () => {
    const protocol = src("protocol.ts");
    const entry = block(protocol, "const SessionEntrySchema = z.object({");
    expect(entry).toContain("role:");
    expect(entry).toContain("leadTaskId:");
    const descriptor = block(protocol, "const AgentDescriptorSchema = z.object({");
    expect(descriptor).toContain("leadCapable:");
    expect(descriptor).toContain("leadUnavailable:");
  });

  test("the persisted row and the wire row agree on the lead fields", () => {
    const persisted = src("session-manager.ts");
    expect(persisted).toMatch(/role\?: "lead" \| "unreadable";/);
    expect(persisted).toMatch(/leadTaskId\?: string;/);
    expect(src("protocol.ts")).toContain('role: z.enum(["lead", "unreadable"]).optional()');
  });

  test("the lead kinds are not in the bus DeliveryKindSchema", () => {
    const bus = new Set<string>(DeliveryKindSchema.options);
    for (const kind of LeadDeliveryKindSchema.options) expect(bus.has(kind)).toBe(false);
  });
});
