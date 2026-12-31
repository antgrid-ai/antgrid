import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/app_toast.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart' show LeadActions, leadTaskFinished;
import '../../lead/open_lead.dart' show openLeadOrLeadsScreen;
import '../../models/agent_work_status.dart';
import '../../models/session_entry.dart';
import '../../providers/lead.dart'
    show leadStateProvider, machineLeadSupportProvider;
import '../../providers/lead_hand_over.dart';
import '../../providers/lead_sidebar.dart' show leadSupportedForEntryProvider;
import '../../providers/project_index.dart';
import '../../providers/project_work_status.dart';
import '../../providers/visible_surface.dart' show requestAgentPage;
import '../../util/detached.dart';
import '../carbon_confirm.dart';
import '../drawer/close_open_drawer.dart';

/// The orchestrator's rows of a session menu, shared by the session row and the
/// session header so the two cannot differ: hand over, take back, or neither.
///
/// [anchor] hosts the dialogs and navigation, and must outlive the menu.
List<CarbonMenuEntry> leadSessionMenuEntries(
  BuildContext anchor,
  WidgetRef ref, {
  required String entryId,
  required SessionEntry session,
}) {
  if (session.archived || session.isLeadRow) return const [];
  if (session.leadOwned && !session.leadHandedOver) return const [];
  // Read first: without any orchestrator there is no need to build the project
  // index for every row.
  if (!ref.watch(machineLeadSupportProvider).containsValue(true)) {
    return const [];
  }
  if (!ref.watch(leadSupportedForEntryProvider(entryId))) return const [];
  final container = ref.container;
  final key = (entryId: entryId, sessionId: session.id);

  if (session.leadHandedOver) {
    final busy = ref.watch(leadTakingBackProvider).contains(key);
    final (:taskFinished, :canStepIn) = ref.watch(
      leadStateProvider(entryId).select((s) {
        final task = s.value?.taskById(session.leadTaskId ?? '');
        final worker = s.value?.workerBySession(session.id);
        return (
          taskFinished: task != null && leadTaskFinished(task),
          canStepIn: worker != null && !worker.inControl,
        );
      }),
    );
    return [
      CarbonMenuItem(
        label: kLeadTakeBackMenu,
        disabledReason: kLeadTakingBack,
        onPressed: busy
            ? null
            : () => detached(
                'LeadSessionMenu',
                'take back',
                () => _takeBack(
                  anchor,
                  container,
                  entryId,
                  session,
                  cancelsTask: !taskFinished,
                  canStepIn: canStepIn,
                ),
              ),
      ),
    ];
  }

  // A custom command has no agent key and cannot be continued.
  final tool = session.command == null
      ? session.agentKey ?? session.tool
      : null;
  if (tool == null ||
      !ref.watch(leadHandOverToolProvider((entryId: entryId, tool: tool)))) {
    return const [];
  }
  final heldBy = ref.watch(
    leadStateProvider(
      entryId,
    ).select((s) => leadSessionTask(s.value, session.id)?.title),
  );
  return [
    CarbonMenuItem(
      label: kLeadHandOverMenu,
      disabledReason: heldBy == null
          ? kLeadHandOverNoConversation
          : leadHandOverAlreadyOn(heldBy),
      onPressed: heldBy != null || session.agentSessionId == null
          ? null
          : () => detached(
              'LeadSessionMenu',
              'hand over',
              () => _handOver(anchor, container, entryId, session),
            ),
    ),
  ];
}

/// Attaches the session to the orchestrator's composer. Nothing is sent and the
/// session is untouched until the user sends a message.
Future<void> _handOver(
  BuildContext anchor,
  ProviderContainer container,
  String entryId,
  SessionEntry session,
) async {
  container
      .read(leadAttachedSessionProvider(entryId).notifier)
      .attach(session.id, session.name);
  final view = container
      .read(projectViewsProvider)
      .firstWhereOrNull((v) => v.members.any((m) => m.entryId == entryId));
  if (view == null) return;
  final host = closeOpenDrawer(anchor) ?? anchor;
  final open = await openLeadOrLeadsScreen(
    host,
    container,
    view,
    entryId: entryId,
  );
  // A phone may be on the workspace page, which would hide the chat.
  if (open) requestAgentPage(container);
}

Future<void> _takeBack(
  BuildContext anchor,
  ProviderContainer container,
  String entryId,
  SessionEntry session, {
  required bool cancelsTask,
  required bool canStepIn,
}) async {
  final toaster = AppToaster.maybeOf(anchor);
  final key = (entryId: entryId, sessionId: session.id);
  final work = container.read(
    sessionWorkStatusProvider((
      entryId: entryId,
      sessionId: session.id,
      running: session.running,
    )),
  );
  final lost = [
    if (work == AgentWorkStatus.working) kLeadHandOverTakeNowReplyBody,
    if (work == AgentWorkStatus.attention) kLeadHandOverTakeNowQuestionBody,
    if (cancelsTask) kLeadTakeBackCancelsTask,
    if (cancelsTask && canStepIn) kLeadTakeBackStepInInstead,
  ];
  if (lost.isNotEmpty) {
    final go = await showCarbonConfirm(
      anchor,
      title: kLeadTakeBackTitle,
      body: lost.join(' '),
      confirmLabel: kLeadTakeBackMenu,
      cancelLabel: kLeadCancel,
      danger: true,
    );
    if (!go) return;
  }
  final busy = container.read(leadTakingBackProvider.notifier);
  // Again after the dialog: the other menu can have sent one while it was open.
  if (container.read(leadTakingBackProvider).contains(key)) return;
  busy.add(key);
  try {
    final actions = await LeadActions.forEntry(container, toaster, entryId);
    await actions.takeBack(session.id);
  } finally {
    busy.remove(key);
  }
}
