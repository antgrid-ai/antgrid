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
import '../../providers/lead_sidebar.dart' show leadSupportedForEntryProvider;
import '../../providers/sessions.dart' show freshSessionsStateProvider;
import '../../providers/pending_lead_task.dart';
import '../../services/app_settings_service.dart';
import '../agent_transcript_view.dart';
import '../transcript/composer_override.dart';
import 'lead_chat_rows.dart';
import 'lead_composer_hook.dart';
import 'lead_confirm_card.dart';
import 'lead_needs_you_card.dart';
import 'lead_task_card_row.dart';
import 'lead_task_ledger.dart' show showLeadHowItsDone;
import 'lead_step_in_bar.dart';
import 'lead_task_strip.dart';

bool _registered = false;

final _mergers = <String, LeadRowMerger>{};

/// Registers the Lead's rows, transcript extras and composer override. Safe to
/// call more than once.
void registerLeadTranscript() {
  if (_registered) return;
  _registered = true;
  registerTranscriptRowBuilder(kLeadRowTask, _taskRow);
  registerTranscriptRowBuilder(kLeadRowConfirm, _confirmRow);
  registerTranscriptRowBuilder(kLeadRowDone, _doneRow);
  registerTranscriptRowBuilder(kLeadRowWrongTask, _wrongTaskRow);
  registerTranscriptRowBuilder(kLeadRowCancelConfirm, _cancelConfirmRow);
  registerTranscriptRowBuilder(kLeadRowStoreUnreadable, _storeUnreadableRow);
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
  final p = payload as ({LeadTaskModel task, LeadStateModel state});
  return Consumer(
    builder: (context, ref, _) => _band(
      LeadDoneCard(
        task: p.task,
        state: p.state,
        onOpenTask: (id) =>
            openLeadTask(context, ref, sessionId: sessionId, taskId: id),
        onClose: (id) async {
          await LeadActions.of(context, ref).closeTask(id);
        },
      ),
    ),
  );
}

Widget _wrongTaskRow(BuildContext context, String sessionId, Object payload) {
  final p =
      payload
          as ({
            String userMessageId,
            String? currentTaskId,
            bool isNewTaskDraft,
            LeadStateModel state,
          });
  return _band(
    LeadWrongTaskLink(
      userMessageId: p.userMessageId,
      currentTaskId: p.currentTaskId,
      isNewTaskDraft: p.isNewTaskDraft,
      state: p.state,
    ),
  );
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
    );
  }
  final state = ref.watch(focusedLeadStateProvider);
  if (state == null) {
    // The frame stays so the view lease and a pending notification are not
    // tied to the first state frame, and the tree keeps one shape.
    return TranscriptSessionExtras(
      allowRevert: false,
      wrap: (column) => LeadChatFrame(sessionId: sessionId, child: column),
    );
  }
  if (state.storeUnreadable) {
    return TranscriptSessionExtras(
      rows: (base) => merger.merge(base, state, raw: raw),
      composer: const SizedBox.shrink(),
      allowRevert: false,
      wrap: (column) => LeadChatFrame(sessionId: sessionId, child: column),
    );
  }
  void openTask(String id) =>
      openLeadTask(context, ref, sessionId: sessionId, taskId: id);
  final phone = leadIsPhone(context);
  final pinned = Builder(
    builder: (context) => LeadPinnedStack(
      state: state,
      onOpenTask: openTask,
      onSeeWhatsRunning: () => showLeadHowItsDone(context, taskIds: const []),
      approvalKeys: _ApprovalKeys.of(context),
    ),
  );
  final strip = LeadTaskStrip(
    state: state,
    phone: phone,
    onOpenTask: openTask,
  );
  return TranscriptSessionExtras(
    rows: (base) => merger.merge(base, state, raw: raw),
    top: phone ? strip : null,
    beforeComposer: phone
        ? pinned
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [pinned, strip],
          ),
    allowRevert: false,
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

  @override
  Widget build(BuildContext context) {
    ref.listen(leadRevealApprovalProvider, (_, next) => _reveal(next));
    ref.listen(pendingLeadTaskProvider, (_, next) {
      if (next != null) _drainPending();
    });
    return LeadViewLease(
      child: _ApprovalKeys(keys: _approvalKeys, child: widget.child),
    );
  }
}
