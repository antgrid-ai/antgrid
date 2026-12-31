import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_drafts.dart';
import '../../lead/lead_open_task.dart';
import '../../lead/lead_primary.dart';
import '../../lead/lead_reply_actions.dart' show LeadTriageContent;
import '../../lead/lead_strings.dart';
import '../../lead/lead_transcript_overlay.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/session_entry.dart';
import '../../lead/open_lead.dart' show leadEntryIsLocal, openLeadChat;
import '../../providers/agent_catalog.dart' show agentCatalogProvider;
import '../../providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import '../../providers/lead.dart' show leadStateProvider;
import '../../providers/providers.dart' show agentSessionStateProvider;
import '../../providers/lead_sidebar.dart'
    show leadProjectNameForEntry, leadSupportedForEntryProvider;
import '../../providers/project_index.dart' show projectGroupsProvider;
import '../../providers/sessions.dart' show freshSessionsStateProvider;
import '../../providers/pending_lead_task.dart';
import '../../services/app_settings_service.dart';
import '../../util/detached.dart';
import '../agent_transcript_view.dart';
import '../transcript/composer_override.dart';
import '../transcript/transcript_rows.dart';
import 'custom_instructions_editor.dart';
import 'lead_todo_changes_card.dart';
import 'lead_chat_rows.dart';
import 'lead_close_dialog.dart' show showLeadCloseFlow;
import 'lead_composer_hook.dart';
import 'lead_confirm_card.dart';
import 'lead_decision_row.dart';
import 'lead_needs_you_card.dart';
import 'lead_plan_card.dart';
import 'lead_ready_card.dart';
import 'lead_reply_menu.dart';
import 'lead_start_button.dart';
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
  registerTranscriptFooter(
    kLeadReplyFooter,
    (sessionId, payload) =>
        leadTriageFooter(sessionId, payload as LeadTriageContent),
  );
  registerTranscriptRowBuilder(kLeadRowLeadAnswered, _leadAnsweredRow);
  registerTranscriptRowBuilder(kLeadRowAnswerTo, _answerToRow);
  registerTranscriptRowBuilder(kLeadRowDecision, _decisionRow);
  registerTranscriptRowBuilder(kLeadRowPlan, _planRow);
  registerTranscriptRowBuilder(kLeadRowTodosChanges, _todosChangesRow);
  registerTranscriptRowBuilder(kLeadRowCancelConfirm, _cancelConfirmRow);
  registerTranscriptRowBuilder(kLeadRowStoreUnreadable, _storeUnreadableRow);
  registerTranscriptRowBuilder(kLeadRowReady, _readyRow);
  registerTranscriptRowBuilder(kLeadRowSwitched, _switchedRow);
  registerTranscriptRowBuilder(kLeadRowStartedFresh, _startedFreshRow);
  registerTranscriptRowBuilder(kLeadRowStopped, _stoppedRow);
  registerTranscriptRowBuilder(kLeadRowCompacting, _compactingRow);
  registerTranscriptRowBuilder(kLeadRowInstructions, _instructionsRow);
  registerTranscriptReplyMenu(
    kLeadReplyMenu,
    (target) =>
        (context, ref) => leadReplyMenuEntries(context, ref, target),
  );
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
  _marked.clear();
}

// ---- Rows ------------------------------------------------------------------

Widget _band(Widget child) => Padding(
  padding: const EdgeInsets.symmetric(
    // A message's own inset, so these rows share its left edge.
    horizontal: CarbonSpacing.spacing03,
    vertical: CarbonSpacing.spacing03,
  ),
  child: child,
);

