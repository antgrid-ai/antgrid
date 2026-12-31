
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/app_toast.dart';
import '../models/lead_state.dart';
import '../navigation/root_navigator.dart';
import '../providers/account_machines.dart' show machinePickProvider;
import '../providers/lead_summary.dart';
import '../providers/open_target_session.dart';
import '../providers/pending_lead_task.dart';
import '../providers/project_index.dart' show ProjectView;
import '../providers/providers.dart';
import '../providers/recent_sessions.dart';
import '../providers/visible_surface.dart' show requestAgentPage;
import '../screens/leads_screen.dart' show openLeadsScreen;
import '../services/lead_service.dart' show LeadService;
import 'lead_strings.dart';

/// Seam for tests; production navigates by id through
/// [openTargetAndFocusSession].
typedef OpenLeadSession =
    Future<OpenSessionOutcome> Function(
      ProviderContainer container, {
      required String registrationId,
      required String sessionId,
    });

const _kStateWait = Duration(seconds: 10);

/// Shorter, since the Orchestrators screen is there to fall back on.
const _kProbeWait = Duration(seconds: 5);

/// Opens the Lead chat of [entryId]'s project, optionally with [taskId] open in
/// its Tasks tab. Returns false when it cannot: after a toast when the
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
    // Only the mounted chat answers the request. Asked for first, because an
    // answer drops this.
    requestAgentPage(container);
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
  final service = await _warmLead(container, entryId);
  if (service == null) {
    toast(kLeadCouldNotReach);
    return null;
  }
  // A closed Lead still has its row; it opens as a past chat.
  return (await firstLeadState(service, _kStateWait))?.lead?.sessionId;
}

Future<LeadService?> _warmLead(ProviderContainer container, String entryId) =>
    warmServiceFor(container, entryId, (s) => s.leadService);

/// Null when no state arrives within [wait].
Future<LeadStateModel?> firstLeadState(
  LeadService service,
  Duration wait,
) async {
  final now = service.currentState;
  if (now != null) return now;
  try {
    return await service.stateStream.first.timeout(wait);
  } catch (_) {
    return null;
  }
}

/// "Open lead": the chat when the project has an open Lead, else the Leads
/// screen on [view]'s machine, where the project's row starts one. Returns
/// whether the chat opened.
Future<bool> openLeadOrLeadsScreen(
  BuildContext context,
  ProviderContainer container,
  ProjectView view, {
  required String entryId,
  OpenLeadSession openSession = openTargetAndFocusSession,
}) async {
  final summary = container.read(leadSummaryProvider)[entryId];
  String? sessionId;
  if (summary == null) {
    // A machine advertises only the projects it has loaded, so a cold one may
    // have an open orchestrator all the same.
    final service = await _warmLead(container, entryId);
    final state = service == null
        ? null
        : await firstLeadState(service, _kProbeWait);
    if (state?.isOpen ?? false) sessionId = state!.lead!.sessionId;
  }
  if (summary?.open == true || sessionId != null) {
    return openLeadChat(
      context.mounted ? context : null,
      container,
      entryId: entryId,
      sessionId: sessionId,
      openSession: openSession,
    );
  }
  for (final m in view.members) {
    if (m.entryId == entryId) {
      container.read(machinePickProvider.notifier).set(m.machineId);
    }
  }
  openLeadsScreen(container);
  return false;
}
