import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_transcript_overlay.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/session_entry.dart';
import '../../lead/open_lead.dart' show leadEntryIsLocal;
import '../../providers/agent_catalog.dart' show agentCatalogProvider;
import '../../providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import '../../providers/lead.dart' show leadStateProvider;
import '../../providers/lead_sidebar.dart'
    show leadProjectNameForEntry, leadSupportedForEntryProvider;
import '../../providers/project_index.dart' show projectGroupsProvider;
import '../../providers/sessions.dart' show freshSessionsStateProvider;
import '../../providers/pending_lead_task.dart';
import '../../services/app_settings_service.dart';
import '../agent_transcript_view.dart';
import '../transcript/composer_override.dart';
import '../transcript/transcript_rows.dart';
import 'lead_todo_changes_card.dart';
import 'lead_chat_rows.dart';
import 'lead_close_dialog.dart' show showLeadCloseFlow;
import 'lead_composer_hook.dart';
import 'lead_confirm_card.dart';
import 'lead_decision_row.dart';
import 'lead_needs_you_card.dart';
import 'lead_plan_card.dart';
import 'lead_ready_card.dart';
import 'lead_task_card_row.dart';
import 'lead_step_in_bar.dart';
import 'lead_task_strip.dart';
import 'lead_waiting_on_you.dart';

bool _registered = false;

/// How an approval card key starts in a `LeadOpenCard.key`; the pinned stack
/// files approvals under their bare id and other cards under their full key.
const String _approvalKeyPrefix = 'approval:';

final _mergers = <String, LeadRowMerger>{};

/// Registers the Lead's rows, transcript extras and composer override. Safe to
/// call more than once.
void registerLeadTranscript() {
  if (_registered) return;
  _registered = true;
  registerTranscriptRowBuilder(kLeadRowTask, _taskRow);
  registerTranscriptRowBuilder(kLeadRowConfirm, _confirmRow);
  registerTranscriptRowBuilder(kLeadRowDone, _doneRow);
  registerTranscriptRowBuilder(kLeadRowTriage, _triageRow);
  registerTranscriptRowBuilder(kLeadRowLeadAnswered, _leadAnsweredRow);
  registerTranscriptRowBuilder(kLeadRowAnswerTo, _answerToRow);
  registerTranscriptRowBuilder(kLeadRowDecision, _decisionRow);
  registerTranscriptRowBuilder(kLeadRowPlan, _planRow);
  registerTranscriptRowBuilder(kLeadRowTodosChanges, _todosChangesRow);
  registerTranscriptRowBuilder(kLeadRowCancelConfirm, _cancelConfirmRow);
  registerTranscriptRowBuilder(kLeadRowStoreUnreadable, _storeUnreadableRow);
  registerTranscriptRowBuilder(kLeadRowReady, _readyRow);
  registerTranscriptRowBuilder(kLeadRowSwitched, _switchedRow);
  registerTranscriptExtras(_extras);
  registerComposerOverride((ref, sessionId) {
    final mode = ref.watch(leadChatModeProvider(sessionId));
    if (mode == LeadChatMode.current) return LeadComposerOverride(ref, sessionId);
    if (mode != LeadChatMode.none) return null;
    final w = _leadWorker(ref, sessionId);
    if (w == null || !leadEntryIsLocal(ref, w.entryId)) return null;
    final worker = ref
        .watch(leadStateProvider(w.entryId))
        .value
        ?.workerBySession(sessionId);
    final id = worker?.tool ?? w.session.tool ?? '';
    return LeadWorkerComposerOverride(
      tool: ref.watch(agentCatalogProvider)[id]?.label ?? id,
      inProjectFolder: worker?.checkoutKind == 'project',
    );
  });
}

/// The session behind a transcript when it is a lead-made worker on a project
/// whose machine supports the Lead.
({String entryId, SessionEntry session})? _leadWorker(
  WidgetRef ref,
  String sessionId,
) {
  final entryId = ref.watch(selectedRegistrationIdProvider);
  if (entryId == null) return null;
  final session = ref.watch(
    freshSessionsStateProvider.select((s) {
      if (s == null) return null;
      for (final e in s.sessions) {
        if (e.id == sessionId) return e;
      }
      return null;
    }),
  );
  if (session == null || !session.leadOwned) return null;
  if (!ref.watch(leadSupportedForEntryProvider(entryId))) return null;
  return (entryId: entryId, session: session);
}

