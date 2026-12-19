// Best-effort flatten of one MCP elicitation request onto agent:question
// primitives. The rule from the design spec: always surface SOMETHING — never
// silently auto-decline, never block. Shapes verified against
// codex-rs/app-server-protocol/src/protocol/v2/mcp.rs (mode tags "form",
// "openai/form", "openaiForm", "url", "openai/userVerification";
// McpElicitationSchema is a flat object-of-primitives).

import { z } from "zod";

export const McpElicitationContentSchema = z.record(z.string(), z.union([
  z.string(), z.number(), z.boolean(), z.array(z.string()),
]));
export type McpElicitationContent = z.infer<typeof McpElicitationContentSchema>;

export type FlatQuestion = {
  name: string;
  kind: "single_select" | "text";
  prompt: string;
  options?: Array<{ id: string; label: string }>;
  coerce: (value: string) => unknown;
};

/** How long an accepted confirmation may be remembered, from `_meta.persist`. */
export type ElicitationPersist = "session" | "always";

export type ElicitationPlan =
  | { mode: "form"; questions: FlatQuestion[] }
  | { mode: "confirm"; message: string; persist: ElicitationPersist[] }
  | { mode: "url"; question: FlatQuestion }
  | { mode: "verify"; title: string; description: string; challenge: string }
  | { mode: "json-fallback"; question: FlatQuestion };

// Codex lists the scopes it will remember an approval for, e.g.
// persist: ["session", "always"]; the browser plugin sends one bare string.
function persistScopes(meta: any): ElicitationPersist[] {
  const raw = meta?.persist;
  const list: unknown[] = Array.isArray(raw) ? raw : raw == null ? [] : [raw];
  return (["session", "always"] as const).filter((s) => list.includes(s));
}

const PERSIST_LABELS: Record<ElicitationPersist, string> = {
  session: "Allow for session",
  always: "Always allow",
};

/** Permission options for a confirm plan: Allow, any offered scopes, Deny. */
export function confirmOptions(persist: readonly ElicitationPersist[]) {
  return [
    { optionId: "ok", label: "Allow", kind: "allow_once" as const },
    ...persist.map((s) => ({ optionId: s, label: PERSIST_LABELS[s], kind: "allow_always" as const })),
    { optionId: "no", label: "Deny", kind: "reject" as const },
  ];
}

/** The elicitation result for a confirmOptions answer; null = retracted. The
 *  remembered scope rides back in _meta.persist, where codex and the browser
 *  plugin both read it. */
export function confirmReply(optionId: string | null) {
  if (optionId === null) return { action: "cancel" as const };
  if (optionId === "no") return { action: "decline" as const };
  return {
    action: "accept" as const,
    content: {},
    ...(optionId === "ok" ? {} : { _meta: { persist: optionId } }),
  };
}

/** Permission options for a verify plan. */
export const VERIFY_OPTIONS = [
  { optionId: "verify", label: "Verify", kind: "allow_once" as const },
  { optionId: "decline", label: "Decline", kind: "reject" as const },
];

/** A verification that ended without a proof. Codex reads only this closed
 *  reason (codex-rs rmcp-client UserVerificationReason) and drops unknown ones. */
export function verificationRefusal(action: "decline" | "cancel", reason: string) {
  return { action, _meta: { "openai/userVerificationReason": reason } };
}

/** The verification reason for a failed `userVerification/verify` call: the
 *  RPC error's closed `data.reason` when codex sent one. */
export function verificationFailureReason(err: unknown): string {
  const reason = (err as { data?: { reason?: unknown } } | null)?.data?.reason;
  if (typeof reason === "string" && reason) return reason;
  const message = err instanceof Error ? err.message : String(err);
  return message.includes("timed out") ? "timeout" : "providerError";
}

export function planElicitation(p: any): ElicitationPlan {
  const message = String(p?.message ?? "");
  if (p?.mode === "openai/userVerification") {
    return {
      mode: "verify",
      title: String(p?.title ?? ""),
      description: String(p?.description ?? ""),
      challenge: String(p?.challenge ?? ""),
    };
  }
  if (p?.mode === "url") {
    return {
      mode: "url",
      question: {
        name: "url",
        kind: "single_select",
        prompt: `${message}\n${String(p?.url ?? "")}`.trim(),
        options: [
          { id: "done", label: "Done — I opened the link" },
          { id: "decline", label: "Decline" },
        ],
        coerce: (v) => v,
      },
    };
  }
  // "openai/form" and its successor "openaiForm" carry a free JSON schema
  // rather than MCP's flat one; when it happens to be flat it gets the same
  // typed questions, otherwise the JSON fallback below.
  if (p?.mode === "form" || p?.mode === "openai/form" || p?.mode === "openaiForm") {
    const props = p?.requestedSchema?.properties;
    if (props && typeof props === "object" && !Array.isArray(props)) {
      // A form with no fields asks only accept-or-decline. Codex sends every
      // MCP tool-call approval this way (its own and the browser plugin's), so
      // it must surface as Allow/Deny: a JSON text prompt left `{}` as the
      // only answer that accepted.
      if (Object.keys(props).length === 0) {
        return { mode: "confirm", message, persist: persistScopes(p?._meta) };
      }
      const questions: FlatQuestion[] = [];
      let flat = true;
      for (const [name, schema] of Object.entries<any>(props)) {
        const prompt = `${message}\n${name}`.trim();
        if (Array.isArray(schema?.enum)) {
          const values: unknown[] = schema.enum;
          questions.push({
            name, kind: "single_select", prompt,
            options: values.map((v, i) => ({ id: String(i), label: String(v) })),
            coerce: (v) => {
              const i = Number(v);
              return Number.isInteger(i) && i >= 0 && i < values.length ? values[i] : v;
            },
          });
        } else if (schema?.type === "boolean") {
          questions.push({
            name, kind: "single_select", prompt,
            options: [{ id: "yes", label: "Yes" }, { id: "no", label: "No" }],
            coerce: (v) => v === "yes",
          });
        } else if (schema?.type === "string") {
          questions.push({ name, kind: "text", prompt, coerce: (v) => v });
        } else if (schema?.type === "number" || schema?.type === "integer") {
          questions.push({ name, kind: "text", prompt, coerce: (v) => Number(v) });
        } else {
          flat = false;
          break;
        }
      }
      if (flat) return { mode: "form", questions };
    }
  }
  // A non-flat or missing schema, or an unrecognized mode: one free-text
  // question asking for a JSON object.
  return {
    mode: "json-fallback",
    question: {
      name: "json",
      kind: "text",
      prompt: `${message}\nAnswer with a JSON object matching the requested schema.`.trim(),
      coerce: (v) => v,
    },
  };
}