Widget _confirmRow(BuildContext context, String sessionId, Object payload) {
  final p = payload as LeadConfirmPayload;
  return _band(
    LeadConfirmCard(
      task: p.task,
      full: p.full,
      holdsPrimary: p.holdsPrimary,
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
  final p = payload as LeadPlanPayload;
  return _band(
    LeadPlanCard(
      plan: p.plan,
      state: p.state,
      holdsPrimary: p.holdsPrimary,
    ),
  );
}

Widget _todosChangesRow(
  BuildContext context,
  String sessionId,
  Object payload,
) {
  final p = payload as LeadTodosChangesPayload;
  return _band(
    LeadTodosChangesCard(
      changeSet: p.changeSet,
      state: p.state,
      holdsPrimary: p.holdsPrimary,
    ),
  );
}

Widget _cancelConfirmRow(
  BuildContext context,
  String sessionId,
  Object payload,
) {
  final p = payload as LeadCancelConfirmPayload;
  return _band(
    LeadCancelConfirmCard(
      needsYou: p.needsYou,
      task: p.task,
      holdsPrimary: p.holdsPrimary,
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

Widget _startedFreshRow(
  BuildContext context,
  String sessionId,
  Object payload,
) => _band(const LeadStartedFreshCaption());

Widget _stoppedRow(BuildContext context, String sessionId, Object payload) {
  final t = CarbonTheme.of(context);
  return _band(
    Text(
      kLeadStoppedTurn,
      style: t.typography.body.copyWith(color: t.colors.textSecondary),
    ),
  );
}

Widget _compactingRow(BuildContext context, String sessionId, Object payload) {
  final t = CarbonTheme.of(context);
  return _band(
    Text(
      kLeadCompacting,
      style: t.typography.body.copyWith(color: t.colors.textSecondary),
    ),
  );
}

Widget _instructionsRow(
  BuildContext context,
  String sessionId,
  Object payload,
) => _band(_InstructionsLine(given: payload as LeadInstructionsGiven));

/// Where the orchestrator was given the user's custom instructions. The copy
/// itself is not shown: the text is the user's own, and View opens it.
class _InstructionsLine extends ConsumerWidget {
  const _InstructionsLine({required this.given});

  final LeadInstructionsGiven given;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final style = t.typography.body.copyWith(color: t.colors.textSecondary);
    final target = given == LeadInstructionsGiven.cleared
        ? null
        : leadInstructionsTarget(ref);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(switch (given) {
          LeadInstructionsGiven.read => kCustomInstructionsGiven,
          LeadInstructionsGiven.changed => kCustomInstructionsGivenChanged,
          LeadInstructionsGiven.cleared => kCustomInstructionsNowEmpty,
        }, style: style),
        if (target != null) ...[
          Text(' · ', style: style),
          CarbonLink(
            label: kCustomInstructionsView,
            semanticLabel: kCustomInstructionsViewAria,
            button: true,
            onPressed: () => detached(
              'LeadTranscript',
              'open custom instructions failed',
              () => openCustomInstructions(context, target: target),
            ),
          ),
        ],
      ],
    );
  }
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

/// What the chat's own rows cannot tell: that the chat began as a fresh start,
/// and which turns the user stopped.
typedef _Marks = ({
  bool startedFresh,
  bool compacting,
  String cancelledTurns,
});

final _marked = <String, (List<TranscriptRow>, _Marks, List<TranscriptRow>)>{};

/// Adds the fresh-start divider at the top, after the last row of each stopped
/// turn a quiet line, and a line at the end while the context compacts.
List<TranscriptRow> _withMarks(
  String sessionId,
  List<TranscriptRow> rows,
  _Marks marks,
) {
  final cached = _marked[sessionId];
  if (cached != null && identical(cached.$1, rows) && cached.$2 == marks) {
    return cached.$3;
  }
  final cancelled = marks.cancelledTurns.isEmpty
      ? const <String>{}
      : marks.cancelledTurns.split(',').toSet();
  final lastOfTurn = <String, int>{};
  for (var i = 0; i < rows.length; i++) {
    final r = rows[i];
    final turn = switch (r) {
      MessageRowData() => r.turnId,
      ErrorRowData() => r.turnId,
      _ => null,
    };
    if (turn != null && cancelled.contains(turn)) lastOfTurn[turn] = i;
  }
  final fresh = marks.startedFresh;
  List<TranscriptRow> out;
  if (!fresh && !marks.compacting && lastOfTurn.isEmpty) {
    out = rows;
  } else {
    final stopAfter = {
      for (final e in lastOfTurn.entries) e.value: e.key,
    };
    out = List<TranscriptRow>.unmodifiable([
      if (fresh)
        TranscriptRow.extension(
          kLeadRowStartedFresh,
          sessionId,
          key: 'started-fresh',
        ),
      for (var i = 0; i < rows.length; i++) ...[
        rows[i],
        if (stopAfter[i] case final turn?)
          TranscriptRow.extension(kLeadRowStopped, turn, key: turn),
      ],
      if (marks.compacting)
        TranscriptRow.extension(
          kLeadRowCompacting,
          sessionId,
          key: 'compacting',
        ),
    ]);
  }
  _marked[sessionId] = (rows, marks, out);
  return out;
}

/// The marks for [sessionId]'s chat. Selected so a streamed delta that changes
/// neither leaves the transcript alone.
_Marks _marksFor(WidgetRef ref, String sessionId) {
  final startedFresh = ref.watch(leadFreshFromProvider(sessionId)) != null;
  final compacting = ref.watch(leadCompactingProvider(sessionId));
  final cancelledTurns = ref.watch(
    agentSessionStateProvider(sessionId).select((a) {
      final turns = a.value?.turns;
      if (turns == null) return '';
      return [
        for (final t in turns)
          if (t.stopReason == 'cancelled') t.turnId,
      ].join(',');
    }),
  );
  return (
    startedFresh: startedFresh,
    compacting: compacting,
    cancelledTurns: cancelledTurns,
  );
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
    _marked.remove(sessionId);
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
  final marks = _marksFor(ref, sessionId);
  if (mode == LeadChatMode.past) {
    return TranscriptSessionExtras(
      rows: (base) => _withMarks(
        sessionId,
        merger.filterOnly(base, raw: raw),
        (
          startedFresh: false,
          compacting: false,
          cancelledTurns: marks.cancelledTurns,
        ),
      ),
      composer: const _ClosedChatLine(),
      allowRevert: false,
      replyActionsAtEnd: true,
      showPermissionPrompts: false,
    );
  }
  final state = ref.watch(focusedLeadStateProvider);
  if (state == null) {
    // The frame stays so the view lease and a pending notification are not
    // tied to the first state frame, and the tree keeps one shape.
    return TranscriptSessionExtras(
      allowRevert: false,
      replyActionsAtEnd: true,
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
  final phone = leadIsPhone(context);
  final foldedIds = ref.watch(leadNeedsYouFoldedProvider);
  final pinnedShown = leadPinnedShown(state, foldedIds, phone: phone);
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
    cardsAndBar = _PhoneNeedsYouBar(
      state: state,
      sessionId: sessionId,
      closeLeadFor: closeLeadFor,
    );
  } else {
    final folded = leadNeedsYouFolded(foldedIds, state);
    cardsAndBar = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Builder(
          // The sheet's bucket too, so a window narrowed to phone width
          // mid-answer finds the draft in the sheet.
          builder: (context) => PageStorage(
            bucket: _LeadDrafts.of(context),
            child: LeadPinnedStack(
              state: state,
              onCloseLead: closeLeadFor(context),
            ),
          ),
        ),
        LeadStatusBar(
          state: state,
          sessionId: sessionId,
          phone: false,
          needsYouAside: folded,
          onShowNeedsYou: () => leadUnfold(container, state),
        ),
      ],
    );
  }
  return TranscriptSessionExtras(
    replyActionsAtEnd: true,
    rows: (base) => _withMarks(
      sessionId,
      _withReady(
        sessionId,
        merger.merge(base, state, raw: raw, pinnedShown: pinnedShown),
        state,
      ),
      marks,
    ),
    // The composer's own inset, so the cards and the bar share its edges.
    beforeComposer: Padding(
      padding: const EdgeInsets.symmetric(horizontal: CarbonSpacing.spacing03),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (state.storeWriteFailing)
            const CarbonNotification(
              kind: CarbonNotificationKind.warning,
              title: kLeadStoreWriteFailing,
            ),
          cardsAndBar,
        ],
      ),
    ),
    allowRevert: false,
    showPermissionPrompts: false,
    wrap: (column) => LeadChatFrame(sessionId: sessionId, child: column),
  );
}

