import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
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

/// A session whose composer talks to something other than the agent.
abstract class ComposerOverride {
  const ComposerOverride();

  String hintText(BuildContext context);
  bool get slashAndMentions => false;
  bool get attachments => false;
  bool get stopKey => false;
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
