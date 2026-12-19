import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';
import 'transcript_carbon_kit.dart';

/// Wording for one `ToolDisplay.action`. The vocabulary is mirrored by hand
/// from `ToolAction` in packages/antgrid-agents/src/structured/tool-display.ts.
class ToolVerb {
  final String past;
  final String progressive;

  /// Targets that are prose (a web query, an agent description) read as sans;
  /// paths, commands and identifiers read as mono.
  final bool proseTarget;

  /// Actions with nothing to point at (todo, ask, plan) render without one.
  final bool takesTarget;

  /// Sans text between the target and the scope.
  final String? connector;

  const ToolVerb(
    this.past,
    this.progressive, {
    this.proseTarget = false,
    this.takesTarget = true,
    this.connector,
  });
}

const Map<String, ToolVerb> kToolVerbs = {
  'read': ToolVerb('Read', 'Reading'),
  'list': ToolVerb('Listed', 'Listing'),
  'search': ToolVerb('Searched for', 'Searching for', connector: ' in '),
  'edit': ToolVerb('Edited', 'Editing'),
  'write': ToolVerb('Wrote', 'Writing'),
  'create': ToolVerb('Created', 'Creating'),
  'delete': ToolVerb('Deleted', 'Deleting'),
  'move': ToolVerb('Moved', 'Moving', connector: ' → '),
  'run': ToolVerb('Ran', 'Running'),
  'fetch': ToolVerb('Fetched', 'Fetching'),
  'web': ToolVerb(
    'Searched the web for',
    'Searching the web for',
    proseTarget: true,
  ),
  'call': ToolVerb('Called', 'Calling'),
  'task': ToolVerb('Ran agent', 'Running agent', proseTarget: true),
  'view': ToolVerb('Viewed', 'Viewing'),
  'output': ToolVerb('Read output of', 'Reading output of'),
  'stop': ToolVerb('Stopped', 'Stopping'),
  'todo': ToolVerb('Updated todos', 'Updating todos', takesTarget: false),
  'ask': ToolVerb('Asked a question', 'Asking a question', takesTarget: false),
  'plan': ToolVerb('Presented plan', 'Presenting plan', takesTarget: false),
};

/// Tool-row headers are scanned, not read, so on touch they step down to the
/// label role in the quiet colour and leave prose to the replies. Desktop keeps
/// the reading style.
TextStyle transcriptToolTitleStyle(BuildContext context) {
  final theme = CarbonTheme.of(context);
  return theme.isTouch
      ? theme.typography.label.copyWith(color: theme.colors.textSecondary)
      : transcriptTitleStyle(context);
}

/// Mono counterpart of [transcriptToolTitleStyle] for paths, commands and raw
/// tool ids.
TextStyle transcriptToolDataStyle(BuildContext context) {
  final theme = CarbonTheme.of(context);
  return theme.isTouch
      ? theme.typography.code.copyWith(color: theme.colors.textSecondary)
      : transcriptDataStyle(context);
}

/// The header text for a tool row, or null when the caller should fall back to
/// its raw title. Tense follows `item.status`: running or pending is
/// progressive, anything else is past. [failed] paints every span in the error
/// colour.
InlineSpan? toolHeaderSpan(
  BuildContext context,
  AgentItem item, {
  required bool failed,
}) {
  final d = item.display;
  if (d == null) return null;
  final colors = CarbonTheme.of(context).colors;
  final sans = transcriptToolTitleStyle(
    context,
  ).copyWith(color: failed ? colors.textError : null);
  final mono = transcriptToolDataStyle(
    context,
  ).copyWith(color: failed ? colors.textError : null);

  final summary = d.summary;
  if (summary != null && summary.isNotEmpty) {
    return TextSpan(text: summary, style: sans);
  }

  final verb = kToolVerbs[d.action];
  if (verb == null) return null;
  final target = d.target;
  final hasTarget = target != null && target.isNotEmpty;
  if (verb.takesTarget && !hasTarget) return null;

  final live = item.status == 'running' || item.status == 'pending';
  final children = <InlineSpan>[];
  if (verb.takesTarget) {
    children.add(
      TextSpan(text: target, style: verb.proseTarget ? sans : mono),
    );
    final scope = d.scope;
    if (verb.connector != null && scope != null && scope.isNotEmpty) {
      children.add(TextSpan(text: verb.connector, style: sans));
      children.add(TextSpan(text: scope, style: mono));
    }
    final more = d.more;
    if (more != null && more > 0) {
      children.add(TextSpan(text: ' +$more more', style: sans));
    }
  }
  return TextSpan(
    text: '${live ? verb.progressive : verb.past}${verb.takesTarget ? ' ' : ''}',
    style: sans,
    children: children,
  );
}
