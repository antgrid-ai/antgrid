import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'machine_directory.dart';

final _nameWords = RegExp(r'[A-Z]+(?![a-z])|[A-Z]?[a-z]+|\d+');

/// Two letters for a machine name, short enough to sit in a session row's
/// trailing cell: the initials of its first two words ("MacBook Pro" → "MB",
/// camel case splits), else its first two letters.
String shortMachineTag(String name) {
  final words = _nameWords.allMatches(name).map((m) => m.group(0)!).toList();
  if (words.length >= 2) return (words[0][0] + words[1][0]).toUpperCase();
  final letters = words.isEmpty ? name.trim() : words.first;
  if (letters.isEmpty) return '?';
  return letters.substring(0, letters.length < 2 ? 1 : 2).toUpperCase();
}

/// [machineShortTags] over the machine directory, computed once per change to
/// it rather than once per project row.
final machineShortTagsProvider = Provider<Map<String, String>>(
  (ref) => machineShortTags(ref.watch(machineDirectoryProvider)),
);

/// [shortMachineTag] for every machine, numbered where two would read the
/// same — a tag that cannot tell two machines apart is worse than none.
Map<String, String> machineShortTags(List<MachineInfo> machines) {
  final counts = <String, int>{};
  for (final m in machines) {
    final tag = shortMachineTag(m.name);
    counts[tag] = (counts[tag] ?? 0) + 1;
  }
  final seen = <String, int>{};
  return {
    for (final m in machines)
      m.id: () {
        final tag = shortMachineTag(m.name);
        if (counts[tag] == 1) return tag;
        final n = (seen[tag] ?? 0) + 1;
        seen[tag] = n;
        return '${tag[0]}$n';
      }(),
  };
}