/// The phone's status bar, which also owns the way into the needs-you sheet.
class _PhoneNeedsYouBar extends ConsumerStatefulWidget {
  const _PhoneNeedsYouBar({
    required this.state,
    required this.sessionId,
    required this.closeLeadFor,
  });

  final LeadStateModel state;
  final String sessionId;
  final VoidCallback? Function(BuildContext context) closeLeadFor;

  @override
  ConsumerState<_PhoneNeedsYouBar> createState() => _PhoneNeedsYouBarState();
}

class _PhoneNeedsYouBarState extends ConsumerState<_PhoneNeedsYouBar> {
  bool _sheetOpen = false;

  @override
  void initState() {
    super.initState();
    // "Answer it" is tapped on the workspace page, where this chat is not
    // mounted to hear the request being made.
    _answer(ref.read(leadRevealApprovalProvider));
  }

  /// The user tapped "Answer it", so the sheet may open. Its stack reads the
  /// request and clears it.
  void _answer(String? approvalId) {
    if (approvalId == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (leadPinnedIds(
        widget.state,
      ).contains(leadApprovalCardId(approvalId))) {
        unawaited(_show());
      } else {
        ref.read(leadRevealApprovalProvider.notifier).set(null);
      }
    });
  }

  Future<void> _show() async {
    // An open sheet answers a reveal itself.
    if (_sheetOpen) return;
    _sheetOpen = true;
    await showLeadNeedsYouSheet(
      context,
      onCloseLead: widget.closeLeadFor(context),
      drafts: _LeadDrafts.of(context),
    );
    _sheetOpen = false;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(leadRevealApprovalProvider, (_, next) => _answer(next));
    return LeadStatusBar(
      state: widget.state,
      sessionId: widget.sessionId,
      phone: true,
      needsYouAside: true,
      onShowNeedsYou: () => unawaited(_show()),
    );
  }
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

