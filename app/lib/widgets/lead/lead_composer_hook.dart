import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/agent_event.dart';
import '../../models/lead_state.dart';
import '../../util/detached.dart';
import '../transcript/composer_override.dart';
import '../../screens/leads_screen.dart' show kLeadDefaultConcurrency, kLeadMaxConcurrency;
import 'lead_composer_target.dart';

const String _kOn = 'on';
const String _kOff = 'off';

typedef _PickerState = ({int index, int? dismissedStart});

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

  @override
  String hintText(BuildContext context) => leadIsPhone(context)
      ? kLeadComposerPlaceholderPhone
      : kLeadComposerPlaceholderDesktop;

  // The Lead queues what it is sent, so the send key stays on while it works;
  // slash commands, mentions, attachments and the stop key do not apply.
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

  @override
  List<ComposerExtraSetting> extraSettings(BuildContext context) {
    final run = _ref.watch(focusedLeadStateProvider.select((s) => s?.lead));
    final mode = run?.workerMode;
    if (run == null || run.status == LeadRunStatus.closed || mode == null) {
      return const [];
    }
    // No optimistic value: the label moves when the bridge echoes the change.
    ComposerExtraSetting notice(LeadQuietPushKind kind, String label) {
      final on = run.notifies(kind);
      return ComposerExtraSetting(
        field: 'notify-${kind.wire}',
        label: label,
        value: on ? _kOn : _kOff,
        quietValue: _kOn,
        options: const [
          ComposerExtraOption(
            value: _kOn,
            label: kLeadSettingOn,
            description: kLeadNotifyAlwaysNote,
          ),
          ComposerExtraOption(
            value: _kOff,
            label: kLeadSettingOff,
            description: kLeadNotifyAlwaysNote,
          ),
        ],
        onChanged: (value) {
          // The whole muted set goes in one request, so the other kind's
          // current state is carried over rather than reset.
          final muted = {
            for (final k in LeadQuietPushKind.values)
              if (k == kind ? value == _kOff : !run.notifies(k)) k,
          };
          final actions = LeadActions.of(context, _ref);
          detached(
            'LeadComposer',
            'set quiet pushes failed',
            () => actions.setQuietPushes(muted),
          );
        },
      );
    }

    return [
      ComposerExtraSetting(
        field: 'workerMode',
        label: kLeadWorkerModeField,
        value: mode.wire,
        quietValue: LeadWorkerMode.auto.wire,
        options: [
          for (final m in LeadWorkerMode.values)
            ComposerExtraOption(
              value: m.wire,
              label: leadWorkerModeLabel(m),
              description: leadWorkerModeHelp(m),
            ),
        ],
        onChanged: (wire) {
          final picked = LeadWorkerMode.fromWire(wire);
          if (picked == null) return;
          final actions = LeadActions.of(context, _ref);
          detached(
            'LeadComposer',
            'set worker mode failed',
            () => actions.setWorkerMode(picked),
          );
        },
      ),
      ComposerExtraSetting(
        field: 'concurrency',
        label: kLeadConcurrencyField,
        value: '${run.concurrency}',
        quietValue: '$kLeadDefaultConcurrency',
        options: [
          for (var n = 1; n <= kLeadMaxConcurrency; n++)
            ComposerExtraOption(value: '$n', label: '$n'),
        ],
        onChanged: (value) {
          final n = int.tryParse(value);
          if (n == null) return;
          final actions = LeadActions.of(context, _ref);
          detached(
            'LeadComposer',
            'set concurrency failed',
            () => actions.setConcurrency(n),
          );
        },
      ),
      notice(LeadQuietPushKind.done, kLeadNotifyDone),
      notice(LeadQuietPushKind.workerExited, kLeadNotifyAgentExit),
    ];
  }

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
    _ref.read(leadComposerTargetProvider(sessionId).notifier).set(task.id);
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
    if (target == null || state == null) return null;
    LeadTaskModel? task;
    for (final t in state.tasks) {
      if (t.id == target) task = t;
    }
    if (task == null || leadTaskFinished(task)) {
      // A target that finished or vanished must not silently redirect the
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
    final target = container.read(targetProvider);
    final actions = LeadActions.of(context, _ref);
    final outcome = await actions.say(text, targetTaskId: target);
    if (outcome is! LeadOk) return false;
    // Only the target this message went to: a new one picked meanwhile stays.
    if (container.read(targetProvider) == target) {
      container.read(targetProvider.notifier).set(null);
    }
    picker.reset();
    return true;
  }
}
