import { createHmac } from "node:crypto";
import type { AbMessage } from "../protocol";
import { logger } from "../logger";
const log = logger.child({ component: "push-dispatcher" });
import { composePush, type ComposedPush } from "./compose";

const MAX_BODY_LEN = 480; // keep the sealed payload well under FCM's ~4 KB data cap
// The title is a session name (protocol.ts SessionEntry), which nothing upstream
// bounds. Oversizing it is silent data loss, not a truncated toast: the relay Zod-
// rejects a `box` over 8192 base64 chars before forwarding, and a rejected deliver
// produces no push:result, so the notification simply never exists.
const MAX_TITLE_LEN = 120;

export interface PushTarget {
  pushToken: string;
  provider: "fcm" | "apns";
  pushPubkey: string;
}

export interface PushDispatcherDeps {
  projectId: string;
  /** True when the phone can't receive in-band and a fallback push should fire.
   *  This is the SUPPRESSION union (peer offline OR app backgrounded), not bare
   *  peer-offline — a connected-but-backgrounded phone must still push. */
  shouldFallback: () => boolean;
  /** The phones eligible to receive this notification; empty means nowhere to
   *  send. Plural because with no live peer the agent can't know which allowed
   *  device the user holds — see resolveTargets in project-core.ts. */
  resolveTargets: () => PushTarget[];
  /** The bare machine deviceUuid this host registers under. A getter because
   *  host-server reads it off the live machine socket's identity, which may
   *  not exist yet at construction time. */
  machineUuid: () => string;
  /** True when the Handler is armed on that slot. One block must cost one push,
   *  and an armed slot has two producers for the agent's question: the hook's
   *  own `notification:push` and the forced escalation the same hook invocation
   *  raises, which reaches here as `handler:escalation` carrying the same
   *  sentence. Absent means unarmed, which keeps the notification — for an
   *  unarmed session it is the only thing that ever says what was asked. */
  isHandlerArmed?: (terminalId: string) => boolean;
  /** True when the Handler will announce this slot's work finishing itself, so
   *  the agent's per-turn `task_complete` is noise. Absent keeps the push. */
  handlerOwnsCompletion?: (terminalId: string) => boolean;
  /** True for a session whose own agent notifications must not reach a phone
   *  because something else announces it (the Lead's workers and its own row). */
  suppressAgentPush?: (terminalId: string) => boolean;
  seal: (json: string, recipientPushPubkeyB64: string) => { epk: string; box: string };
  deliver: (token: string, provider: "fcm" | "apns", blob: { epk: string; box: string }, collapseKey: string) => void;
}

/**
 * The opaque per-thread key APNs collapses on, so a newer push for a session
 * (or for the project, when no session is named) replaces the older one on the
 * device instead of stacking. The relay forwards it to APNs only; FCM's cap of
 * four collapse keys per device would drop whole threads (relay fcm.ts).
 *
 * An escalation is its own thread, keyed by its `escalationId`: it is the one
 * push the user must answer, and the session it names keeps pushing after it,
 * so sharing the session's key would let a later "idle" erase the question.
 *
 * Keyed by the phone's push pubkey because the relay never sees that key — it
 * travels only over the peer stream in push:register — so the relay, which
 * forwards this in the clear, cannot recompute it or dictionary-attack it back
 * to a project or session; it learns only "same thread as an earlier push".
 * Must stay inside the wire's collapseKey charset and length (antgrid-wire
 * push-protocol.ts).
 */
export function pushCollapseKey(
  pushPubkey: string,
  machineUuid: string,
  projectId: string,
  terminalId: string | undefined,
  collapseSuffix?: string,
): string {
  const thread = `${machineUuid}\n${projectId}\n${terminalId ?? ""}`;
  return createHmac("sha256", Buffer.from(pushPubkey, "utf8"))
    .update(collapseSuffix === undefined ? thread : `${thread}\n${collapseSuffix}`)
    .digest("base64url")
    .slice(0, 32);
}

/**
 * Observes OUTBOUND user-facing messages and, when the paired phone can't
 * receive in-band (relay socket offline OR app backgrounded — the suppression
 * union), seals a notification payload to the phone's persistent push key and
 * hands the ciphertext to the relay (via deps.deliver → push:deliver). The live
 * in-band path handles the not-suppressed case, so we no-op then.
 */