/// Lets a test that cleared the transcript registries register again.
@visibleForTesting
void debugResetLeadTranscript() {
  _registered = false;
  _mergers.clear();
  _readyLed.clear();
}

// ---- Rows ------------------------------------------------------------------

Widget _band(Widget child) => Padding(
  padding: const EdgeInsets.symmetric(
    horizontal: CarbonSpacing.spacing04,
    vertical: CarbonSpacing.spacing03,
  ),
  child: child,
);

Widget _taskRow(BuildContext context, String sessionId, Object payload) {
  final p =
      payload as ({LeadTaskModel task, LeadTaskRowKind kind, LeadStateModel state});
  return Consumer(
    builder: (context, ref, _) => _band(
      LeadTaskCardRow(
        task: p.task,
        kind: p.kind,
        state: p.state,
        onOpenTask: (id) =>
            openLeadTask(context, ref, sessionId: sessionId, taskId: id),
        onReply: (id) =>
            ref.read(leadComposerTargetProvider(sessionId).notifier).set(id),
      ),
    ),
  );
}

Widget _confirmRow(BuildContext context, String sessionId, Object payload) {
  final p = payload as ({LeadTaskModel task, bool full});
  return _band(LeadConfirmCard(task: p.task, full: p.full));
}

Widget _doneRow(BuildContext context, String sessionId, Object payload) {
  final p =
      payload as ({LeadTaskModel task, LeadStateModel state, String? nextReadyId});
  return Consumer(
    builder: (context, ref, _) => _band(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          LeadDoneCard(
            task: p.task,
            state: p.state,
            onOpenTask: (id) =>
                openLeadTask(context, ref, sessionId: sessionId, taskId: id),
            onClose: (id) async {
              await LeadActions.of(context, ref).closeTask(id);
            },
          ),
          if (p.nextReadyId != null)
            _NextUpLine(state: p.state, itemId: p.nextReadyId!),
        ],
      ),
    ),
  );
}

/// The offer under a finished task when no to-do list change set made one.
class _NextUpLine extends ConsumerWidget {
  const _NextUpLine({required this.state, required this.itemId});

