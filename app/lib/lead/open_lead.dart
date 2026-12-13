import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/app_toast.dart';
import '../models/lead_state.dart';
import '../models/recent_session_row.dart';
import '../navigation/root_navigator.dart';
import '../providers/lead_summary.dart';
import '../providers/new_session_picker.dart';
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

typedef OpenLeadRow =
    Future<void> Function(
      BuildContext context,
      ProviderContainer container,
      RecentSessionRow row,
    );

const _kStateWait = Duration(seconds: 10);
const _kRowWait = Duration(seconds: 5);

/// Opens the Lead chat of [entryId]'s project, optionally with [taskId]'s
/// panel beside it. Returns false when it cannot: after a toast when the
/// project is unreachable or the row never appeared, silently when the project
/// has never had a Lead so the caller can decide what to offer instead.
///
/// Deliberately not routed through `applyNotificationRoute`: that claims a
/// route for good, so a second "Open lead" for the same Lead would do nothing.
/// [openRow] is a seam for tests; production opens the row like any other
/// recent session.
Future<bool> openLeadChat(
  BuildContext? context,
  ProviderContainer container, {
  required String entryId,
  String? taskId,
  OpenLeadRow openRow = openRecentSession,
}) async {
  BuildContext? liveContext() {
    if (context != null && context.mounted) return context;
    return container.read(rootNavigatorKeyProvider).currentContext;
  }

  void toast(String text) {
    final c = liveContext();
    if (c != null) showAppToast(c, text, kind: ToastKind.error);
  }

  final service = await warmServiceFor(
    container,
    entryId,
    (s) => s.leadService,
  );
  if (service == null) {
    toast(kLeadCouldNotReach);
    return false;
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
  final lead = state?.lead;
  // A closed Lead still has its row; it opens as a past chat.
  if (state == null || lead == null) return false;

  final row = await _leadRow(container, entryId, lead.sessionId);
  if (row == null) {
    toast(kLeadCouldNotReach);
    return false;
  }

  final navContext = liveContext();
  if (navContext == null) return false;
  // `openRow` re-guards each of its own context uses.
  // ignore: use_build_context_synchronously
  await openRow(navContext, container, row);

  if (taskId != null) {
    container
        .read(pendingLeadTaskProvider.notifier)
        .set(
          PendingLeadTask(
            entryId: entryId,
            sessionId: lead.sessionId,
            taskId: taskId,
          ),
        );
  }
  return true;
}

RecentSessionRow? _find(
  ProviderContainer container,
  String entryId,
  String sessionId,
) => container
    .read(recentSessionsProvider)
    .firstWhereOrNull(
      (r) => r.origin.registrationId == entryId && r.session.id == sessionId,
    );

/// The Lead's session row, which can land a moment after the Lead opens.
Future<RecentSessionRow?> _leadRow(
  ProviderContainer container,
  String entryId,
  String sessionId,
) async {
  final now = _find(container, entryId, sessionId);
  if (now != null) return now;
  final found = Completer<RecentSessionRow?>();
  final sub = container.listen<List<RecentSessionRow>>(
    recentSessionsProvider,
    (_, _) {
      final row = _find(container, entryId, sessionId);
      if (row != null && !found.isCompleted) found.complete(row);
    },
  );
  try {
    return await found.future.timeout(_kRowWait, onTimeout: () => null);
  } finally {
    sub.close();
  }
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
