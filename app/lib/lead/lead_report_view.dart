/// How an agent's kept report is shown: a short opening, and what its closing
/// lines say it left open. Display only; the text itself is never changed.
library;

import '../models/lead_state.dart' show LeadAnswer;

/// About how much of a report shows before the reader asks for the rest.
const int kLeadReportOpeningChars = 600;

class LeadReportView {
  const LeadReportView({
    required this.opening,
    required this.body,
    required this.full,
    required this.hasMore,
    this.notVerified,
    this.notDone,
  });

  /// Whole Markdown blocks from the start; empty when the report is nothing but
  /// its closing lines.
  final String opening;

  /// The report without its closing lines, for a page that shows them apart.
  final String body;

  /// The report without the closing lines that say none.
  final String full;

  /// Whether [body] says more than [opening].
  final bool hasMore;

  /// The closing "Not verified" value, or null when it is missing or says none.
  final String? notVerified;

  /// The closing "Not done" value, as [notVerified].
  final String? notDone;
}

/// The labels the bridge asks agents for (`REPORT_LAST_LINES`,
/// `bridge/src/lead/templates.ts`); nothing fails when the two drift apart.
final RegExp _label = RegExp(
  r'^ {0,3}(?:[-*+]\s+)?(?<bold>\*\*|__)?(?<label>not verified|not done)'
  r'(?:\*\*|__)?\s*:(?:\*\*|__)?(?=\s|$)\s*(?<value>.*)$',
  caseSensitive: false,
);
final RegExp _now = RegExp(
  r'^\s*(?:\*\*|__)?now(?:\*\*|__)?\s*:',
  caseSensitive: false,
);
final RegExp _fence = RegExp(r'^\s*(```+|~~~+)');
final RegExp _listItem = RegExp(r'^\s*(?:[-*+]|\d{1,3}[.)])\s+');
final RegExp _indented = RegExp(r'^(?: {2,}|\t)');
final RegExp _heading = RegExp(
  r'^ {0,3}(?:#{1,6}(?:\s|$)|(?:\*\*[^*]+\*\*|__[^_]+__):?\s*$)',
);

/// Marks the lines that sit inside a code fence, the fence lines included.
List<bool> _fenced(List<String> lines) {
  final inside = List<bool>.filled(lines.length, false);
  String? open;
  for (var i = 0; i < lines.length; i++) {
    final mark = _fence.firstMatch(lines[i])?.group(1);
    if (open == null) {
      if (mark == null) continue;
      open = mark;
      inside[i] = true;
    } else {
      inside[i] = true;
      if (mark != null &&
          mark.startsWith(open) &&
          lines[i].trim() == mark) {
        open = null;
      }
    }
  }
  return inside;
}

bool _blank(String line) => line.trim().isEmpty;

typedef _Section = ({int start, int end, String label, String value});

/// The section a label line at [start] opens: the rest of that line, the lines
/// that run straight on from it, and any list or indented text after a gap.
_Section _section(
  List<String> lines,
  List<bool> fenced,
  int start,
  RegExpMatch m,
) {
  var first = m.namedGroup('value')!.trim();
  final bold = m.namedGroup('bold');
  // The mark that closes a line bold from end to end has lost its partner.
  if (bold != null &&
      first.endsWith(bold) &&
      bold.allMatches(first).length.isOdd) {
    first = first.substring(0, first.length - bold.length);
  }
  final value = [first];
  // The next item of a list the label is an item of is not part of its value.
  final item = _listItem.hasMatch(lines[start]);
  bool ends(String line) =>
      _label.hasMatch(line) ||
      _now.hasMatch(line) ||
      (item && _listItem.hasMatch(line) && !_indented.hasMatch(line));
  var end = start + 1;
  var i = start + 1;
  while (i < lines.length) {
    final line = lines[i];
    if (!fenced[i] && ends(line)) break;
    if (!_blank(line) || fenced[i]) {
      value.add(line);
      end = ++i;
      continue;
    }
    var next = i + 1;
    while (next < lines.length && _blank(lines[next])) {
      next++;
    }
    if (next == lines.length) break;
    if (ends(lines[next])) break;
    final goesOn =
        _listItem.hasMatch(lines[next]) || _indented.hasMatch(lines[next]);
    // A label with nothing after it takes whatever comes next.
    if (!goesOn && !value.every(_blank)) break;
    value.add('');
    i = next;
  }
  return (
    start: start,
    end: end,
    label: m.namedGroup('label')!.toLowerCase(),
    value: value.join('\n').trim(),
  );
}

