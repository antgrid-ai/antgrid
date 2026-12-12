import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import '../design/app_toast.dart';
import '../services/pending_reply.dart' show NotConnectedException;
import '../services/sessions_service.dart';
import '../util/detached.dart';
import 'ab_status_helpers.dart' show sessionRefusalCopy;
import 'carbon_confirm.dart';

/// Performs one delete attempt under [requestId]. Raises
/// [SessionOperationException] for a typed refusal — that refusal is the
/// confirm ladder's input, not a failure to report — and
/// [NotConnectedException] for a request that never left.
///
/// The bridge answers a repeat of [requestId] from its record of the first
/// attempt, so a deleter must send it unchanged rather than minting its own.
typedef SessionDeleter =
    Future<SessionDeleteAck> Function({
      bool? force,
      bool? deleteBranch,
      required String requestId,
    });

/// [outcomeUnknown] means dispatch happened without an application result. The
/// app neither claims failure nor repeats the mutation on its own; it reports
/// uncertainty and offers Retry, which resends the same request.
enum SessionDeleteResult { deleted, cancelled, failed, outcomeUnknown }

/// Shown when a delete went out and no answer came back.
const String sessionDeleteNoAnswerMessage =
    "The machine didn't answer. The session may already be deleted.";

/// The confirmation dialogs the delete ladder asks, so a surface chooses its
/// own design system without forking the ladder's copy or branching.
abstract class SessionDeleteDialogs {
  const SessionDeleteDialogs();

  /// A yes/no question whose yes is "Delete".
  Future<bool> confirm(
    BuildContext context, {
    required String title,
    required String body,
  });

  /// A destructive question with an optional unchecked checkbox. The option is
  /// false whenever the user cancelled or none was offered.
  Future<({bool confirmed, bool optionSelected})> confirmWithOption(
    BuildContext context, {
    required String title,
    required String body,
    required String confirmLabel,
    String? optionLabel,
  });
}

class _CarbonSessionDeleteDialogs extends SessionDeleteDialogs {
  const _CarbonSessionDeleteDialogs();

  @override
  Future<bool> confirm(
    BuildContext context, {
    required String title,
    required String body,
  }) => showCarbonConfirm(
    context,
    title: title,
    body: body,
    confirmLabel: 'Delete',
    danger: true,
  );

  @override
  Future<({bool confirmed, bool optionSelected})> confirmWithOption(
    BuildContext context, {
    required String title,
    required String body,
    required String confirmLabel,
    String? optionLabel,
  }) async {
    // Outside the builder: the modal route rebuilds it on any size, inset or
    // theme change, and a choice held inside would silently reset.
    var optionSelected = false;
    final result = await showCarbonConfirmModal<({bool confirmed, bool optionSelected})>(
      context,
      builder: (modalContext) {
        // The whole modal rebuilds with the checkbox: its actions sit outside
        // the body, and the primary one has to pop the current choice.
        return StatefulBuilder(
          builder: (context, setState) {
            final t = CarbonTheme.of(context);
            void answer(bool confirmed) => Navigator.of(modalContext).pop((
              confirmed: confirmed,
              optionSelected: confirmed && optionSelected,
            ));
            return CarbonModal.confirmation(
              title: title,
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    body,
                    style: t.typography.body.copyWith(
                      color: t.colors.textPrimary,
                    ),
                  ),
                  if (optionLabel != null) ...[
                    const SizedBox(height: CarbonSpacing.spacing05),
                    CarbonCheckbox(
                      labelText: optionLabel,
                      value: optionSelected,
                      onChanged: (v) =>
                          setState(() => optionSelected = v ?? false),
                    ),
                  ],
                ],
              ),
              danger: true,
              secondary: CarbonModalAction(
                label: 'Cancel',
                onPressed: () => answer(false),
              ),
              primary: CarbonModalAction(
                label: confirmLabel,
                onPressed: () => answer(true),
              ),
            );
          },
        );
      },
    );
    return result ?? (confirmed: false, optionSelected: false);
  }
}

const SessionDeleteDialogs carbonSessionDeleteDialogs =
    _CarbonSessionDeleteDialogs();

