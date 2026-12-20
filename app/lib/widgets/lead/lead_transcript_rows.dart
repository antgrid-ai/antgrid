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
import 'lead_step_in_bar.dart';
import 'lead_status_bar.dart';

bool _registered = false;

final _mergers = <String, LeadRowMerger>{};

/// Registers the Lead's rows, transcript extras and composer override. Safe to
/// call more than once.
void registerLeadTranscript() {
  if (_registered) return;
  _registered = true;
  registerTranscriptRowBuilder(kLeadRowConfirm, _confirmRow);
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

Widget _confirmRow(BuildContext context, String sessionId, Object payload) {
  final p = payload as ({LeadTaskModel task, bool full});
  return _band(LeadConfirmCard(task: p.task, full: p.full));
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
  return _band(LeadCancelConfirmCard(needsYou: p.needsYou, task: p.task));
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
  VoidCallback? closeLeadFor(BuildContext context) => entryId == null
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
        );
  final Widget cardsAndBar;
  if (phone) {
    // The cards live in a sheet the user opens from the bar, never in the
    // chat, so the composer keeps the screen.
    cardsAndBar = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.storeWriteFailing)
          const CarbonNotification(
            kind: CarbonNotificationKind.warning,
            title: kLeadStoreWriteFailing,
          ),
        Builder(
          builder: (context) => LeadStatusBar(
            state: state,
            sessionId: sessionId,
            phone: true,
            needsYouAside: true,
            onShowNeedsYou: () => unawaited(
              showLeadNeedsYouSheet(
                context,
                onOpenTask: openTask,
                onCloseLead: closeLeadFor(context),
                drafts: _ApprovalKeys.draftsOf(context),
              ),
            ),
          ),
        ),
      ],
    );
  } else {
    final folded = leadNeedsYouFolded(
      ref.watch(leadNeedsYouFoldedProvider),
      state,
    );
    cardsAndBar = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Builder(
          // The sheet's bucket too, so a window narrowed to phone width
          // mid-answer finds the draft in the sheet.
          builder: (context) => PageStorage(
            bucket: _ApprovalKeys.draftsOf(context),
            child: LeadPinnedStack(
              state: state,
              onOpenTask: openTask,
              approvalKeys: _ApprovalKeys.of(context),
              onCloseLead: closeLeadFor(context),
            ),
          ),
        ),
        LeadStatusBar(
          state: state,
          sessionId: sessionId,
          phone: false,
          needsYouAside: folded,
          onShowNeedsYou: () => container
              .read(leadNeedsYouFoldedProvider.notifier)
              .set(
                leadUnfoldIds(container.read(leadNeedsYouFoldedProvider), state),
              ),
        ),
      ],
    );
  }
  return TranscriptSessionExtras(
    rows: (base) =>
        _withReady(sessionId, merger.merge(base, state, raw: raw), state),
    // The composer's own inset, so the cards and the bar share its edges.
    beforeComposer: Padding(
      padding: const EdgeInsets.symmetric(horizontal: CarbonSpacing.spacing03),
      child: cardsAndBar,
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
  const _ApprovalKeys({
    required this.keys,
    required this.drafts,
    required super.child,
  });

  final Map<String, GlobalKey> keys;
  final PageStorageBucket drafts;

  static PageStorageBucket draftsOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_ApprovalKeys>()!.drafts;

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

  /// Half-made answers in the phone's sheet; it lives as long as the chat so a
  /// closed sheet does not lose them.
  final PageStorageBucket _drafts = PageStorageBucket();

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
    _clearAfterFrame(
      () => ref.read(leadRevealApprovalProvider.notifier).set(null),
    );
  }

  /// Cleared after the frame, not inside the notification: the pinned stepper
  /// listens to the same request to select its card.
  void _clearAfterFrame(void Function() clear) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(leadRevealApprovalProvider, (_, next) => _reveal(next));
    ref.listen(pendingLeadTaskProvider, (_, next) {
      if (next != null) _drainPending();
    });
    return LeadViewLease(
      child: _ApprovalKeys(
        keys: _approvalKeys,
        drafts: _drafts,
        child: widget.child,
      ),
    );
  }
}
