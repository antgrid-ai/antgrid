
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/app_toast.dart';
import '../models/lead_state.dart';
import '../navigation/root_navigator.dart';
import '../providers/lead_summary.dart';
import '../providers/new_session_picker.dart';
import '../providers/open_target_session.dart';
import '../providers/open_checkout.dart';
import '../providers/pending_lead_task.dart';
import '../providers/project_composer.dart';
import '../providers/project_index.dart' show ProjectView;
import '../providers/providers.dart';
import '../providers/recent_sessions.dart';
import '../providers/value_controller.dart';
import 'lead_strings.dart';

/// Whether the new-session surface shows its Lead tab. Session = false.
final newSessionLeadTabProvider =
    NotifierProvider<ValueController<bool>, bool>(() => ValueController(false));

/// Seam for tests; production navigates by id through
/// [openTargetAndFocusSession].
typedef OpenLeadSession =
    Future<OpenSessionOutcome> Function(
      ProviderContainer container, {
      required String registrationId,
      required String sessionId,
    });

const _kStateWait = Duration(seconds: 10);

/// Opens the Lead chat of [entryId]'s project, optionally with [taskId]'s
/// panel beside it. Returns false when it cannot: after a toast when the
/// project is unreachable or the chat is being removed, silently when the
/// project has never had a Lead so the caller can decide what to offer instead.
///
/// Navigates by the Lead's session id from its state, so the session need not
/// be listed in any sidebar yet and a closed Lead still opens as a past chat.
/// Deliberately not routed through `applyNotificationRoute`: that claims a
/// route for good, so a second "Open lead" for the same Lead would do nothing.
Future<bool> openLeadChat(
  BuildContext? context,
  ProviderContainer container, {
  required String entryId,
  String? taskId,
  String? sessionId,
  OpenLeadSession openSession = openTargetAndFocusSession,
}) async {
  BuildContext? liveContext() {
    if (context != null && context.mounted) return context;
    return container.read(rootNavigatorKeyProvider).currentContext;
  }

  void toast(String text) {
    final c = liveContext();
    if (c != null) showAppToast(c, text, kind: ToastKind.error);
  }

  // A Lead this app just opened is named by its open reply, which can arrive
  // before the state that lists it.
  final leadSessionId = sessionId ?? await _leadSessionId(container, entryId, toast);
  if (leadSessionId == null) return false;

  final OpenSessionOutcome outcome;
  try {
    outcome = await openSession(
      container,
      registrationId: entryId,
      sessionId: leadSessionId,
    );
  } catch (_) {
    toast(kLeadCouldNotReach);
    return false;
  }
  if (outcome == OpenSessionOutcome.refused) {
    toast(kLeadChatBeingRemoved);
    return false;
  }
  // Unreachable still focuses the project: the surface is empty rather than
  // wrong, and the toast says why.
  showSessionInWorkspace(container, leadSessionId);
  if (outcome == OpenSessionOutcome.unreachable) {
    toast(kLeadCouldNotReach);
    return false;
  }

  if (taskId != null) {
    container
        .read(pendingLeadTaskProvider.notifier)
        .set(
          PendingLeadTask(
            entryId: entryId,
            sessionId: leadSessionId,
            taskId: taskId,
          ),
        );
  }
  return true;
}

Future<String?> _leadSessionId(
  ProviderContainer container,
  String entryId,
  void Function(String) toast,
) async {
  final service = await warmServiceFor(
    container,
    entryId,
    (s) => s.leadService,
  );
  if (service == null) {
    toast(kLeadCouldNotReach);
    return null;
  }
  LeadStateModel? state = service.currentState;
  if (state == null) {
    final Future<LeadStateModel?> first = service.stateStream.first;
    try {
      state = await first.timeout(_kStateWait, onTimeout: () => null);
    } catch (_) {
      state = null;
    }
  }
  // A closed Lead still has its row; it opens as a past chat.
  return state?.lead?.sessionId;
}

/// "Open lead": the chat when the project has an open Lead, else the
/// new-session surface on the Lead tab pointed at [view].
Future<void> openLeadOrFirstRun(
  BuildContext context,
  ProviderContainer container,
  ProjectView view, {
  required String entryId,
}) async {
  if (container.read(leadSummaryProvider)[entryId]?.open == true) {
    await openLeadChat(context, container, entryId: entryId);
    return;
  }
  pointComposerAtProject(container, view);
  container.read(newSessionLeadTabProvider.notifier).set(true);
  enterNewSession(container);
}

/// Whether [entryId]'s project lives on this machine. Step in and Return are
/// local-only: a desktop driving a remote machine is not local.
bool leadEntryIsLocal(WidgetRef ref, String entryId) =>
    ref.watch(entryIsLocalCheckoutProvider(entryId)).value ?? false;