/// The delete confirmation ladder, shared by every surface that deletes a
/// session (the drawer kebab, the Recent list) so the same session can never be
/// described two ways depending on where it was deleted from.
///
/// Keyed on [checkoutKind] rather than an isolated/shared boolean: the bridge
/// routes destructive deletion on `checkoutKind === "managed-worktree"` and
/// falls every other kind through to the shared path, so the copy has to be
/// able to say three things — and a boolean could not be widened without
/// changing every call site.
///
/// [sharedBody] is the surface's own wording for a delete that removes nothing
/// but the session, since a live agent row and a cached Recent row are honest
/// about different consequences. It states consequences only: the ladder ends
/// every arm on the same irreversibility sentence so no surface can forget it.
///
/// [onInFlight] is called `true` immediately before each attempt and `false`
/// when that attempt settles. An outcome-unknown request must require a fresh
/// user action rather than remaining armed as though execution were confirmed.
///
/// [dialogs] picks the design system the questions are asked in; the ladder's
/// copy and branching are the same for every surface.
///
/// [machine] names the machine in the notice for a delete that never left.
/// [onRetryDeleted] runs when a Retry offered for an unanswered attempt comes
/// back deleted, so the caller can finish what a confirmed first attempt would
/// have — by then this function has long returned.
///
/// [context] governs the DIALOGS and TOASTS only, never the outcome. Once the
/// user has confirmed, the delete runs and its result is reported whether or not
/// the calling row survived the await — a row rebuilt away mid-dialog is the
/// normal case on the Recent list, and it must not silently swallow either the
/// request or its answer.
Future<SessionDeleteResult> confirmAndDeleteSession({
  required BuildContext context,
  required String sessionName,
  required String checkoutKind,
  required String sharedBody,
  required SessionDeleter delete,
  bool sharedWorkspace = false,
  String? machine,
  void Function(bool inFlight)? onInFlight,
  void Function()? onRetryDeleted,
  SessionDeleteDialogs dialogs = carbonSessionDeleteDialogs,
}) async {
  // Read while the caller's context is certainly alive: a Retry offered below
  // has to work after the row that asked has gone.
  final toaster = AppToaster.maybeOf(context);
  final (String title, String consequence) = switch (checkoutKind) {
    'main' => ('Delete session?', sharedBody),
    // A member of a shared workspace is detached, not reclaimed: the bridge
    // keeps the directory and the branch for the sessions still in it, so the
    // arm below would promise a removal that cannot happen.
    'managed-worktree' when sharedWorkspace => (
      'Delete session?',
      '$sharedBody Its working directory is shared with other sessions and is '
          'kept.',
    ),
    // Adds only what a managed checkout costs on top of the surface's wording —
    // whether a process dies is the surface's to claim, not this arm's.
    'managed-worktree' => (
      'Delete session and its worktree?',
      '$sharedBody It also removes its worktree. Its branch is '
          'kept.',
    ),
    // A kind this build doesn't know: the session has its own worktree, so the
    // title names the kind, but nothing here can say what deleting it leaves
    // behind — the bridge only removes a checkout for the kinds it recognises.
    // The title must therefore not promise a removal.
    _ => ('Delete own-worktree session?', sharedBody),
  };

  final confirmed = await dialogs.confirm(
    context,
    title: title,
    body: '$consequence This cannot be undone.',
  );
  if (!confirmed) return SessionDeleteResult.cancelled;

  // Always attempted non-destructively first: the bridge checks both
  // uncommitted and unpushed work before removing anything. Each rung gets its
  // own id, minted before its first attempt so a Retry can resend it.
  final firstId = const Uuid().v4();
  Future<SessionDeleteAck> first() => delete(requestId: firstId);
  final String blockedBy;
  try {
    onInFlight?.call(true);
    final ack = await first();
    onInFlight?.call(false);
    final result = _resultFor(ack);
    if (result == SessionDeleteResult.outcomeUnknown) {
      _offerRetry(toaster, machine, first, onInFlight, onRetryDeleted);
    }
    return result;
  } on SessionOperationException catch (error) {
    onInFlight?.call(false);
    final code = error.errorCode;
    if (code != 'WORKTREE_DIRTY' && code != 'WORKTREE_UNPUSHED') {
      if (context.mounted) _report(context, code, error.message);
      return SessionDeleteResult.failed;
    }
    blockedBy = code!;
  } on NotConnectedException {
    // Before the catch-all: nothing reached the machine, so there is nothing
    // to doubt and nothing to retry under this id.
    onInFlight?.call(false);
    toaster?.showMessage(sessionNotSentCopy(machine), kind: ToastKind.error);
    return SessionDeleteResult.failed;
  } catch (_) {
    // A disposed service or a dead transport. A lapsed reply does not land
    // here — it comes back as an ack. Neither a refusal to ask about nor
    // something to leave as an unhandled async error: this is the one place
    // delete errors land, so the generic message belongs here rather than being
    // re-solved per call site.
    onInFlight?.call(false);
    if (context.mounted) _report(context, null, null);
    return SessionDeleteResult.failed;
  }

  // The second question cannot be asked without a live context, and nothing was
  // deleted — the first attempt was refused.
  if (!context.mounted) return SessionDeleteResult.failed;

  final unpushed = blockedBy == 'WORKTREE_UNPUSHED';
  // Branch deletion is offered only for unpushed commits, because that is the
  // only case where keeping the branch actually preserves something. It is
  // always a separate, unchecked choice — never folded into "force".
  final choice = await dialogs.confirmWithOption(
    context,
    // "Own worktree" is the one user-facing term for this session kind, shared
    // with the badge, the composer chip and the error copy; the two titles stay
    // distinct so the user can tell which risk the prompt is about.
    title: unpushed
        ? 'Delete session and its worktree? It has unpushed commits.'
        : 'Delete session and its worktree? It has uncommitted changes.',
    body: unpushed
        ? 'This session\'s worktree branch has commits that exist nowhere else. Deleting removes its worktree; the branch is kept unless you also delete it.'
        : 'This session\'s worktree has uncommitted changes. Force deletion discards them. Its branch is preserved.',
    confirmLabel: 'Force delete',
    optionLabel: unpushed ? 'Also delete the branch and its commits' : null,
  );
  if (!choice.confirmed) return SessionDeleteResult.cancelled;

  // Exactly one forced attempt.
  final forcedId = const Uuid().v4();
  final deleteBranch = choice.optionSelected;
  Future<SessionDeleteAck> forced() =>
      delete(force: true, deleteBranch: deleteBranch, requestId: forcedId);
  try {
    onInFlight?.call(true);
    final ack = await forced();
    onInFlight?.call(false);
    final result = _resultFor(ack);
    if (result == SessionDeleteResult.outcomeUnknown) {
      _offerRetry(toaster, machine, forced, onInFlight, onRetryDeleted);
    }
    return result;
  } on SessionOperationException catch (error) {
    onInFlight?.call(false);
    if (context.mounted) _report(context, error.errorCode, error.message);
    return SessionDeleteResult.failed;
  } on NotConnectedException {
    onInFlight?.call(false);
    toaster?.showMessage(sessionNotSentCopy(machine), kind: ToastKind.error);
    return SessionDeleteResult.failed;
  } catch (_) {
    onInFlight?.call(false);
    if (context.mounted) _report(context, null, null);
    return SessionDeleteResult.failed;
  }
}

