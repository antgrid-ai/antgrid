// Structural mirror gate for the Lead wire shapes.
//
// The Dart models are written by hand against Zod schemas in the bridge. This
// test scrapes each schema's top-level keys out of the bridge source and
// asserts the matching Dart `fromJson` reads every one of them as a literal
// `json['key']`, so a field added on the bridge fails here until the app reads
// it. It is a naming gate only; the round-trip tests cover the values.

import 'dart:io';

import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/session_entry.dart' show kUnreadableLeadMarker;
import 'package:flutter_test/flutter_test.dart';

final _sources = [
  File('../bridge/src/protocol.ts'),
  File('../bridge/src/lead/contracts.ts'),
];

String _stripComments(String s) => s
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
    .split('\n')
    .map((l) => l.replaceFirst(RegExp(r'(^|\s)//.*$'), ''))
    .join('\n');

/// Index of the bracket matching the one at [open], skipping string literals.
int _matching(String s, int open) {
  var depth = 0;
  for (var i = open; i < s.length; i++) {
    final c = s[i];
    if (c == '"' || c == "'" || c == '`') {
      final close = s.indexOf(c, i + 1);
      if (close < 0) break;
      i = close;
      continue;
    }
    if (c == '(' || c == '{' || c == '[') depth++;
    if (c == ')' || c == '}' || c == ']') {
      depth--;
      if (depth == 0) return i;
    }
  }
  throw StateError('unbalanced brackets from offset $open');
}

/// Keys at depth 1 of the object literal starting at [open], and the names of
/// any `...X.shape` spreads.
({Set<String> keys, Set<String> spreads}) _objectEntries(String s, int open) {
  final close = _matching(s, open);
  final body = s.substring(open + 1, close);
  final keys = <String>{};
  final spreads = <String>{};
  final entry = RegExp(r'\s*(?:\.\.\.(\w+)\.shape|(\w+)\s*:|"([^"]+)"\s*:)');
  var depth = 0;
  var atStart = true;
  for (var i = 0; i < body.length; i++) {
    final c = body[i];
    if (atStart && depth == 0) {
      final m = entry.matchAsPrefix(body, i);
      if (m != null) {
        if (m.group(1) != null) spreads.add(m.group(1)!);
        keys.add(m.group(2) ?? m.group(3) ?? '');
        keys.remove('');
        atStart = false;
      } else if (c.trim().isNotEmpty) {
        atStart = false;
      }
    }
    if (c == '"' || c == "'" || c == '`') {
      final end = body.indexOf(c, i + 1);
      if (end < 0) break;
      i = end;
      continue;
    }
    if (c == '(' || c == '{' || c == '[') depth++;
    if (c == ')' || c == '}' || c == ']') depth--;
    if (c == ',' && depth == 0) atStart = true;
  }
  return (keys: keys, spreads: spreads);
}

Set<String> _tsKeys(String name) {
  for (final file in _sources) {
    final source = _stripComments(file.readAsStringSync());
    final m = RegExp(
      '(?:export\\s+)?const\\s+$name\\s*=\\s*',
    ).firstMatch(source);
    if (m == null) continue;
    return _evaluate(source, m.end, name);
  }
  throw StateError('const $name not found in the bridge sources');
}

Set<String> _evaluate(String s, int start, String name) {
  var i = start;
  Set<String> keys;
  final z = RegExp(r'z\.object\(').matchAsPrefix(s, i);
  if (z != null) {
    final paren = z.end - 1;
    final brace = s.indexOf('{', paren);
    final e = _objectEntries(s, brace);
    keys = {...e.keys, for (final sp in e.spreads) ..._tsKeys(sp)};
    i = _matching(s, paren) + 1;
  } else {
    final id = RegExp(r'(\w+)').matchAsPrefix(s, i);
    if (id == null) throw StateError('cannot read initializer of $name');
    keys = id.group(1) == 'BaseMessage' ? <String>{} : _tsKeys(id.group(1)!);
    i = id.end;
  }
  final call = RegExp(r'\s*\.(\w+)\(');
  while (true) {
    final m = call.matchAsPrefix(s, i);
    if (m == null) break;
    final paren = m.end - 1;
    final op = m.group(1)!;
    final end = _matching(s, paren);
    final brace = s.indexOf('{', paren);
    final hasObject = brace > 0 && brace < end;
    if (hasObject && (op == 'extend' || op == 'omit' || op == 'pick')) {
      final e = _objectEntries(s, brace);
      final more = {...e.keys, for (final sp in e.spreads) ..._tsKeys(sp)};
      if (op == 'extend') keys = {...keys, ...more};
      if (op == 'omit') keys = keys.difference(more);
      if (op == 'pick') keys = keys.intersection(more);
    }
    i = end + 1;
  }
  return keys;
}

