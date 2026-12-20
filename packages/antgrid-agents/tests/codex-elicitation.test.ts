import { describe, it, expect } from "bun:test";
import { planElicitation, verificationFailureReason } from "../src/structured/mcp-elicitation";

describe("planElicitation", () => {
  it("flattens a flat form schema into typed questions", () => {
    const plan = planElicitation({
      mode: "form",
      message: "Configure",
      requestedSchema: {
        type: "object",
        properties: {
          env: { type: "string", enum: ["dev", "prod"] },
          confirmed: { type: "boolean" },
          name: { type: "string" },
          count: { type: "number" },
        },
      },
    });
    expect(plan.mode).toBe("form");
    if (plan.mode !== "form") return;
    const [env, confirmed, name, count] = plan.questions;
    expect(env?.kind).toBe("single_select");
    expect(env?.options?.map((o) => o.label)).toEqual(["dev", "prod"]);
    expect(env?.coerce("1")).toBe("prod");
    expect(confirmed?.kind).toBe("single_select");
    expect(confirmed?.coerce("yes")).toBe(true);
    expect(confirmed?.coerce("no")).toBe(false);
    expect(name?.kind).toBe("text");
    expect(name?.coerce("abc")).toBe("abc");
    expect(count?.kind).toBe("text");
    expect(count?.coerce("3")).toBe(3);
  });

  it("maps url mode to a done/decline single_select", () => {
    const plan = planElicitation({ mode: "url", message: "Sign in", url: "https://x.test/auth" });
    expect(plan.mode).toBe("url");
    if (plan.mode !== "url") return;
    expect(plan.question.kind).toBe("single_select");
    expect(plan.question.prompt).toContain("https://x.test/auth");
    expect(plan.question.options?.map((o) => o.id)).toEqual(["done", "decline"]);
  });

  it("gives openai/form and openaiForm the typed form when their schema is flat", () => {
    for (const mode of ["openai/form", "openaiForm"]) {
      const plan = planElicitation({
        mode, message: "Deploy",
        requestedSchema: { type: "object", properties: { env: { type: "string", enum: ["dev", "prod"] } }, required: ["env"] },
      });
      expect(plan.mode).toBe("form");
      if (plan.mode === "form") expect(plan.questions[0]?.coerce("0")).toBe("dev");
    }
  });

  it("falls back to a JSON question for openai/form and non-flat schemas", () => {
    expect(planElicitation({ mode: "openai/form", message: "m", requestedSchema: {} }).mode).toBe("json-fallback");
    expect(planElicitation({
      mode: "openaiForm",
      message: "m",
      requestedSchema: { type: "object", properties: { tags: { type: "array", items: { type: "string" } } } },
    }).mode).toBe("json-fallback");
    expect(planElicitation({ mode: "openaiForm", message: "m", requestedSchema: { properties: [] } }).mode)
      .toBe("json-fallback");
    expect(planElicitation({
      mode: "form",
      message: "m",
      requestedSchema: { type: "object", properties: { nested: { type: "object" } } },
    }).mode).toBe("json-fallback");
    const plan = planElicitation({ mode: "form", message: "m" }); // no schema at all
    expect(plan.mode).toBe("json-fallback");
    if (plan.mode === "json-fallback") expect(plan.question.kind).toBe("text");
  });

  it("turns an empty-properties form into a confirmation, never a silent accept", () => {
    const plan = planElicitation({
      mode: "form",
      message: "Allow Chrome to access http://localhost:3000?",
      requestedSchema: { type: "object", properties: {} },
    });
    expect(plan).toEqual({ mode: "confirm", message: "Allow Chrome to access http://localhost:3000?", persist: [] });
  });

  it("reads the remembered scopes codex offers from _meta.persist", () => {
    const confirm = (persist: unknown) => planElicitation({
      mode: "form", message: "m", requestedSchema: { type: "object", properties: {} }, _meta: { persist },
    });
    expect(confirm(["session", "always"])).toMatchObject({ persist: ["session", "always"] });
    expect(confirm("always")).toMatchObject({ persist: ["always"] });
    expect(confirm(["forever", 3])).toMatchObject({ persist: [] });
  });

  it("plans openai/userVerification as a title, description and challenge card", () => {
    expect(planElicitation({
      mode: "openai/userVerification", title: "Approve payment", description: "Send $5 to Ada", challenge: "AQID",
      _meta: null, serverName: "pay",
    })).toEqual({ mode: "verify", title: "Approve payment", description: "Send $5 to Ada", challenge: "AQID" });
  });

  it("reports a failed verify call by codex's closed reason, never its message", () => {
    const rpc = Object.assign(new Error("Touch ID cancelled by user"), { data: { type: "cancelled", reason: "userCancelled" } });
    expect(verificationFailureReason(rpc)).toBe("userCancelled");
    expect(verificationFailureReason(new Error("json-rpc request timed out after 120000ms: userVerification/verify")))
      .toBe("timeout");
    expect(verificationFailureReason(new Error("codex stream closed"))).toBe("providerError");
  });
});