  final LeadStateModel state;
  final String itemId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    LeadTodoItemModel? item;
    for (final i in state.todos.items) {
      if (i.id == itemId) item = i;
    }
    if (item == null) return const SizedBox.shrink();
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
      child: Wrap(
        spacing: CarbonSpacing.spacing04,
        runSpacing: CarbonSpacing.spacing02,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            kLeadNextUp,
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
          ),
          Text(
            item.title,
            style: t.typography.body.copyWith(color: t.colors.textPrimary),
          ),
          CarbonLink(
            size: CarbonLinkSize.small,
            label: kLeadStartTask,
            button: true,
            onPressed: () => unawaited(
              LeadActions.of(context, ref).startTask(
                itemId,
                digest: item!.digest,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Widget _triageRow(BuildContext context, String sessionId, Object payload) {
  final p =
      payload
          as ({
            String userMessageId,
            String? currentTaskId,
            bool isNewTaskDraft,
            bool wrongTaskMenu,
            LeadStateModel state,
          });
  return _band(
    LeadTriageLine(
      userMessageId: p.userMessageId,
      currentTaskId: p.currentTaskId,
      isNewTaskDraft: p.isNewTaskDraft,
      wrongTaskMenu: p.wrongTaskMenu,
      state: p.state,
    ),
  );
}

Widget _leadAnsweredRow(BuildContext context, String sessionId, Object payload) {
  final p = payload as ({LeadAnswerSummary answer, LeadTaskModel task});
  return _band(LeadAnsweredLine(answer: p.answer, task: p.task));
}

Widget _answerToRow(BuildContext context, String sessionId, Object payload) {
  final p = payload as ({String question});
  return _band(LeadAnswerCaption(question: p.question));
}

Widget _decisionRow(BuildContext context, String sessionId, Object payload) {
  final p = payload as ({LeadDecisionModel decision, LeadStateModel state});
  return _band(LeadDecisionChatRow(decision: p.decision, state: p.state));
}

Widget _planRow(BuildContext context, String sessionId, Object payload) {
  final p = payload as ({LeadPlanHeaderModel plan, LeadStateModel state});
  return _band(LeadPlanCard(plan: p.plan, state: p.state));
}

Widget _todosChangesRow(
  BuildContext context,
  String sessionId,
  Object payload,
) {
  final p = payload as ({LeadChangeSetModel changeSet, LeadStateModel state});
  return _band(LeadTodosChangesCard(changeSet: p.changeSet, state: p.state));
}

Widget _cancelConfirmRow(
  BuildContext context,
  String sessionId,
  Object payload,
) {
  final p = payload as ({LeadNeedsYouModel needsYou, LeadTaskModel task});
  // Keyed like the pinned cards so a tap on its waiting row can scroll to it.
  return _band(
    Focus(
      skipTraversal: true,
      child: KeyedSubtree(
        key: _ApprovalKeys.of(
          context,
        ).putIfAbsent('needs_you:${p.needsYou.id}', GlobalKey.new),
        child: LeadCancelConfirmCard(needsYou: p.needsYou, task: p.task),
      ),
    ),
  );
}

Widget _storeUnreadableRow(
  BuildContext context,
  String sessionId,
  Object payload,
) => const LeadStoreUnreadableCard();

Widget _readyRow(BuildContext context, String sessionId, Object payload) =>
    const LeadReadyCard();

Widget _switchedRow(BuildContext context, String sessionId, Object payload) {
  final p = payload as ({String from, DateTime? at});
  return _band(LeadSwitchedCaption(from: p.from, at: p.at));
}

/// Per session: the last merged rows and the same rows led by the ready card,
/// so an unchanged chat hands the view the same list.
final _readyLed = <String, (List<TranscriptRow>, List<TranscriptRow>)>{};

/// Leads the chat with the ready card until the Lead has been told anything.
List<TranscriptRow> _withReady(
  String sessionId,
  List<TranscriptRow> merged,
  LeadStateModel state,
) {
  final fresh =
      state.tasks.isEmpty &&
      state.userMessages.isEmpty &&
      !merged.any(
        (r) =>
            r is MessageRowData ||
            (r is ExtensionRowData && r.kind == kLeadRowSwitched),
      );
  if (!fresh) {
    _readyLed.remove(sessionId);
    return merged;
  }
  final cached = _readyLed[sessionId];
  if (cached != null && identical(cached.$1, merged)) return cached.$2;
  final led = List<TranscriptRow>.unmodifiable([
    TranscriptRow.extension(kLeadRowReady, sessionId, key: 'ready'),
    ...merged,
  ]);
  _readyLed[sessionId] = (merged, led);
  return led;
}

// ---- Extras ----------------------------------------------------------------

TranscriptSessionExtras? _extras(
  WidgetRef ref,
  BuildContext context,
  String sessionId,
) {
  final mode = ref.watch(leadChatModeProvider(sessionId));
  if (mode == LeadChatMode.none) {
    _mergers.remove(sessionId);
    final w = _leadWorker(ref, sessionId);
    if (w == null) return null;
    return TranscriptSessionExtras(
      beforeComposer: LeadSessionStrip(entryId: w.entryId, session: w.session),
      composer: leadEntryIsLocal(ref, w.entryId)
          ? null
          : const _OnYourComputerLine(),
    );
  }
  final raw = ref.watch(
    appSettingsServiceProvider.select((s) => s.showLeadRawTranscript),
  );
  final merger = _mergers.putIfAbsent(sessionId, LeadRowMerger.new);
  if (mode == LeadChatMode.past) {
    return TranscriptSessionExtras(
      rows: (base) => merger.filterOnly(base, raw: raw),
      composer: const _ClosedChatLine(),
      allowRevert: false,
      showPermissionPrompts: false,
    );
  }
  final state = ref.watch(focusedLeadStateProvider);
  if (state == null) {
    // The frame stays so the view lease and a pending notification are not
    // tied to the first state frame, and the tree keeps one shape.
    return TranscriptSessionExtras(
      allowRevert: false,
      wrap: (column) => LeadChatFrame(sessionId: sessionId, child: column),
      showPermissionPrompts: false,
    );
  }
  if (state.storeUnreadable) {
    return TranscriptSessionExtras(
      rows: (base) => merger.merge(base, state, raw: raw),
      composer: const SizedBox.shrink(),
      allowRevert: false,
      showPermissionPrompts: false,
      wrap: (column) => LeadChatFrame(sessionId: sessionId, child: column),
    );
  }
  void openTask(String id) =>
      openLeadTask(context, ref, sessionId: sessionId, taskId: id);
  final phone = leadIsPhone(context);
  final entryId = ref.watch(selectedRegistrationIdProvider);
  final container = ref.container;
  final pinned = Builder(
    builder: (context) => LeadPinnedStack(
      state: state,
      onOpenTask: openTask,
      approvalKeys: _ApprovalKeys.of(context),
      onCloseLead: entryId == null
          ? null
          : () => unawaited(
              showLeadCloseFlow(
                context,
                container,
                entryId: entryId,
                projectName:
                    leadProjectNameForEntry(
                      container.read(projectGroupsProvider),
                      entryId,
                    ) ??
                    '',
              ),
            ),
    ),
  );
  final slot = ref.watch(leadPanelSlotProvider);
  final strip = LeadTaskStrip(
    state: state,
    phone: phone,
    onOpenTask: openTask,
    onOpenTodos: () => openLeadTodos(context, ref, sessionId),
    todosOpen: slot is LeadSlotTodos && slot.sessionId == sessionId,
    onOpenDecisions: () => openLeadDecisions(context, ref, sessionId),
    decisionsOpen: slot is LeadSlotDecisions && slot.sessionId == sessionId,
  );
  return TranscriptSessionExtras(
    rows: (base) =>
        _withReady(sessionId, merger.merge(base, state, raw: raw), state),
    top: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [LeadWaitingOnYou(state: state), if (phone) strip],
    ),
    beforeComposer: phone
        ? pinned
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [pinned, strip],
          ),
    allowRevert: false,
    showPermissionPrompts: false,
    wrap: (column) => LeadChatFrame(sessionId: sessionId, child: column),
  );
}

class _OnYourComputerLine extends StatelessWidget {
  const _OnYourComputerLine();

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing04),
      child: Text(
        kLeadStepInOnComputer,
        style: t.typography.body.copyWith(color: t.colors.textSecondary),
      ),
    );
  }
}

