import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../lead/lead_strings.dart';
import '../../models/lead_state.dart';
import '../transcript/suggestion_panel.dart';
import 'lead_glyph.dart';

/// The `#` token under the caret: '#' at line start or after whitespace,
/// followed by non-whitespace up to the caret. [start] is the index of the '#'.
({int start, String query})? leadHashToken(String line, int caret) {
  if (caret < 1 || caret > line.length) return null;
  var i = caret;
  while (i > 0) {
    final ch = line[i - 1];
    if (ch == '#') {
      final start = i - 1;
      if (start == 0 || _isSpace(line[start - 1])) {
        return (start: start, query: line.substring(i, caret));
      }
      return null;
    }
    if (_isSpace(ch)) return null;
    i--;
  }
  return null;
}

bool _isSpace(String ch) => ch.trim().isEmpty;

/// Tasks a message can still be pointed at whose title contains [query], in
/// the bridge's order. Finished and draft tasks are not targets: a draft has
/// not been started and a finished one takes no more messages.
List<LeadTaskModel> leadPickerTasks(LeadStateModel s, String query) {
  final needle = query.toLowerCase();
  return [
    for (final t in s.tasks)
      if (switch (t.state) {
            LeadTaskState.done ||
            LeadTaskState.cancelled ||
            LeadTaskState.draft => false,
            _ => true,
          } &&
          t.title.toLowerCase().contains(needle))
        t,
  ];
}

/// The `#` picker above the composer. Filtering, the highlight and keys belong
/// to the composer, which keeps focus.
class LeadTaskPickerPanel extends StatelessWidget {
  const LeadTaskPickerPanel({
    super.key,
    required this.tasks,
    required this.selectedIndex,
    required this.onPick,
  });

  final List<LeadTaskModel> tasks;
  final int selectedIndex;
  final void Function(LeadTaskModel task) onPick;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Semantics(
      label: kLeadOpenTasksAria,
      container: true,
      child: SuggestionPanel<LeadTaskModel>(
        items: tasks,
        selectedIndex: selectedIndex,
        onPick: onPick,
        rowBuilder: (context, task, selected) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            LeadGlyph(state: task.state),
            const SizedBox(width: CarbonSpacing.spacing03),
            Flexible(
              child: Text(
                leadPickerRow(task.title, leadStateWord(task.state)),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.typography.body.copyWith(color: t.colors.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The task a message is aimed at, shown above the composer input until the
/// user removes it.
class LeadTargetChip extends StatelessWidget {
  const LeadTargetChip({
    super.key,
    required this.title,
    required this.onRemove,
  });

  final String title;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.colors.layer02,
        borderRadius: const BorderRadius.all(CarbonShape.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(width: CarbonSpacing.spacing04),
          Flexible(
            child: Text(
              '→ $title',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.typography.body.copyWith(color: t.colors.textPrimary),
            ),
          ),
          CarbonButton.iconOnly(
            icon: const CarbonIcon(CarbonIcons.close),
            semanticLabel: kLeadRemoveTaskAria,
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}
