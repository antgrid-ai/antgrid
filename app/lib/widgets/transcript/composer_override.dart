import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/agent_event.dart';

/// What the composer reads from the text when an override is consulted.
class ComposerOverrideInput {
  const ComposerOverrideInput({
    required this.lineToCaret,
    required this.caret,
    required this.deleteText,
  });

  /// The first line's text up to the caret; empty when the caret is elsewhere.
  final String lineToCaret;
  final int caret;
  final void Function(int start, int length) deleteText;
}

/// One command a session offers beside its context reading. The context meter
/// becomes a menu of these, and the phone's settings sheet lists them as
/// buttons.
@immutable
class ComposerContextAction {
  const ComposerContextAction({
    required this.label,
    required this.onPressed,
    this.disabledReason,
    this.ghost = false,
  });

  final String label;

  /// Runs with a context that outlives the menu or sheet that fired it; true
  /// when the command went ahead, which closes the phone's sheet.
  final Future<bool> Function(BuildContext context) onPressed;

  /// Non-null disables the command and says why.
  final String? disabledReason;

  /// The quieter button treatment on the phone sheet.
  final bool ghost;

  bool get enabled => disabledReason == null;

  // The callback is left out: it is rebuilt with every composer build and
  // reads its state when it runs, so only what the user sees decides change.
  @override
  bool operator ==(Object other) =>
      other is ComposerContextAction &&
      other.label == label &&
      other.disabledReason == disabledReason &&
      other.ghost == ghost;

  @override
  int get hashCode => Object.hash(label, disabledReason, ghost);
}

/// A session whose composer talks to something other than the agent.
abstract class ComposerOverride {
  const ComposerOverride();

  String hintText(BuildContext context);
  bool get slashAndMentions => false;
  bool get attachments => false;
  bool get stopKey => false;

  /// Whether the stop key shows while a turn runs; only asked when [stopKey].
  /// [draftEmpty] is true with no text and no attachments in the box.
  bool showStopKey({required bool draftEmpty}) => stopKey;

  /// False where something else on screen holds the one primary button, so the
  /// send key steps down.
  bool sendIsPrimary(BuildContext context) => true;

  /// Commands for the context meter; empty keeps the meter a tooltip.
  List<ComposerContextAction> contextActions({required bool turnRunning}) =>
      const [];
  AgentCapabilities? capabilities(AgentCapabilities? c) => c;

  /// Takes the slash-suggestion slot above the field.
  Widget? panel(BuildContext context, ComposerOverrideInput input);

  /// Takes the attachment-chip slot under the field.
  Widget? chip(BuildContext context);

  KeyEventResult onKey(KeyEvent event, ComposerOverrideInput input) =>
      KeyEventResult.ignored;

  /// False keeps the composer's own send path; only the chrome changes.
  bool get replacesSubmit => true;

  /// Sends [text]; true clears the composer. Called only when [replacesSubmit].
  Future<bool> submit(BuildContext context, String text) async => false;
}

typedef ComposerOverrideFor =
    ComposerOverride? Function(WidgetRef ref, String sessionId);

ComposerOverrideFor? _overrideFor;

/// One registrant: a second registration replaces the first.
void registerComposerOverride(ComposerOverrideFor f) => _overrideFor = f;

ComposerOverride? composerOverrideFor(WidgetRef ref, String sessionId) =>
    _overrideFor?.call(ref, sessionId);

@visibleForTesting
void debugResetComposerOverride() => _overrideFor = null;
