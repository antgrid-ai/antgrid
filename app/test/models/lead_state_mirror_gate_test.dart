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
    .replaceAll('\r\n', '\n')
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
  final z = RegExp(r'(?:z\.object|S)\(').matchAsPrefix(s, i);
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
    final source = _stripComments(
      file.readAsStringSync(),
    ).replaceAll(RegExp(r'z\s*\.enum\('), 'z.enum(');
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

  test('the Lead conversation shapes are read in full', () {
    _expectRead(_tsKeys('LeadNowSchema'), 'LeadNowModel');
    _expectRead(_tsKeys('LeadPlainQuestionSchema'), 'LeadPlainQuestionModel');
    _expectRead(_tsKeys('LeadDecisionWireSchema'), 'LeadDecisionModel');
    _expectRead(_tsKeys('LeadLeadQuestionSchema'), 'LeadLeadQuestionModel');
    _expectRead(_tsKeys('LeadMessageTriageSchema'), 'LeadMessageTriageModel');
    _expectRead(_tsKeys('LeadAnswerWire'), 'LeadAnswerSummary');
    _expectRead(_tsKeys('LeadAnswerBasisWire'), 'LeadAnswerBasis');
  });

  test('the to-do list and plan shapes are read in full', () {
    _expectRead(_tsKeys('LeadTodosWire'), 'LeadTodosModel');
    _expectRead(_tsKeys('LeadTodosMetaSchema'), 'LeadTodosMetaModel');
    _expectRead(_tsKeys('LeadTodoItemWire'), 'LeadTodoItemModel');
    _expectRead(_tsKeys('LeadPlanHeaderWire'), 'LeadPlanHeaderModel');
    _expectRead(_tsKeys('LeadChangeSetWire'), 'LeadChangeSetModel');
    _expectRead(_tsKeys('LeadDroppedWire'), 'LeadDroppedModel');
    _expectRead(_tsKeys('TodosPlanSchema'), 'LeadPlanModel');
  });

  test('the changed files shapes are read in full', () {
    _expectRead(_tsKeys('LeadTaskChangesSchema'), 'LeadTaskChanges');
    _expectRead(_tsKeys('LeadChangesReplySchema'), 'LeadChangeList');
    _expectRead(_tsKeys('LeadChangeDiffReplySchema'), 'LeadChangeDiff');
  });

  test('LeadSafeguardSchema keys are all read by LeadSafeguardModel', () {
    _expectRead(_tsKeys('LeadSafeguardSchema'), 'LeadSafeguardModel');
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
      _enumAfter('lineText: z.string().max('),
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
    _expectEnum(
      _enumAfter('const LeadStopKindSchema'),
      LeadStopKind.values.map((e) => e.name),
      'stop kind',
    );
  });

  test('the decision, question and to-do enums are mirrored', () {
    _expectEnum(
      _enumAfter('const LeadDecisionStateSchema'),
      LeadDecisionState.values.map((e) => e.wire),
      'decision state',
    );
    _expectEnum(
      _enumAfter('const LeadDecisionScopeSchema'),
      LeadDecisionScope.values.map((e) => e.wire),
      'decision scope',
    );
    _expectEnum(
      _enumAfter('waitsOn: z.enum('),
      LeadWaitsOn.values.map((e) => e.wire),
      'waitsOn',
    );
    _expectEnum(
      _enumAfter('answeredBy: z.enum(["user"'),
      LeadAnsweredBy.values.map((e) => e.wire),
      'answeredBy',
    );
    _expectEnum(
      _enumAfter('handedReason:'),
      LeadHandedReason.values.map((e) => e.wire),
      'handedReason',
    );
    _expectEnum(
      _enumAfter('const LeadAnswerBasisWire'),
      LeadAnswerBasisKind.values.map((e) => e.wire),
      'answer basis kind',
    );
    _expectEnum(
      _enumAfter('const LeadMessageTriageSchema'),
      LeadTriageOutcome.values.map((e) => e.wire),
      'triage outcome',
    );
    _expectEnum(
      _enumAfter('const LeadTodosMetaSchema'),
      LeadTodosSource.values.map((e) => e.wire),
      'to-do source',
    );
    _expectEnum(
      _enumAfter('const TodosChangeKindSchema'),
      LeadChangeKind.values.map((e) => e.wire),
      'to-do change kind',
    );
    _expectEnum(
      _enumAfter('const TodosPlanSchema'),
      LeadPlanStatus.values.map((e) => e.wire),
      'plan status',
    );
    _expectEnum(
      _enumAfter('const TodosChangeSetSchema'),
      LeadNextUp.values.map((e) => e.wire),
      'next up',
    );
  });

  test('every wire via value of a user message is mirrored', () {
    final source = _stripComments(
      File('../bridge/src/lead/contracts.ts').readAsStringSync(),
    );
    final at = source.indexOf('const USER_MESSAGE_WIRE_VIA');
    final open = source.indexOf('[', at);
    final wire = {
      for (final m in RegExp(
        r'"([^"]+)"',
      ).allMatches(source.substring(open, _matching(source, open)))) m.group(1)!,
    };
    _expectEnum(wire, LeadMessageVia.values.map((e) => e.wire), 'via');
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

  test('the hand over is read in full', () {
    _expectRead(_tsKeys('LeadHandOverWire'), 'LeadHandOverModel');
    _expectEnum(
      _enumAfter('const HandOverStepSchema'),
      LeadHandOverStep.values.map((e) => e.wire),
      'hand over step',
    );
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
    // The draft's digest belongs to the task summary that sends Start, so
    // LeadTaskModel reads it from the same object.
    _expectRead(
      _tsKeys('LeadDraftWire'),
      'LeadTaskDetailModel',
      except: {'digest'},
    );
    expect(_dartBody('LeadTaskModel'), contains("json['digest']"));
  });

  test(
    'LeadTaskDetailSchema keys (the get_task result) are all read by '
    'LeadTaskDetailModel.fromJson',
    () {
      final keys = _tsKeys('LeadTaskDetailSchema');
      expect(keys, contains('newBranch'));
      _expectRead(keys, 'LeadTaskDetailModel');
    },
  );

  test('LeadGoalSchema keys are all read by LeadGoalModel.fromJson', () {
    _expectRead(_tsKeys('LeadGoalSchema'), 'LeadGoalModel');
  });

  test('LeadApprovalWire keys are all read by LeadApprovalModel.fromJson', () {
    _expectRead(_tsKeys('LeadApprovalWire'), 'LeadApprovalModel');
  });

  test('LeadWorkerWire keys are all read by LeadWorkerModel.fromJson', () {
    _expectRead(_tsKeys('LeadWorkerWire'), 'LeadWorkerModel');
  });

  test('the scraper sees the keys it must (not vacuous)', () {
    expect(_tsKeys('LeadStateMessage'), containsAll(['projectId', 'quiet']));
    expect(
      _tsKeys('LeadStateMessage'),
      containsAll(['decisions', 'todos', 'leadAnswers']),
    );
    expect(_tsKeys('LeadDraftWire'), isNot(contains('history')));
    expect(_tsKeys('LeadDraftWire'), contains('needsYouIds'));
    expect(_tsKeys('LeadApprovalWire'), isNot(contains('permission')));
  });

  test('LeadDoneRecordSchema and LeadDonePageSchema keys are all read', () {
    expect(_tsKeys('LeadDoneRecordSchema'), containsAll(['id', 'closedBy']));
    _expectRead(_tsKeys('LeadDoneRecordSchema'), 'LeadDoneRecord');
    _expectRead(_tsKeys('LeadDonePageSchema'), 'LeadDonePage');
  });

  test('the kept answer shapes are mirrored', () {
    expect(_tsKeys('LeadAnswerSchema'), {'goals', 'text', 'at', 'endCut'});
    _expectRead(_tsKeys('LeadAnswerSchema'), 'LeadAnswer');
    _expectRead(_tsKeys('LeadAnswersSchema'), 'LeadAnswers');
  });

  test('the kept copy shapes and reasons are mirrored', () {
    expect(_tsKeys('LeadKeptCopySchema'), containsAll(['copyId', 'seen']));
    _expectRead(_tsKeys('LeadKeptCopySchema'), 'LeadKeptCopy');
    _expectRead(_tsKeys('LeadKeptCopiesSchema'), 'LeadKeptCopies');
    _expectEnum(
      _enumAfter('const LeadKeptCopySchema'),
      LeadKeptCopyReason.values.map((e) => e.wire),
      'kept copy reason',
    );
  });

  test('each period menu carries exactly the periods its bridge accepts', () {
    final source = _stripComments(
      File('../bridge/src/lead/contracts.ts').readAsStringSync(),
    );
    for (final (schema, options) in [
      ('LeadMarkDoneAfterDaysSchema', LeadCleanupAfter.options),
      ('LeadCleanupAfterDaysSchema', LeadCleanupAfter.legacyOptions),
    ]) {
      final start = source.indexOf('export const $schema');
      expect(start, isNonNegative, reason: schema);
      final text = source.substring(start, source.indexOf(';', start));
      final wire = [
        for (final m in RegExp(r'z\.literal\((\d+)\)').allMatches(text))
          int.parse(m.group(1)!),
      ];
      expect(wire, isNotEmpty, reason: schema);
      expect(text, contains('.nullable()'));
      expect([for (final v in options) v.days], [...wire, null]);
    }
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