final _lead = File('lib/models/lead_state.dart');

/// The comment-free body of `<cls>.fromJson`, up to the line that is exactly
/// two spaces and a brace.
String _dartBody(String cls) {
  final source = _lead.readAsStringSync().replaceAll('\r\n', '\n');
  final start = source.indexOf('static $cls? fromJson(');
  if (start < 0) throw StateError('no static $cls? fromJson in $_lead');
  final lines = source.substring(start).split('\n');
  final out = <String>[];
  for (final line in lines.skip(1)) {
    if (line == '  }') return out.join('\n');
    out.add(line.replaceFirst(RegExp(r'//.*$'), ''));
  }
  throw StateError('$cls.fromJson has no closing "  }" line');
}

void _expectRead(Set<String> keys, String cls, {Set<String> except = const {}}) {
  expect(keys, isNotEmpty, reason: 'schema scrape for $cls found nothing');
  final body = _dartBody(cls);
  final missing = [
    for (final k in keys)
      if (!except.contains(k) && !body.contains("json['$k']")) k,
  ];
  expect(missing, isEmpty, reason: '$cls.fromJson does not read $missing');
}

/// The top-level entries of the set literal named [name].
String _setLiteral(String source, String name) {
  final start = source.indexOf('const Set<String> $name');
  if (start < 0) throw StateError('no set $name');
  final brace = source.indexOf('{', source.indexOf('=', start));
  return source.substring(brace, _matching(source, brace) + 1);
}

/// The string literals of the first `z.enum([...])` after [anchor] in the
/// bridge sources.
Set<String> _enumAfter(String anchor) {
  for (final file in _sources) {
    final source = _stripComments(file.readAsStringSync());
    final at = source.indexOf(anchor);
    if (at < 0) continue;
    final start = source.indexOf('z.enum([', at);
    if (start < 0) throw StateError('no z.enum after $anchor');
    final open = source.indexOf('[', start);
    final body = source.substring(open, _matching(source, open));
    return {for (final m in RegExp(r'"([^"]+)"').allMatches(body)) m.group(1)!};
  }
  throw StateError('anchor $anchor not found in the bridge sources');
}

void _expectEnum(Set<String> wire, Iterable<String> dart, String what) {
  expect(wire, isNotEmpty, reason: 'enum scrape for $what found nothing');
  expect(
    dart.where((w) => w != 'unknown').toSet(),
    wire,
    reason: '$what: the Dart enum and the bridge enum differ',
  );
}

