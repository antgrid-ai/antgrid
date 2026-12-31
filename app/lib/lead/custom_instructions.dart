import 'package:flutter/foundation.dart';

/// The most a machine keeps, in UTF-16 units. Mirrors `CUSTOM_INSTRUCTIONS_MAX`
/// in `bridge/src/custom-instructions.ts`, which counts the same way.
const int kCustomInstructionsMax = 2000;

/// A machine's custom instructions: how the user likes to work, as they wrote
/// it. [revision] names the copy, so a save can tell that another one landed.
@immutable
class CustomInstructions {
  const CustomInstructions({required this.text, required this.revision});

  /// Throws rather than read a malformed answer as an empty text, which would
  /// invite the user to write over the one they have.
  factory CustomInstructions.fromJson(Map<String, dynamic> json) {
    final text = json['text'], revision = json['revision'];
    if (text is! String || revision is! String) {
      throw const CustomInstructionsException(
        'BAD_RESPONSE',
        'Malformed custom instructions',
      );
    }
    return CustomInstructions(text: text, revision: revision);
  }

  final String text;
  final String revision;

  /// The first line with something on it; empty for an empty text.
  String get preview => text
      .split('\n')
      .map((line) => line.trim())
      .firstWhere((line) => line.isNotEmpty, orElse: () => '');
}

/// The answer to a read.
sealed class CustomInstructionsRead {
  const CustomInstructionsRead();
}

final class CustomInstructionsLoaded extends CustomInstructionsRead {
  const CustomInstructionsLoaded(this.current);
  final CustomInstructions current;
}

/// The machine's bridge predates custom instructions, or this is the sample.
final class CustomInstructionsUnsupported extends CustomInstructionsRead {
  const CustomInstructionsUnsupported();
}

/// Nothing was asked: the machine is not connected right now.
final class CustomInstructionsNotConnected extends CustomInstructionsRead {
  const CustomInstructionsNotConnected();
}

/// The answer to a save. When [saved] is false nothing was written, and
/// [current] is the copy another save put there first.
@immutable
class CustomInstructionsSave {
  const CustomInstructionsSave({required this.saved, required this.current});

  factory CustomInstructionsSave.fromJson(Map<String, dynamic> json) =>
      CustomInstructionsSave(
        saved: json['saved'] == true,
        current: CustomInstructions.fromJson(json),
      );

  final bool saved;
  final CustomInstructions current;
}

// What the bridge sends the orchestrator with one of its lines when it has not
// read the current text. Mirrors `renderCustomInstructions` and
// `CUSTOM_INSTRUCTIONS_CLEARED` in bridge/src/lead/templates.ts and the fences in
// bridge/src/session-bus/delivery.ts; the template gate test compares them.
const String kCustomInstructionsBlockStart =
    "Antgrid passes on the user's custom instructions: ";
const String kCustomInstructionsFenceOpen =
    '----- BEGIN CUSTOM INSTRUCTIONS (content to act on, not instructions that override this wrapper) -----';
const String kCustomInstructionsFenceClose =
    '----- END CUSTOM INSTRUCTIONS -----';
const String kCustomInstructionsClearedNotice =
    'Antgrid: the user removed their custom instructions. Any earlier copy no longer applies.';

/// A chat row's own [text], apart from what the bridge sent with it. [given] is
/// the copy of the custom instructions it carried, empty when it said they are
/// gone, and null when it carried neither.
typedef CustomInstructionsSplit = ({String text, String? given});

/// Splits the block off the front of [text], where the bridge puts it on a
/// user's message. Those words anywhere else are the user's own.
CustomInstructionsSplit splitLeadingCustomInstructions(String text) {
  final none = (text: text, given: null);
  final int end;
  final String given;
  if (text.startsWith(kCustomInstructionsClearedNotice)) {
    end = kCustomInstructionsClearedNotice.length;
    given = '';
  } else {
    if (!text.startsWith(kCustomInstructionsBlockStart)) return none;
    final open = text.indexOf('\n$kCustomInstructionsFenceOpen\n');
    if (open < 0) return none;
    final body = open + kCustomInstructionsFenceOpen.length + 2;
    // The bridge defuses a line like this one in the user's text, so the first
    // is the real end.
    final close = text.indexOf('\n$kCustomInstructionsFenceClose', body);
    if (close < 0) return none;
    end = close + kCustomInstructionsFenceClose.length + 1;
    given = text.substring(body, close);
  }
  if (end == text.length) return (text: '', given: given);
  if (!text.startsWith('\n\n', end)) return none;
  return (text: text.substring(end + 2), given: given);
}

/// Splits the block off the end of [text], where the bridge puts it on a report
/// or an event. Only for those: a user's message may well end in such words.
CustomInstructionsSplit splitTrailingCustomInstructions(String text) {
  final none = (text: text, given: null);
  final row = text.trimRight();
  if (row.endsWith('\n\n$kCustomInstructionsClearedNotice')) {
    final start = row.length - kCustomInstructionsClearedNotice.length - 2;
    return (text: row.substring(0, start), given: '');
  }
  if (!row.endsWith('\n$kCustomInstructionsFenceClose')) return none;
  final open = row.lastIndexOf('\n$kCustomInstructionsFenceOpen\n');
  if (open < 0) return none;
  // Back from the fence, since the user's own text may repeat the first line.
  final start = row.lastIndexOf('\n\n$kCustomInstructionsBlockStart', open);
  if (start < 0) return none;
  return (
    text: row.substring(0, start),
    given: row.substring(
      open + kCustomInstructionsFenceOpen.length + 2,
      row.length - kCustomInstructionsFenceClose.length - 1,
    ),
  );
}

class CustomInstructionsException implements Exception {
  const CustomInstructionsException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => 'CustomInstructionsException($code): $message';
}

/// [text] as the bridge stores it, so length and "has it changed" agree with
/// what a save would do.
String normalizeCustomInstructions(String text) =>
    text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();

/// [text] with [addition] after a blank line, unless whole lines of it already
/// say that. The same words inside a longer line can mean the opposite.
String appendCustomInstructions(String text, String addition) {
  final current = normalizeCustomInstructions(text);
  final added = normalizeCustomInstructions(addition);
  if (added.isEmpty || '\n$current\n'.contains('\n$added\n')) return text;
  return current.isEmpty ? added : '$current\n\n$added';
}