/// Says an attempt went unanswered and offers Retry, which resends [attempt]
/// unchanged — the same id, force and branch choice. A Retry that is refused
/// does not reopen the confirm ladder: the user asked to repeat what they
/// already confirmed, and anything further is a fresh delete.
void _offerRetry(
  AppToaster? toaster,
  String? machine,
  Future<SessionDeleteAck> Function() attempt,
  void Function(bool inFlight)? onInFlight,
  void Function()? onDeleted,
) {
  if (toaster == null) return;
  toaster.show(
    AppToast(
      title: sessionDeleteNoAnswerMessage,
      kind: ToastKind.error,
      actionLabel: 'Retry',
      onAction: () => detached('SessionDelete', 'retry with the same id', () async {
        final SessionDeleteAck ack;
        try {
          onInFlight?.call(true);
          ack = await attempt();
        } on SessionOperationException catch (error) {
          toaster.showMessage(
            sessionRefusalCopy(
              error.errorCode,
              error.message,
              'Could not delete the session',
            ),
            kind: ToastKind.error,
          );
          return;
        } on NotConnectedException {
          toaster.showMessage(
            sessionNotSentCopy(machine),
            kind: ToastKind.error,
          );
          return;
        } catch (_) {
          toaster.showMessage(
            'Could not delete the session',
            kind: ToastKind.error,
          );
          return;
        } finally {
          onInFlight?.call(false);
        }
        switch (ack) {
          case SessionDeleteAck.deleted:
            onDeleted?.call();
          case SessionDeleteAck.outcomeUnknown:
            _offerRetry(toaster, machine, attempt, onInFlight, onDeleted);
        }
      }),
    ),
    duration: const Duration(seconds: 8),
  );
}

SessionDeleteResult _resultFor(SessionDeleteAck ack) => switch (ack) {
  SessionDeleteAck.deleted => SessionDeleteResult.deleted,
  SessionDeleteAck.outcomeUnknown => SessionDeleteResult.outcomeUnknown,
};

/// Guarded by a literal `context.mounted` at every call site rather than once in
/// here: the analyzer recognises only the literal form, and folding the check
/// into this helper turns a checked lint into an unchecked convention.
void _report(BuildContext context, String? code, String? message) {
  showAppToast(
    context,
    sessionRefusalCopy(code, message, 'Could not delete the session'),
    kind: ToastKind.error,
  );
}