void main() {
  test('LeadNeedsYouSchema keys are all read by LeadNeedsYouModel.fromJson', () {
    _expectRead(_tsKeys('LeadNeedsYouSchema'), 'LeadNeedsYouModel');
  });

  test('the worker question and task base schemas are read in full', () {
    _expectRead(_tsKeys('LeadWorkerQuestionSchema'), 'LeadWorkerQuestionModel');
    _expectRead(_tsKeys('LeadTaskBaseSchema'), 'LeadTaskBaseModel');
  });

  test('LeadUserMessageWire keys are all read by LeadUserMessageModel', () {
    _expectRead(_tsKeys('LeadUserMessageWire'), 'LeadUserMessageModel');
  });

  test('LeadSafeguardSchema keys are all read by LeadSafeguardModel', () {
    _expectRead(_tsKeys('LeadSafeguardSchema'), 'LeadSafeguardModel');
  });

  test('AllowedCommandSchema keys are all read by LeadAllowedCommand', () {
    _expectRead(_tsKeys('AllowedCommandSchema'), 'LeadAllowedCommand');
  });

  test('PlanStepSchema keys are all read by LeadPlanStep', () {
    _expectRead(_tsKeys('PlanStepSchema'), 'LeadPlanStep');
  });

  test('IntegrationRecordSchema keys are read by LeadIntegrationModel', () {
    // Bridge bookkeeping the app has no use for.
    _expectRead(
      _tsKeys('IntegrationRecordSchema'),
      'LeadIntegrationModel',
      except: {'attemptId', 'expectedBaseSha', 'branchSha', 'startedAt'},
    );
  });

  test('the Dart enums carry exactly the bridge enum values', () {
    _expectEnum(
      _enumAfter('const TaskStateSchema'),
      LeadTaskState.values.map((e) => e.wire),
      'TaskState',
    );
    _expectEnum(
      _enumAfter('const GoalStateSchema'),
      LeadGoalState.values.map((e) => e.wire),
      'GoalState',
    );
    _expectEnum(
      _enumAfter('const LeadNeedsYouKindSchema'),
      LeadNeedsYouKind.values.map((e) => e.wire),
      'LeadNeedsYouKind',
    );
    _expectEnum(
      _enumAfter('const LeadApprovalSchema'),
      LeadApprovalKind.values.map((e) => e.wire),
      'approval kind',
    );
    _expectEnum(
      _enumAfter('lineText: z.string().max(LEAD_LINE_MAX)'),
      LeadApprovalState.values.map((e) => e.wire),
      'approval state',
    );
    _expectEnum(
      _enumAfter('const LeadStateWireSchema'),
      LeadRunStatus.values.map((e) => e.wire),
      'lead run status',
    );
    _expectEnum(
      _enumAfter('proofKind:'),
      LeadProofKind.values.map((e) => e.wire),
      'proof kind',
    );
  });

  test('the session role and agent leadUnavailable enums are mirrored', () {
    expect(_enumAfter('role: z.enum(["lead"'), {
      'lead',
      kUnreadableLeadMarker,
    });
    final wire = _enumAfter('leadUnavailable:');
    final descriptor = File(
      'lib/models/agent_descriptor.dart',
    ).readAsStringSync();
    for (final v in wire) {
      expect(descriptor.contains("'$v'"), isTrue, reason: '$v is not read');
    }
  });

  test('LeadStateMessage keys are all read by LeadStateModel.fromJson', () {
    _expectRead(
      _tsKeys('LeadStateMessage'),
      'LeadStateModel',
      except: {'type'},
    );
  });

  test('LeadTaskWire keys are all read by LeadTaskModel.fromJson', () {
    _expectRead(_tsKeys('LeadTaskWire'), 'LeadTaskModel');
  });

  test('LeadDraftWire keys are all read by LeadTaskDetailModel.fromJson', () {
    _expectRead(_tsKeys('LeadDraftWire'), 'LeadTaskDetailModel');
  });

  test(
    'LeadTaskDetailSchema keys (the get_task result) are all read by '
    'LeadTaskDetailModel.fromJson',
    () {
      final keys = _tsKeys('LeadTaskDetailSchema');
      expect(keys, contains('evidence'));
      _expectRead(keys, 'LeadTaskDetailModel');
    },
  );

  test('LeadGoalSchema keys are all read by LeadGoalModel.fromJson', () {
    _expectRead(_tsKeys('LeadGoalSchema'), 'LeadGoalModel');
  });

  test('LeadEvidenceSchema keys are all read by LeadEvidenceModel.fromJson', () {
    _expectRead(_tsKeys('LeadEvidenceSchema'), 'LeadEvidenceModel');
  });

  test('LeadApprovalWire keys are all read by LeadApprovalModel.fromJson', () {
    _expectRead(_tsKeys('LeadApprovalWire'), 'LeadApprovalModel');
  });

  test('LeadWorkerWire keys are all read by LeadWorkerModel.fromJson', () {
    _expectRead(_tsKeys('LeadWorkerWire'), 'LeadWorkerModel');
  });

  test('the scraper sees the keys it must (not vacuous)', () {
    expect(_tsKeys('LeadStateMessage'), containsAll(['projectId', 'quiet']));
    expect(_tsKeys('LeadDraftWire'), isNot(contains('history')));
    expect(_tsKeys('LeadDraftWire'), contains('needsYouIds'));
    expect(_tsKeys('LeadApprovalWire'), isNot(contains('permission')));
  });

  test('the lead types stay off the checkout-variable sets', () {
    final source = File(
      'lib/project/project_message_classification.dart',
    ).readAsStringSync();
    for (final name in [
      'kCheckoutVariableMessageTypes',
      'kCheckoutDurableReplayTypes',
    ]) {
      final literal = _setLiteral(source, name);
      expect(literal, isNotEmpty);
      for (final t in ['lead:state', 'lead:result', 'lead:notice']) {
        expect(literal.contains("'$t'"), isFalse, reason: '$t is in $name');
      }
    }
  });
}
