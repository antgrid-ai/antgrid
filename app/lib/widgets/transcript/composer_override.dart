import 'package:flutter/foundation.dart';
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

/// One choice of a [ComposerExtraSetting].
@immutable
class ComposerExtraOption {
  const ComposerExtraOption({
    required this.value,
    required this.label,
    this.description,
  });

  final String value;
  final String label;
  final String? description;

  @override
  bool operator ==(Object other) =>
      other is ComposerExtraOption &&
      other.value == value &&
      other.label == label &&
      other.description == description;

  @override
  int get hashCode => Object.hash(value, label, description);
}

/// A picker an override adds beside Model and Effort for something the agent
/// does not own. It shows [value] as echoed by whoever owns it, with no
/// optimistic state.
///
/// Equality leaves [onChanged] out so an open touch sheet only refreshes when
/// something visible changed.
@immutable
class ComposerExtraSetting {
  const ComposerExtraSetting({
    required this.field,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.quietValue,
    this.enabled = true,
  });

  /// Names the picker's key and its accessible label.
  final String field;
  final String label;
  final String value;
  final List<ComposerExtraOption> options;
  final ValueChanged<String> onChanged;

  /// The value the phone summary leaves unsaid, as it does for a default mode.
  final String? quietValue;
  final bool enabled;

  String get valueLabel {
    for (final o in options) {
      if (o.value == value) return o.label;
    }
    return value;
  }

  @override
  bool operator ==(Object other) =>
      other is ComposerExtraSetting &&
      other.field == field &&
      other.label == label &&
      other.value == value &&
      other.quietValue == quietValue &&
      other.enabled == enabled &&
      listEquals(other.options, options);

  @override
  int get hashCode =>
      Object.hash(field, label, value, quietValue, enabled, Object.hashAll(options));
}

/// A session whose composer talks to something other than the agent.
abstract class ComposerOverride {
  const ComposerOverride();

  String hintText(BuildContext context);
  bool get slashAndMentions => false;
  bool get attachments => false;
  bool get stopKey => false;
  AgentCapabilities? capabilities(AgentCapabilities? c) => c;

  /// Pickers shown after Model and Effort.
  List<ComposerExtraSetting> extraSettings(BuildContext context) => const [];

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
