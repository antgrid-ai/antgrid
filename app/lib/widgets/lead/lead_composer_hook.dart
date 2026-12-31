import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/app_toast.dart';
import '../../lead/lead_primary.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../lead/open_lead.dart' show openLeadChat;
import '../../models/agent_event.dart';
import '../../models/lead_state.dart';
import '../../providers/agent_catalog.dart' show agentCatalogProvider;
import '../../providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import '../../providers/lead_hand_over.dart';
import '../../providers/providers.dart'
    show agentSessionStateProvider, focusAgentInputProvider;
import '../../providers/sessions.dart' show freshSessionsStateProvider;
import '../../utils/platform_utils.dart';
import '../carbon_confirm.dart';
import '../transcript/composer_override.dart';
import 'lead_composer_target.dart';

typedef _PickerState = ({int index, int? dismissedStart});

final _issueNumber = RegExp(r'^\d+$');

class _PickerController extends Notifier<_PickerState> {
  @override
  _PickerState build() => (index: 0, dismissedStart: null);

  void setIndex(int index) =>
      state = (index: index, dismissedStart: state.dismissedStart);

  void dismiss(int tokenStart) => state = (index: 0, dismissedStart: tokenStart);

  void reset() => state = (index: 0, dismissedStart: null);
}

// Holds the highlighted row and the dismissed token across composer rebuilds;
// the composer itself owns neither because the override is rebuilt each frame.
final _leadPickerProvider =
    NotifierProvider.family<_PickerController, _PickerState, String>(
      (sessionId) => _PickerController(),
    );

/// The composer of the current Lead chat: it sends through `say` rather than
/// to the agent, and points a message at a task with `#`.
class LeadComposerOverride extends ComposerOverride {
  const LeadComposerOverride(this._ref, this.sessionId);

  final WidgetRef _ref;
  final String sessionId;

  // The phone has no room for the `#` hint.
  @override
  String hintText(BuildContext context) {
    final entryId = _ref.watch(selectedRegistrationIdProvider);
    if (entryId != null &&
        _ref.watch(leadAttachedSessionProvider(entryId)) != null) {
      return kLeadHandOverPlaceholder;
    }
    final state = _ref.watch(focusedLeadStateProvider);
    final canPick =
        !leadIsPhone(context) &&
        state != null &&
        leadPickerTasks(state, '').isNotEmpty;
    return canPick ? kLeadComposerPlaceholderTasks : kLeadComposerPlaceholder;
  }

  // The Lead queues what it is sent, so once the user types the send key takes
  // the stop key's place; slash commands, mentions and attachments do not
  // apply.
  @override
  bool get stopKey => true;

  @override
  bool showStopKey({required bool draftEmpty}) => draftEmpty;

  @override
  bool sendIsPrimary(BuildContext context) {
    final state = _ref.watch(focusedLeadStateProvider);
    if (state == null) return true;
    final pinnedShown = leadPinnedShown(
      state,
      _ref.watch(leadNeedsYouFoldedProvider),
      phone: leadIsPhone(context),
    );
    return leadPrimaryHolder(state, pinnedShown: pinnedShown) ==
        LeadPrimaryHolder.composer;
  }

  @override
  List<ComposerContextAction> contextActions({required bool turnRunning}) => [
    ComposerContextAction(
      label: kLeadCompactContext,
      disabledReason: _ref.watch(leadCompactingProvider(sessionId))
          ? kLeadCompacting
          : turnRunning
          ? kLeadCompactDisabled
          : null,
      onPressed: _compact,
    ),
    ComposerContextAction(
      label: kLeadStartFreshItem,
      ghost: true,
      onPressed: _startFresh,
    ),
  ];

  Future<bool> _compact(BuildContext context) async =>
      await LeadActions.of(context, _ref).compactLead() is LeadOk;

  Future<bool> _startFresh(BuildContext context) async {
    final container = _ref.container;
    final actions = LeadActions.of(context, _ref);
    final entryId = _ref.read(selectedRegistrationIdProvider);
    final tool = _ref.read(focusedLeadStateProvider)?.lead?.tool;
    final label = tool == null
        ? ''
        : _ref.read(agentCatalogProvider)[tool]?.label ?? tool;
    final working =
        _ref.read(agentSessionStateProvider(sessionId)).value?.isRunning ??
        false;
    final go = await showCarbonConfirm(
      context,
      title: kLeadStartFreshTitle,
      body: [
        leadStartFreshBody(label),
        if (working) kLeadStartFreshStopsTurn,
      ].join('\n\n'),
      confirmLabel: kLeadStartFreshConfirm,
      cancelLabel: kLeadCancel,
    );
    if (!go) return false;
    final outcome = await actions.startFresh();
    final next = outcome is LeadOk ? outcome.result['sessionId'] : null;
    if (next is! String) return false;
    // This chat just became a past one; the new Lead's chat takes its place.
    if (entryId != null) {
      await openLeadChat(
        context.mounted ? context : null,
        container,
        entryId: entryId,
        sessionId: next,
      );
    }
    return true;
  }