/// The last section of each label. Text may follow one: an open point passed
/// over because the agent added a word after it would read as nothing left open.
Iterable<_Section> _closing(List<String> lines) {
  final fenced = _fenced(lines);
  final last = <String, _Section>{};
  for (var i = 0; i < lines.length; i++) {
    final m = fenced[i] ? null : _label.firstMatch(lines[i]);
    if (m == null) continue;
    final s = _section(lines, fenced, i, m);
    last[s.label] = s;
  }
  return last.values;
}

String _without(List<String> lines, Iterable<_Section> sections) => [
  for (final (i, line) in lines.indexed)
    if (!sections.any((s) => i >= s.start && i < s.end)) line,
].join('\n').replaceFirst(RegExp(r'^(?:[^\S\n]*\n)+'), '').trimRight();

/// Null for no value and for the bare word none; "none. Nothing was pushed."
/// says something, so it stays.
String? _left(String? value) {
  if (value == null || value.isEmpty) return null;
  final bare = value
      .replaceAll(RegExp(r'[*_`]'), '')
      .replaceFirst(_listItem, '')
      .trim();
  final none = RegExp(r'^none[\s.!;,:]*$', caseSensitive: false);
  return none.hasMatch(bare) ? null : value;
}

/// The end (exclusive) of each block of [lines]: a paragraph, table or fence,
/// and a list with all its items however they are spaced.
List<({int start, int end})> _blocks(List<String> lines) {
  final fenced = _fenced(lines);
  final chunks = <({int start, int end})>[];
  int? start;
  for (var i = 0; i < lines.length; i++) {
    if (_blank(lines[i]) && !fenced[i]) {
      if (start != null) chunks.add((start: start, end: i));
      start = null;
    } else {
      start ??= i;
    }
  }
  if (start != null) chunks.add((start: start, end: lines.length));

  final blocks = <({int start, int end})>[];
  var inList = false;
  for (final chunk in chunks) {
    final head = lines[chunk.start];
    if (inList && (_listItem.hasMatch(head) || _indented.hasMatch(head))) {
      blocks.last = (start: blocks.last.start, end: chunk.end);
      continue;
    }
    blocks.add(chunk);
    inList = false;
    for (var i = chunk.start; i < chunk.end; i++) {
      if (!fenced[i] && _listItem.hasMatch(lines[i])) inList = true;
    }
  }
  return blocks;
}

String _opening(List<String> lines) {
  final blocks = _blocks(lines);
  if (blocks.isEmpty) return '';
  String upTo(int end) => lines.sublist(0, end).join('\n');
  bool heading(({int start, int end}) block) =>
      lines.sublist(block.start, block.end).every(_heading.hasMatch);
  // A report says its result first; a heading, table or fence starts the detail.
  bool detail(({int start, int end}) block) =>
      heading(block) ||
      lines[block.start].trimLeft().startsWith('|') ||
      _fence.hasMatch(lines[block.start]);
  var taken = 1;
  while (taken < blocks.length &&
      (blocks.take(taken).every(heading) ||
          (!detail(blocks[taken]) &&
              upTo(blocks[taken].end).length <= kLeadReportOpeningChars))) {
    taken++;
  }
  return upTo(blocks[taken - 1].end);
}

final _views = Expando<LeadReportView>();

/// [answer] as [leadReportView] reads it, worked out once: a long report takes
/// longer than a frame, and its page is rebuilt on every state.
LeadReportView leadAnswerView(LeadAnswer answer) =>
    _views[answer] ??= leadReportView(answer.text);

LeadReportView leadReportView(String report) {
  final lines = report.replaceAll('\r\n', '\n').split('\n');
  final closing = _closing(lines);
  final body = _without(lines, closing);
  final opening = _opening(body.split('\n'));
  String? value(String label) {
    for (final s in closing) {
      if (s.label == label) return _left(s.value);
    }
    return null;
  }

  return LeadReportView(
    opening: opening,
    body: body,
    full: _without(lines, closing.where((s) => _left(s.value) == null)),
    hasMore: body.length > opening.length,
    notVerified: value('not verified'),
    notDone: value('not done'),
  );
}
