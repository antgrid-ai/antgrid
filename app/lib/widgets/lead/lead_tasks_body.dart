import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart' show openLeadTask, showLeadChat;
import '../../lead/lead_tasks_strings.dart';
import '../../lead/lead_tasks_tab.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import '../../providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import '../../providers/lead_hand_over.dart';
import '../../providers/now_ticker.dart';
import 'lead_done_rows.dart';
import 'lead_row_press.dart';
import 'lead_task_card_row.dart';
import 'lead_todo_rows.dart';
import 'lead_worker_settings.dart';

/// The groups folded in one Lead chat's Tasks tab. Finished and dropped work is
/// history, so only those start folded.
///
/// Held outside the widget so the list comes back as the user left it.
final leadTasksFoldedProvider =
    NotifierProvider.family<LeadTasksFolded, Set<LeadTaskGroup>, String>(
      (_) => LeadTasksFolded(),
    );

class LeadTasksFolded extends Notifier<Set<LeadTaskGroup>> {
  @override
  Set<LeadTaskGroup> build() => const {
    LeadTaskGroup.closed,
    LeadTaskGroup.dropped,
  };

  void toggle(LeadTaskGroup g) =>
      state = state.contains(g) ? state.difference({g}) : {...state, g};

  void unfold(LeadTaskGroup g) {
    if (state.contains(g)) state = state.difference({g});
  }
}

/// The Tasks tab's list: the project's tasks and to-dos, grouped by what they
/// need.
class LeadTasksBody extends ConsumerStatefulWidget {
  const LeadTasksBody({
    super.key,
    required this.state,
    required this.sessionId,
  });

  final LeadStateModel state;
  final String sessionId;

  @override
  ConsumerState<LeadTasksBody> createState() => _LeadTasksBodyState();
}

class _LeadTasksBodyState extends ConsumerState<LeadTasksBody> {
  final Map<LeadTaskGroup, GlobalKey> _headers = {
    for (final g in LeadTaskGroup.values) g: GlobalKey(),
  };

  /// The Up next items open for review.
  final Set<String> _reviewing = {};

  @override
  void initState() {
    super.initState();
    final pending = ref.read(leadTasksTabProvider(widget.sessionId)).jumpTo;
    if (pending != null) _jump(pending);
  }

  /// Unfolds [g] and scrolls its header to the top. [g] is taken as a value
  /// because the tab drops the request once this frame is out.
  void _jump(LeadTaskGroup g) {
    final binding = WidgetsBinding.instance;
    // A provider must not be written while the tree is building.
    binding.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(leadTasksFoldedProvider(widget.sessionId).notifier).unfold(g);
      binding.addPostFrameCallback((_) {
        final header = _headers[g]!.currentContext;
        final target = header?.findRenderObject();
        if (header == null || target == null) return;
        // Only the list: Scrollable.ensureVisible would also move the phone's
        // pages.
        final list = Scrollable.maybeOf(header, axis: Axis.vertical);
        if (list != null) unawaited(list.position.ensureVisible(target));
      });
      binding.ensureVisualUpdate();
    });
    binding.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    ref.listen(
      leadTasksTabProvider(widget.sessionId).select((s) => s.jumpTo),
      (_, g) {
        if (g != null) _jump(g);
      },
    );
    final view = leadTasksView(widget.state);
    final folded = ref.watch(leadTasksFoldedProvider(widget.sessionId));
    final shown = [
      for (final g in LeadTaskGroup.values)
        // Keep going is switched off in Up next, so while it is on an empty
        // queue still shows.
        if (view.count(g) > 0 ||
            (g == LeadTaskGroup.upNext && view.todos.keepGoing))
          g,
    ];
    if (shown.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing05),
        child: Text(
          kLeadTasksEmpty,
          style: t.typography.body.copyWith(color: t.colors.textSecondary),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Top of the tab so a long task list cannot bury them.
          const LeadWorkerSettings(),
          for (final g in shown) ...[
            KeyedSubtree(
              key: _headers[g],
              child: _header(
                context,
                g,
                view.count(g),
                open: !folded.contains(g),
              ),
            ),
            if (!folded.contains(g)) ..._rows(context, g, view),
            const SizedBox(height: CarbonSpacing.spacing05),
          ],
        ],
      ),
    );
  }

  List<Widget> _rows(
    BuildContext context,
    LeadTaskGroup g,
    LeadTasksView view,
  ) {
    switch (g) {
      case LeadTaskGroup.upNext:
        return [
          LeadUpNextSection(
            todos: view.todos,
            reviewing: _reviewing,
            onReview: (id) => setState(() {
              if (!_reviewing.remove(id)) _reviewing.add(id);
            }),
            onReviewDone: (id) => setState(() => _reviewing.remove(id)),
          ),
        ];
      case LeadTaskGroup.suggested:
        return [LeadSuggestedSection(items: view.todos.suggestions)];
      case LeadTaskGroup.dropped:
        return [LeadDroppedSection(todos: view.todos)];
      default:
        break;
    }
    final state = widget.state;
    final tasks = view.groups[g]!;
    void open(String id) =>
        openLeadTask(context, ref, sessionId: widget.sessionId, taskId: id);
    final kind = switch (g) {
      LeadTaskGroup.ready ||
      LeadTaskGroup.research => LeadTaskRowKind.ready,
      LeadTaskGroup.closed => LeadTaskRowKind.cancelled,
      _ => LeadTaskRowKind.card,
    };
    return [
      for (final (i, task) in tasks.indexed) ...[
        if (i > 0 && kind == LeadTaskRowKind.card)
          const SizedBox(height: CarbonSpacing.spacing03),
        LeadTaskCardRow(
          task: task,
          kind: kind,
          state: state,
          onOpenTask: open,
          onReply: (id) {
            leadPointComposerAtTask(
              ref.container,
              entryId: ref.read(selectedRegistrationIdProvider),
              leadSessionId: widget.sessionId,
              taskId: id,
            );
            showLeadChat(ref);
          },
        ),
      ],
      if (g == LeadTaskGroup.closed && (state.doneCount ?? 0) > 0)
        LeadDoneRows(
          state: state,
          now: ref.watch(nowMinuteProvider).value ?? DateTime.now(),
          onOpenTask: open,
        ),
    ];
  }

  Widget _header(
    BuildContext context,
    LeadTaskGroup g,
    int count, {
    required bool open,
  }) {
    final t = CarbonTheme.of(context);
    final label = leadGroupHeader(g, count);
    return CarbonInteraction(
      label: label,
      expanded: open,
      excludeChildSemantics: true,
      onPressed: () => ref
          .read(leadTasksFoldedProvider(widget.sessionId).notifier)
          .toggle(g),
      builder: (context, s, _) => LeadRowSurface(
        state: s,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: t.controlHeight),
          child: Row(
            children: [
              CarbonIcon(
                open ? CarbonIcons.chevronDown : CarbonIcons.chevronRight,
                color: t.colors.iconPrimary,
              ),
              const SizedBox(width: CarbonSpacing.spacing03),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.typography.heading.copyWith(
                    color: t.colors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