  @override
  AgentCapabilities? capabilities(AgentCapabilities? c) => c == null
      ? null
      : AgentCapabilities(
          sessionId: c.sessionId,
          ready: c.ready,
          modes: const [],
          commands: const [],
          models: c.models,
          currentModelId: c.currentModelId,
          currentEffortId: c.currentEffortId,
        );

  ({int start, String query, List<LeadTaskModel> tasks})? _open(
    ComposerOverrideInput input,
    LeadStateModel? state,
  ) {
    if (state == null) return null;
    final token = leadHashToken(input.lineToCaret, input.caret);
    final dismissed = _ref.read(_leadPickerProvider(sessionId)).dismissedStart;
    if (dismissed != null && dismissed != token?.start) {
      // The dismissed `#` is gone or moved, so a later one may open the
      // picker again. Resetting waits for the frame: this runs in build.
      final picker = _ref.read(_leadPickerProvider(sessionId).notifier);
      SchedulerBinding.instance.addPostFrameCallback((_) => picker.reset());
    }
    if (token == null) return null;
    if (dismissed == token.start) return null;
    // `#42` names an issue, and Enter must send it rather than pick a task.
    if (_issueNumber.hasMatch(token.query)) return null;
    final tasks = leadPickerTasks(state, token.query);
    if (tasks.isEmpty) return null;
    return (start: token.start, query: token.query, tasks: tasks);
  }

  void _pick(
    LeadTaskModel task,
    ComposerOverrideInput input,
    int start,
  ) {
    input.deleteText(start, input.lineToCaret.length - start);
    leadPointComposerAtTask(
      _ref.container,
      entryId: _ref.read(selectedRegistrationIdProvider),
      leadSessionId: sessionId,
      taskId: task.id,
    );
    _ref.read(_leadPickerProvider(sessionId).notifier).reset();
  }

  @override
  Widget? panel(BuildContext context, ComposerOverrideInput input) {
    final open = _open(input, _ref.watch(focusedLeadStateProvider));
    if (open == null) return null;
    final picker = _ref.watch(_leadPickerProvider(sessionId));
    return LeadTaskPickerPanel(
      tasks: open.tasks,
      selectedIndex: math.min(picker.index, open.tasks.length - 1),
      onPick: (task) => _pick(task, input, open.start),
    );
  }