class _ClosedChatLine extends StatelessWidget {
  const _ClosedChatLine();

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing04),
      child: Text(
        kLeadClosedChat,
        style: t.typography.body.copyWith(color: t.colors.textSecondary),
      ),
    );
  }
}

class _ApprovalKeys extends InheritedWidget {
  const _ApprovalKeys({required this.keys, required super.child});

  final Map<String, GlobalKey> keys;

  static Map<String, GlobalKey> of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_ApprovalKeys>()!.keys;

  @override
  bool updateShouldNotify(_ApprovalKeys old) => !identical(keys, old.keys);
}

/// The Lead chat's frame: tells the bridge the view is on screen, scrolls an
/// approval into view on request and opens a task a notification named.
class LeadChatFrame extends ConsumerStatefulWidget {
  const LeadChatFrame({
    super.key,
    required this.sessionId,
    required this.child,
  });

  final String sessionId;
  final Widget child;

  @override
  ConsumerState<LeadChatFrame> createState() => _LeadChatFrameState();
}

class _LeadChatFrameState extends ConsumerState<LeadChatFrame> {
  final Map<String, GlobalKey> _approvalKeys = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _drainPending());
  }

  void _drainPending() {
    if (!mounted) return;
    final p = ref
        .read(pendingLeadTaskProvider.notifier)
        .takeFor(widget.sessionId);
    if (p == null) return;
    openLeadTask(context, ref, sessionId: p.sessionId, taskId: p.taskId);
  }

  void _reveal(String? id) {
    if (id == null) return;
    final target = _approvalKeys[id]?.currentContext;
    if (target != null) Scrollable.ensureVisible(target);
    ref.read(leadRevealApprovalProvider.notifier).set(null);
  }

  /// A card named by a row of the waiting-on-you list: scrolled into view and
  /// given focus so a keyboard user lands on its buttons. A card that is not
  /// on screen (a cancel confirmation is a chat row, and a long chat builds
  /// only the rows near the viewport) has no context to scroll to, and the
  /// request is dropped.
  void _revealCard(String? key) {
    if (key == null) return;
    final id = key.startsWith(_approvalKeyPrefix)
        ? key.substring(_approvalKeyPrefix.length)
        : key;
    final target = _approvalKeys[id]?.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(target);
      Focus.maybeOf(target)?.requestFocus();
    }
    ref.read(leadRevealCardProvider.notifier).set(null);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(leadRevealApprovalProvider, (_, next) => _reveal(next));
    ref.listen(leadRevealCardProvider, (_, next) => _revealCard(next));
    ref.listen(pendingLeadTaskProvider, (_, next) {
      if (next != null) _drainPending();
    });
    return LeadViewLease(
      child: _ApprovalKeys(keys: _approvalKeys, child: widget.child),
    );
  }
}