export function createPushDispatcher(deps: PushDispatcherDeps) {
  function sendComposed(composed: ComposedPush, collapseSuffix?: string): void {
    // Past this point every return path drops a user-facing notification, and
    // each one is otherwise indistinguishable from "the agent never notified".
    // Log at most one line per notification (composePush already filtered the
    // firehose down to notification:push / handler:escalation).
    if (!deps.shouldFallback()) {
      // info, not debug: this is the ONLY signal that a notification existed
      // at all. At debug it's indistinguishable from the agent never notifying,
      // which sends anyone debugging push off hunting a message that was in
      // fact delivered in-band. One line per turn on a relay-paired project.
      log.info("push: %s not sent — phone can receive in-band", composed.kind);
      return;
    }
    const targets = deps.resolveTargets();
    if (targets.length === 0) {
      // warn: the phone can't receive in-band AND has nowhere to push, so this
      // notification is lost outright. resolveTargets logs the specific cause.
      log.warn("push: %s DROPPED — no push target for project %s", composed.kind, deps.projectId);
      return;
    }
    const machineUuid = deps.machineUuid();
    const payload = JSON.stringify({
      title: composed.title.slice(0, MAX_TITLE_LEN),
      body: composed.body.slice(0, MAX_BODY_LEN),
      kind: composed.kind,
      projectId: deps.projectId,
      // projectId is sha256(realpath(folder)) with no machine input, so two
      // machines holding the same repo at the same path mint the identical id.
      machineUuid,
      ...(composed.terminalId ? { terminalId: composed.terminalId } : {}),
      sourceMessageId: composed.sourceMessageId,
      // The phone drops a push older than its own max age: FCM/APNs expiry
      // bounds how long the provider holds it, not how late the OS hands it
      // over once delivered.
      sentAt: Date.now(),
      ...(composed.taskId ? { taskId: composed.taskId } : {}),
      ...(composed.leadEvent ? { leadEvent: composed.leadEvent } : {}),
    });
    // Seal per target: each phone has its own push key, so the ciphertext can't
    // be shared even though the plaintext is identical.
    for (const target of targets) {
      const blob = deps.seal(payload, target.pushPubkey);
      const collapseKey = pushCollapseKey(
        target.pushPubkey,
        machineUuid,
        deps.projectId,
        composed.terminalId,
        collapseSuffix,
      );
      deps.deliver(target.pushToken, target.provider, blob, collapseKey);
    }
    log.info(
      "push: %s sealed and handed to relay (providers=%s)",
      composed.kind,
      targets.map((t) => t.provider).join(","),
    );
  }

  function onOutbound(msg: AbMessage): void {
    if (msg.type === "notification:push" && msg.sessionId && deps.suppressAgentPush?.(msg.sessionId)) {
      log.debug("push: suppressed %s for a lead session", msg.sessionId);
      return;
    }
    // The escalation wins the pair, and it has to: it is the one carrying the
    // escalationId the phone taps to answer. Decided here rather than at the
    // producer because only the push layer can drop the SECOND delivery
    // without also taking the notification's other readers with it — the
    // session's own "needs you" dot is folded from this frame, and an attached
    // app renders it in band.
    if (msg.type === "notification:push"
      && msg.notificationType === "question"
      && msg.sessionId
      && deps.isHandlerArmed?.(msg.sessionId)) {
      log.debug("push: question notification not sent — the Handler is escalating it");
      return;
    }
    // An armed session's per-turn "done" is noise; the Handler's wrap-up is the
    // one the user waits on. `origin` spares the Handler's own same-shaped
    // pushes. Blocks are left alone — the Handler may never have been told.
    if (msg.type === "notification:push"
      && msg.notificationType === "task_complete"
      && msg.origin === "agent"
      && msg.sessionId
      && deps.handlerOwnsCompletion?.(msg.sessionId)) {
      log.debug("push: turn-end notification not sent — the Handler owns this session's completion");
      return;
    }
    // An armed Handler already announces this slot's stop on its own terms —
    // a park notice, a wrap-up or an escalation — so the agent's own error
    // push would be a second alert for one event. Keyed on `isHandlerArmed`
    // rather than `handlerOwnsCompletion`: the Handler's park notice fires
    // for any armed slot regardless of backlog, including the empty-backlog
    // one-tap arm before a goal is stated.
    if (msg.type === "notification:push"
      && msg.notificationType === "error"
      && msg.origin === "agent"
      && msg.sessionId
      && deps.isHandlerArmed?.(msg.sessionId)) {
      log.debug("push: error notification not sent — the Handler owns this session's completion");
      return;
    }
    const composed = composePush(msg);
    if (!composed) return;
    sendComposed(composed, composed.kind === "handler" ? composed.sourceMessageId : undefined);
  }

  return { onOutbound, sendComposed };
}