  @override
  Widget? chip(BuildContext context) {
    final target = _ref.watch(leadComposerTargetProvider(sessionId));
    final state = _ref.watch(focusedLeadStateProvider);
    final entryId = _ref.watch(selectedRegistrationIdProvider);
    final attached = entryId == null
        ? null
        : _ref.watch(leadAttachedSessionProvider(entryId));
    if (attached != null) {
      return _attachedChip(context, entryId!, attached, state);
    }
    if (target == null || state == null) return null;
    LeadTaskModel? task;
    for (final t in state.tasks) {
      if (t.id == target) task = t;
    }
    if (task == null || !leadTaskTakesMessages(task)) {
      // A target that was cancelled, marked done or vanished must not silently redirect the
      // next message; clearing waits for the frame because this runs in build.
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        _ref.read(leadComposerTargetProvider(sessionId).notifier).set(null);
      });
      return null;
    }
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: LeadTargetChip(
        title: task.title,
        onRemove: () =>
            _ref.read(leadComposerTargetProvider(sessionId).notifier).set(null),
      ),
    );
  }

  Widget? _attachedChip(
    BuildContext context,
    String entryId,
    LeadAttachedSession attached,
    LeadStateModel? state,
  ) {
    final sessions = _ref.watch(freshSessionsStateProvider)?.sessions;
    final entry = sessions?.firstWhereOrNull(
      (s) => s.id == attached.sessionId && !s.archived,
    );
    // Absence counts only once the list holds this chat's own row; before that
    // the list has not landed.
    final gone =
        entry == null && (sessions?.any((s) => s.id == sessionId) ?? false);
    final taken =
        (entry != null && (entry.leadOwned || entry.isLeadRow)) ||
        leadSessionTask(state, attached.sessionId) != null;
    final provider = leadAttachedSessionProvider(entryId);
    if ((gone || taken) && !_ref.read(provider.notifier).sending) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted || _ref.read(provider) != attached) return;
        _ref.read(provider.notifier).clear();
        AppToaster.maybeOf(context)?.showMessage(
          leadErrorText(taken ? 'HAND_OVER_TAKEN' : 'HAND_OVER_NO_SESSION'),
          kind: ToastKind.error,
        );
      });
      return null;
    }
    // Attached after the target was picked, so the session is the newer choice.
    if (_ref.read(leadComposerTargetProvider(sessionId)) != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        _ref.read(leadComposerTargetProvider(sessionId).notifier).set(null);
      });
    }
    return _AttachedSessionChip(
      key: ValueKey(attached.sessionId),
      name: entry?.name ?? attached.name,
      line: leadHandOverAttached(state?.lead?.workerMode),
      onShown: () {
        // Not on a phone, where focus raises the keyboard over the chat.
        if (context.mounted && !isMobilePlatform) {
          _ref.read(focusAgentInputProvider)?.call();
        }
      },
      onRemove: () => _ref.read(provider.notifier).clear(),
    );
  }

  @override
  KeyEventResult onKey(KeyEvent event, ComposerOverrideInput input) {
    final open = _open(input, _ref.read(focusedLeadStateProvider));
    if (open == null) return KeyEventResult.ignored;
    final picker = _ref.read(_leadPickerProvider(sessionId));
    final notifier = _ref.read(_leadPickerProvider(sessionId).notifier);
    final count = open.tasks.length;
    final index = math.min(picker.index, count - 1);
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      notifier.setIndex((index + 1) % count);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      notifier.setIndex((index - 1 + count) % count);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _pick(open.tasks[index], input, open.start);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      notifier.dismiss(open.start);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Future<bool> submit(BuildContext context, String text) async {
    // Held across the await: the chat can be left mid-send, and the chip must
    // still be cleared or the next message would go to that task.
    final container = _ref.container;
    final targetProvider = leadComposerTargetProvider(sessionId);
    final picker = _ref.read(_leadPickerProvider(sessionId).notifier);
    final entryId = container.read(selectedRegistrationIdProvider);
    final attachedProvider = entryId == null
        ? null
        : leadAttachedSessionProvider(entryId);
    final attached = attachedProvider == null
        ? null
        : container.read(attachedProvider);
    // The bridge refuses a message that carries both.
    final target = attached == null ? container.read(targetProvider) : null;
    final actions = LeadActions.of(context, _ref);
    final attachment = attached == null
        ? null
        : container.read(attachedProvider!.notifier);
    attachment?.sending = true;
    final LeadOutcome outcome;
    try {
      outcome = await actions.say(
        text,
        targetTaskId: target,
        handOverSessionId: attached?.sessionId,
      );
    } finally {
      attachment?.sending = false;
    }
    if (outcome is! LeadOk) return false;
    // Only what this message carried: a new pick made meanwhile stays.
    if (attached != null) {
      if (container.read(attachedProvider!) == attached) {
        container.read(attachedProvider.notifier).clear();
      }
    } else if (container.read(targetProvider) == target) {
      container.read(targetProvider.notifier).set(null);
    }
    picker.reset();
    return true;
  }
}

/// The session the next message hands over, with what sending does to it.
class _AttachedSessionChip extends StatefulWidget {
  const _AttachedSessionChip({
    super.key,
    required this.name,
    required this.line,
    required this.onShown,
    required this.onRemove,
  });

  final String name;
  final String line;

  /// Once, after the first frame that shows the chip.
  final VoidCallback onShown;
  final VoidCallback onRemove;

  @override
  State<_AttachedSessionChip> createState() => _AttachedSessionChipState();
}

class _AttachedSessionChipState extends State<_AttachedSessionChip> {
  @override
  void initState() {
    super.initState();
    // The composer publishes its focus hook in a frame callback registered
    // before this one.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onShown();
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CarbonSpacing.spacing03),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          CarbonTag(
            label: widget.name,
            icon: const CarbonIcon(CarbonIcons.chat),
            onDismissed: widget.onRemove,
            dismissLabel: kLeadHandOverRemoveAria,
          ),
          const SizedBox(height: CarbonSpacing.spacing02),
          Text(
            widget.line,
            style: t.typography.helper.copyWith(color: t.colors.textSecondary),
          ),
        ],
      ),
    );
  }
}