/// Stands in for a past Lead chat's composer. The sidebar keeps a closed
/// Lead's row while it has tasks, and that row opens this chat, so the way
/// back to a running Lead has to be here.
class _ClosedChatLine extends ConsumerWidget {
  const _ClosedChatLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final entryId = ref.watch(selectedRegistrationIdProvider);
    // Null until the first state frame: which action applies is unknown.
    final open = ref.watch(focusedLeadStateProvider.select((s) => s?.isOpen));
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(CarbonSpacing.spacing04),
      // Wraps, so a long tool name or large text puts the action on its own
      // line instead of overflowing a phone.
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: CarbonSpacing.spacing03,
        runSpacing: CarbonSpacing.spacing03,
        children: [
          Text(
            kLeadClosedChat,
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
          ),
          if (entryId != null && open == true)
            CarbonButton(
              kind: CarbonButtonKind.tertiary,
              size: CarbonButtonSize.small,
              label: kLeadOpenCurrent,
              maxLines: 1,
              onPressed: () => unawaited(
                openLeadChat(context, ref.container, entryId: entryId),
              ),
            )
          else if (entryId != null && open == false)
            LeadStartButton(
              entryId: entryId,
              agents: ref.watch(focusedMachineAgentsProvider),
              kind: CarbonButtonKind.tertiary,
            ),
        ],
      ),
    );
  }
}

/// Half-made answers to the pinned cards, shared by the inline stack and the
/// phone's sheet, so a closed sheet does not lose them.
class _LeadDrafts extends InheritedWidget {
  const _LeadDrafts({required this.drafts, required super.child});

  final PageStorageBucket drafts;

  static PageStorageBucket of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_LeadDrafts>()!.drafts;

  @override
  bool updateShouldNotify(_LeadDrafts old) => !identical(drafts, old.drafts);
}

/// The Lead chat's frame: tells the bridge the view is on screen and opens a
/// task a notification named.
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

  @override
  Widget build(BuildContext context) {
    ref.listen(pendingLeadTaskProvider, (_, next) {
      if (next != null) _drainPending();
    });
    return LeadViewLease(
      child: _LeadDrafts(
        drafts: ref.watch(leadDraftsProvider).answersFor(widget.sessionId),
        child: widget.child,
      ),
    );
  }
}
