import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

/// Wire fixtures shared by the Lead service and provider tests.
Map<String, dynamic> leadGoalSummary(String id) => {
  'id': id,
  'title': 'Goal $id',
  'ref': 'g$id',
  'state': 'open',
  'proofKind': 'report',
};

Map<String, dynamic> leadTaskSummary(String id, {String title = ''}) => {
  'id': id,
  'title': title.isEmpty ? 'Task $id' : title,
  'short': 'T$id',
  'state': 'working',
  'order': 1,
  'areas': <String>['app'],
  'asked': 1000,
  'firstMessageId': 'm-$id',
  'firstWords': 'do the thing',
  'n': 0,
  'm': 1,
  'goals': [leadGoalSummary('1')],
  'busy': false,
  'needsYouIds': <String>[],
  'safeguardCount': 0,
  'routineCount': 0,
  'reportOnly': false,
};

Map<String, dynamic> leadFullGoal(String id) => {
  'id': id,
  'title': 'Goal $id',
  'ref': 'g$id',
  'quote': 'make it so',
  'sourceMessageId': 'm1',
  'addedAt': 10,
  'addedAfterStart': false,
  'dependsOn': <String>[],
  'expects': 'the tests pass',
  'proof': {'kind': 'report'},
  'state': 'open',
};

/// A task's full detail, as a draft carries it in a frame and as `get_task`
/// answers it.
Map<String, dynamic> leadDraftDetail(String id) => {
  'id': id,
  'title': 'Draft',
  'short': 'Draft',
  'slug': 'draft',
  'areas': <String>[],
  'state': 'draft',
  'order': 2,
  'createdAt': 900,
  'firstMessageId': 'm9',
  'goals': [leadFullGoal('1')],
  'safeguards': <Map<String, dynamic>>[],
  'firstWords': 'draft words',
  'needsYouIds': <String>[],
};

Map<String, dynamic> leadStateFrame(List<Map<String, dynamic>> tasks) => {
  'projectId': 'p',
  'at': 5000,
  'lead': {
    'sessionId': 's-lead',
    'tool': 'claude',
    'status': 'running',
    'concurrency': 3,
  },
  'tasks': tasks,
  'approvals': <Map<String, dynamic>>[],
  'needsYou': <Map<String, dynamic>>[],
  'workers': <Map<String, dynamic>>[],
  'userMessages': <Map<String, dynamic>>[],
  'quiet': false,
  'leadAnswers': <Map<String, dynamic>>[],
  'decisions': <Map<String, dynamic>>[],
  'todos': leadTodosJson(),
};


// ---- UI fixtures -----------------------------------------------------------

/// A wall-clock moment on the fixed fixture day, as epoch milliseconds.
int leadAt(int hour, int minute) =>
    DateTime(2026, 12, 12, hour, minute).millisecondsSinceEpoch;

Map<String, Object?> leadGoalJson(
  String id, {
  String? title,
  String ref = '',
  String state = 'open',
  String proofKind = 'report',
  String? expects,
}) => {
  'id': id,
  'title': title ?? 'Goal $id',
  'ref': ref.isEmpty ? 'goal $id' : ref,
  'state': state,
  'proofKind': proofKind,
  'expects': ?expects,
};

/// A started task as a `lead:state` frame carries it (the light summary).
Map<String, Object?> leadTaskJson(
  String id, {
  String? title,
  String? short,
  String state = 'working',
  int order = 1,
  List<String> areas = const ['app'],
  int n = 0,
  int m = 1,
  List<Map<String, Object?>>? goals,
  Map<String, Object?>? now,
  int? lastActivityAt,
  int? finishedAt,
  String? doneSummary,
  List<String> afterTaskIds = const [],
  Map<String, Object?>? questionWithLead,
  String? newBranch,
  Map<String, Object?>? pr,
  Map<String, Object?>? wake,
  String? waitingOn,
  String? waitingOnTaskId,
  List<String> needsYouIds = const [],
  int asked = 0,
  String? firstMessageId,
  String firstWords = 'do the thing',
  int safeguardCount = 0,
  int routineCount = 0,
  bool noBranch = false,
  int? answeredAt,
}) => {
  'id': id,
  'title': title ?? 'Task $id',
  'short': short ?? 'T$id',
  'state': state,
  'order': order,
  'areas': areas,
  'asked': asked == 0 ? leadAt(10, 2) : asked,
  'firstMessageId': firstMessageId ?? 'm-$id',
  'firstWords': firstWords,
  'n': n,
  'm': m,
  'goals': goals ?? [leadGoalJson('$id-g1')],
  'now': ?now,
  'lastActivityAt': ?lastActivityAt,
  'finishedAt': ?finishedAt,
  'doneSummary': ?doneSummary,
  'afterTaskIds': afterTaskIds,
  'questionWithLead': ?questionWithLead,
  'newBranch': ?newBranch,
  'pr': ?pr,
  'wake': ?wake,
  'waitingOn': ?waitingOn,
  'waitingOnTaskId': ?waitingOnTaskId,
  'busy': false,
  'needsYouIds': needsYouIds,
  'safeguardCount': safeguardCount,
  'routineCount': routineCount,
  'reportOnly': false,
  if (noBranch) 'noBranch': true,
  'answeredAt': ?answeredAt,
};

Map<String, Object?> leadApprovalJson({
  String id = 'a1',
  String? taskId = 't1',
  String? goalId = 't1-g3',
  String command = 'bun run --filter antgrid-relay migrate',
  bool hard = false,
  String? risk,
  String kind = 'worker_prompt',
  String state = 'open',
  int? createdAt,
}) => {
  'id': id,
  'taskId': taskId,
  'goalId': ?goalId,
  'kind': kind,
  'command': command,
  if (hard) 'hard': true,
  'risk': ?risk,
  'createdAt': createdAt ?? leadAt(11, 20),
  'state': state,
};

Map<String, Object?> leadNeedsYouJson({
  String id = 'ny1',
  String kind = 'approval',
  String? taskId = 't1',
  String? goalId,
  String? approvalId,
  Map<String, Object?> detail = const {},
  int? since,
  Map<String, Object?>? question,
  String? waitsOn,
  int? leadSeenAt,
  Map<String, Object?>? plain,
  String? answeredBy,
  Map<String, Object?>? leadAnswer,
  String? handedReason,
  Map<String, Object?>? ask,
}) => {
  'id': id,
  'taskId': ?taskId,
  'goalId': ?goalId,
  'kind': kind,
  'approvalId': ?approvalId,
  'since': since ?? leadAt(11, 20),
  'detail': detail,
  'question': ?question,
  'waitsOn': ?waitsOn,
  'leadSeenAt': ?leadSeenAt,
  'plain': ?plain,
  'answeredBy': ?answeredBy,
  'leadAnswer': ?leadAnswer,
  'handedReason': ?handedReason,
  'ask': ?ask,
};

Map<String, Object?> leadWorkerJson({
  String sessionId = 'w1',
  String taskId = 't1',
  String tool = 'claude',
  String? branch = 'orchestrator/rate-limit',
  bool running = true,
  bool inControl = false,
  String? inControlVia,
}) => {
  'sessionId': sessionId,
  'taskId': taskId,
  'tool': tool,
  'branch': ?branch,
  'checkoutKind': 'worktree',
  'running': running,
  'wantRunning': running,
  'inControl': inControl,
  'inControlVia': ?inControlVia,
};

/// The hand over of the user's session `s1` as the bridge sends it on a task.
Map<String, Object?> leadHandOverJson(
  String step, {
  String sessionId = 's1',
  bool now = false,
  String? failedCode,
  bool takenBack = false,
}) => {
  'sessionId': sessionId,
  'name': 'Login fix',
  'step': step,
  'since': 1,
  if (now) 'now': true,
  if (failedCode != null) 'failed': {'code': failedCode},
  if (takenBack) 'takenBack': true,
};

Map<String, Object?> leadUserMessageJson(
  String id, {
  String? taskId,
  String binding = 'task',
  String via = 'chat',
  String preview = 'do the thing',
  int? at,
  Map<String, Object?>? triage,
  List<String>? alsoTaskIds,
  Map<String, Object?>? answerTo,
}) => {
  'id': id,
  'at': at ?? leadAt(10, 2),
  'taskId': ?taskId,
  'binding': binding,
  'via': via,
  'preview': preview,
  'triage': ?triage,
  'alsoTaskIds': ?alsoTaskIds,
  'answerTo': ?answerTo,
};

/// The default story: a task that needs you, two working, one queued behind
/// another, one done.
List<Map<String, Object?>> leadStoryTasks() => [
  leadTaskJson(
    't1',
    title: 'Rate limit on relay hello',
    short: 'Rate limit',
    state: 'needs_you',
    order: 1,
    areas: const ['relay', 'app'],
    n: 1,
    m: 4,
    goals: [
      leadGoalJson(
        't1-g1',
        title: 'Rate-limit relay hello per IP',
        ref: 'the rate limit',
        state: 'done',
      ),
      leadGoalJson(
        't1-g2',
        title: 'Toggle in app settings',
        ref: 'the toggle',
        state: 'active',
      ),
      leadGoalJson(
        't1-g3',
        title: 'Merge into development',
        ref: 'the merge',
        proofKind: 'merge',
      ),
      leadGoalJson(
        't1-g4',
        title: 'Update the relay README',
        ref: 'the README',
      ),
    ],
    needsYouIds: const ['ny1'],
    firstWords: 'add per-IP rate limiting to relay hello',
    asked: leadAt(10, 2),
  ),
  leadTaskJson(
    't2',
    title: 'Dark mode tokens',
    short: 'Dark mode',
    order: 2,
    n: 1,
    m: 3,
    goals: [
      leadGoalJson('t2-g1', state: 'done'),
      leadGoalJson('t2-g2', state: 'active'),
      leadGoalJson('t2-g3'),
    ],
    now: {'text': 'replacing colours…', 'at': leadAt(11, 1), 'by': 'worker'},
  ),
  leadTaskJson(
    't3',
    title: 'Flaky git-sync test',
    short: 'git-sync',
    order: 3,
    n: 0,
    m: 2,
    goals: [leadGoalJson('t3-g1', state: 'active'), leadGoalJson('t3-g2')],
    now: {'text': 'reading the test', 'at': leadAt(11, 0), 'by': 'worker'},
  ),
  leadTaskJson(
    't4',
    title: 'Search debounce',
    short: 'Search',
    state: 'queued',
    order: 4,
    m: 1,
    afterTaskIds: const ['t2'],
  ),
  leadTaskJson(
    't5',
    title: 'Review PR #371',
    short: 'PR #371',
    state: 'done',
    order: 5,
    n: 1,
    m: 1,
    goals: [leadGoalJson('t5-g1', state: 'done', proofKind: 'report')],
    doneSummary: '5 risks listed',
    lastActivityAt: leadAt(11, 2),
    finishedAt: leadAt(11, 2),
  ),
];

/// A `lead:state` model, the canvas story unless a list is given. Built
/// through the real parser so a fixture can never hold a shape the app would
/// not accept.
LeadStateModel leadStateFixture({
  List<Map<String, Object?>>? tasks,
  List<Map<String, Object?>>? approvals,
  List<Map<String, Object?>>? needsYou,
  List<Map<String, Object?>>? workers,
  List<Map<String, Object?>>? userMessages,
  Map<String, Object?>? lead,
  List<Map<String, Object?>>? decisions,
  List<Map<String, Object?>>? leadAnswers,
  Map<String, Object?>? todos,
  bool hasLead = true,
  bool storeUnreadable = false,
  bool storeWriteFailing = false,
  int? at,
  int? doneCount,
}) {
  final story = tasks == null;
  final taskList = tasks ?? leadStoryTasks();
  final json = <String, dynamic>{
    'projectId': 'p',
    'at': at ?? leadAt(11, 30),
    if (storeUnreadable) 'storeUnreadable': true,
    if (storeWriteFailing) 'storeWriteFailing': true,
    'lead': hasLead
        ? (lead ??
              {
                'sessionId': 's-lead',
                'tool': 'claude',
                'status': 'running',
                'concurrency': 3,
              })
        : null,
    'tasks': taskList,
    'approvals': approvals ?? (story ? [leadApprovalJson()] : const []),
    'needsYou':
        needsYou ??
        (story
            ? [leadNeedsYouJson(goalId: 't1-g3', approvalId: 'a1')]
            : const []),
    'workers': workers ?? const <Map<String, Object?>>[],
    'userMessages':
        userMessages ??
        [
          for (final t in taskList)
            if (t['state'] != 'draft')
              leadUserMessageJson(
                t['firstMessageId']! as String,
                taskId: t['id']! as String,
                preview: (t['firstWords'] as String?) ?? '',
                at: t['asked'] as int?,
              ),
        ],
    'quiet': false,
    'leadAnswers': leadAnswers ?? const <Map<String, Object?>>[],
    'decisions': decisions ?? const <Map<String, Object?>>[],
    'todos': todos ?? leadTodosJson(),
    'doneCount': ?doneCount,
  };
  return LeadStateModel.fromJson(json)!;
}

/// A `get_task` result for the story's first task: full goals with their proof
/// lines and two safeguards (one routine).
Map<String, Object?> leadDetailJson({String state = 'needs_you'}) => {
  'id': 't1',
  'title': 'Rate limit on relay hello',
  'short': 'Rate limit',
  'slug': 'rate-limit-on-relay-hello',
  'areas': const ['relay', 'app'],
  'state': state,
  'order': 1,
  'createdAt': leadAt(10, 2),
  'startedAt': leadAt(10, 5),
  'firstMessageId': 'm-t1',
  'firstWords': 'add per-IP rate limiting to relay hello',
  'goals': [
    {
      'id': 't1-g1',
      'title': 'Rate-limit relay hello per IP',
      'ref': 'the rate limit',
      'quote': 'add per-IP rate limiting to relay hello',
      'sourceMessageId': 'm-t1',
      'addedAt': leadAt(10, 2),
      'addedAfterStart': false,
      'dependsOn': const <String>[],
      'expects': 'the tests pass',
      'proof': {'kind': 'report'},
      'state': 'done',
      'doneAt': leadAt(11, 6),
      'proofLine': 'bun test passed at a41d7e0',
    },
    {
      'id': 't1-g2',
      'title': 'Toggle in app settings',
      'ref': 'the toggle',
      'quote': 'keep tests green',
      'sourceMessageId': 'm-t1',
      'addedAt': leadAt(10, 34),
      'addedAfterStart': true,
      'dependsOn': const <String>[],
      'expects': 'the tests pass',
      'proof': {'kind': 'report'},
      'state': 'active',
    },
    {
      'id': 't1-g3',
      'title': 'Merge into development',
      'ref': 'the merge',
      'quote': 'then merge into development',
      'sourceMessageId': 'm-t1',
      'addedAt': leadAt(10, 2),
      'addedAfterStart': false,
      'dependsOn': const ['t1-g2'],
      'proof': {'kind': 'merge'},
      'state': 'open',
    },
    {
      'id': 't1-g4',
      'title': 'Update the relay README',
      'ref': 'the README',
      'quote': 'update the relay README',
      'sourceMessageId': 'm-t1',
      'addedAt': leadAt(10, 34),
      'addedAfterStart': true,
      'dependsOn': const ['t1-g2'],
      'proof': {'kind': 'report'},
      'state': 'open',
    },
  ],
  'needsYouIds': const ['ny1'],
  'safeguards': [
    {
      'id': 'sg1',
      'at': leadAt(11, 8),
      'goalId': 't1-g2',
      'kind': 'floor',
      'routine': false,
      'command': 'git reset --hard',
      'description': 'saved a copy before a reset',
      'snapshotId': 'snap1',
    },
    {
      'id': 'sg2',
      'at': leadAt(11, 9),
      'kind': 'routine',
      'routine': true,
      'command': 'git status',
      'description': 'routine',
    },
  ],
};

/// A draft as a `lead:state` frame carries it: two goals (one the merge) and their
/// quotes.
Map<String, Object?> leadDraftJson({
  String id = 'd1',
  String title = 'Add a settings toggle',
  int order = 6,
  bool withBase = true,
  String? digest,
}) => {
  'id': id,
  'title': title,
  'short': 'Toggle',
  'digest': ?digest,
  'slug': 'add-a-settings-toggle',
  'areas': const ['app'],
  'state': 'draft',
  'order': order,
  'createdAt': leadAt(11, 40),
  'firstMessageId': 'm-$id',
  'firstWords': 'add a settings toggle and merge it',
  'goals': [
    {
      'id': '$id-g1',
      'title': 'Add the toggle',
      'ref': 'the toggle',
      'quote': 'add a settings toggle',
      'sourceMessageId': 'm-$id',
      'addedAt': leadAt(11, 40),
      'addedAfterStart': false,
      'dependsOn': const <String>[],
      'expects': 'the tests pass',
      'proof': {'kind': 'report'},
      'state': 'open',
    },
    {
      'id': '$id-g2',
      'title': 'Merge into development',
      'ref': 'the merge',
      'quote': 'and merge it',
      'sourceMessageId': 'm-$id',
      'addedAt': leadAt(11, 40),
      'addedAfterStart': false,
      'dependsOn': ['$id-g1'],
      'proof': {'kind': 'merge', 'into': 'development'},
      'state': 'open',
    },
  ],
  'safeguards': const <Map<String, Object?>>[],
  'needsYouIds': const <String>[],
  if (withBase)
    'base': {'branch': 'development', 'by': 'default', 'at': leadAt(11, 40)},
};

/// Overrides every Lead provider a widget reads, so a widget test needs no
/// project session. The request function records each action into [sentLog]
/// and answers with [reply], else an empty ok.
List<Override> leadTestOverrides({
  LeadStateModel? state,
  Map<String, LeadTaskDetailModel?>? details,
  List<Map<String, Object?>>? sentLog,
  LeadOutcome Function(Map<String, Object?> action)? reply,
  bool supported = true,
  // Holds every answer back until it completes, to see a request in flight.
  Future<void>? gate,
}) => [
  focusedLeadSupportedProvider.overrideWithValue(supported),
  focusedLeadStateProvider.overrideWithValue(supported ? state : null),
  focusedLeadTaskDetailProvider.overrideWith(
    (ref, taskId) => AsyncData(details?[taskId]),
  ),
  leadRequestFnProvider.overrideWithValue((action) async {
    sentLog?.add(action);
    await gate;
    return reply?.call(action) ?? const LeadOk({});
  }),
];

/// A decision as a `lead:state` frame carries it.
Map<String, Object?> leadDecisionJson(
  String id, {
  String text = 'Use the existing token set',
  String quote = 'keep the existing tokens',
  String scope = 'task',
  String? taskId = 't1',
  String state = 'live',
  String scopeBy = 'lead',
  String? why,
  String? replaces,
  String? replacedBy,
  int? at,
  int? endedAt,
  String? endedBy,
}) => {
  'id': id,
  'text': text,
  'quote': quote,
  'quoteClipped': false,
  'why': ?why,
  'scope': scope,
  'taskId': taskId,
  'scopeBy': scopeBy,
  'state': state,
  'replaces': ?replaces,
  'replacedBy': ?replacedBy,
  'at': at ?? leadAt(10, 30),
  'endedAt': ?endedAt,
  'endedBy': ?endedBy,
};

Map<String, Object?> leadTriageJson({
  String outcome = 'discussion',
  List<String> taskIds = const [],
  int? at,
  String? assumed,
  int? forwardedAt,
  int? notThisAt,
}) => {
  'outcome': outcome,
  'taskIds': taskIds,
  'at': at ?? leadAt(10, 3),
  'assumed': ?assumed,
  'forwardedAt': ?forwardedAt,
  'notThisAt': ?notThisAt,
};

/// The Lead's own question to the owner (`needsYou.ask`).
Map<String, Object?> leadAskJson({
  List<Map<String, Object?>>? questions,
  List<String> aboutMessageIds = const ['m-t1'],
  List<String>? answerMessageIds,
  String? withdrawnBy,
  int? itemIndex,
}) => {
  'questions':
      questions ??
      [
        {
          'id': 'q1',
          'text': 'Which branch should this land on?',
          'options': [
            {'id': 'a', 'label': 'development', 'recommended': true},
            {'id': 'b', 'label': 'main'},
          ],
        },
      ],
  'aboutMessageIds': aboutMessageIds,
  'answerMessageIds': ?answerMessageIds,
  'withdrawnBy': ?withdrawnBy,
  'itemIndex': ?itemIndex,
};

Map<String, Object?> leadPlainQuestionJson() => {
  'prompt': 'Should the toggle be on by default?',
  'options': [
    {
      'label': 'Yes, on by default',
      'detail': 'Most people want it',
      'answer': {
        'optionIds': ['on'],
      },
    },
    {
      'label': 'No, off by default',
      'answer': {'text': 'off by default'},
    },
  ],
  'recommended': 0,
};

Map<String, Object?> leadAnswerJson({
  String id = 'la1',
  String taskId = 't1',
  String summary = 'Chose off by default',
  String reason = 'You said keep it opt-in',
  Map<String, Object?>? basis,
  String agentQuestion = 'Should the toggle be on by default?',
  int? at,
}) => {
  'id': id,
  'taskId': taskId,
  'at': at ?? leadAt(11, 10),
  'summary': summary,
  'reason': reason,
  'basis': basis ?? {'kind': 'user_words', 'at': leadAt(10, 2)},
  'agentQuestion': agentQuestion,
};

Map<String, Object?> leadTodoItemJson(
  String id, {
  String? title,
  String? short,
  int position = 1,
  String source = 'user',
  List<String> afterTaskIds = const [],
  String? waitsOn,
  bool suggested = false,
  bool handPlaced = false,
  bool ready = true,
  String? why,
  String? needsOkReason,
  int? confirmedAt,
  String? orderNote,
  String? digest,
}) => {
  'id': id,
  'title': title ?? 'Item $id',
  'short': short ?? 'I$id',
  'position': suggested ? 0 : position,
  'source': source,
  'why': ?why,
  'afterTaskIds': afterTaskIds,
  'waitsOn': ?waitsOn,
  'confirmedAt': ?confirmedAt,
  if (needsOkReason != null) 'needsOk': {'reason': needsOkReason},
  'suggested': suggested,
  'handPlaced': handPlaced,
  'ready': ready,
  'orderNote': ?orderNote,
  'digest': ?digest,
};

Map<String, Object?> leadPlanHeaderJson(
  String id, {
  String status = 'waiting',
  List<String> itemTitles = const ['First item', 'Second item'],
  String sourceLabel = 'your messages',
  List<String> questionIds = const [],
  int answered = 0,
  int? at,
}) => {
  'id': id,
  'at': at ?? leadAt(10, 20),
  'status': status,
  'sourceLabel': sourceLabel,
  'itemCount': itemTitles.length,
  'itemTitles': itemTitles,
  'questionIds': questionIds,
  'answered': answered,
};

Map<String, Object?> leadChangeLineJson(
  String kind,
  String taskId, {
  String title = 'One',
  String? why,
}) => {
  'kind': kind,
  'title': title,
  'why': ?why,
  'actor': 'bridge',
  'taskId': taskId,
};

Map<String, Object?> leadChangeSetJson(
  String id, {
  String? finishedTaskId,
  String? nextUpTaskId,
  String nextUp = 'none',
  List<Map<String, Object?>> changes = const [],
  int? at,
}) => {
  'id': id,
  'at': at ?? leadAt(11, 12),
  'finishedTaskId': ?finishedTaskId,
  'nextUpTaskId': ?nextUpTaskId,
  'nextUp': nextUp,
  'changes': changes,
};

/// The to-do list block of a `lead:state` frame; empty by default.
Map<String, Object?> leadTodosJson({
  bool keepGoing = false,
  bool keepGoingWaits = false,
  List<Map<String, Object?>> items = const [],
  List<Map<String, Object?>> plans = const [],
  List<Map<String, Object?>> leftOut = const [],
  List<Map<String, Object?>> changeSets = const [],
  List<Map<String, Object?>> dropped = const [],
  int? droppedCount,
  String? nextReadyId,
}) => {
  'keepGoing': keepGoing,
  'keepGoingWaits': keepGoingWaits,
  'items': items,
  'plans': plans,
  'leftOut': leftOut,
  'changeSets': changeSets,
  'dropped': dropped,
  'droppedCount': droppedCount ?? dropped.length,
  'nextReadyId': ?nextReadyId,
};

Map<String, Object?> leadWakeJson({int? dueAt, String note = 'check the deploy'}) => {
  'dueAt': dueAt ?? leadAt(14, 0),
  'note': note,
};

/// A `get_plan` result: two items, the second waiting on the first.
Map<String, Object?> leadPlanJson({
  String id = 'p1',
  String status = 'waiting',
}) => {
  'id': id,
  'at': leadAt(10, 20),
  'status': status,
  'source': {
    'kind': 'chat',
    'userMessageIds': ['m-t1'],
  },
  'intro': 'Two steps, in this order.',
  'items': [
    {
      'title': 'First item',
      'short': 'First',
      'why': 'You asked for it first',
      'orderNote': '',
      'after': <int>[],
      'goals': [
        {
          'title': 'Do the first thing',
          'quote': 'do the first thing',
          'userMessageId': 'm-t1',
          'expects': 'the tests pass',
          'proof': {'kind': 'report'},
        },
      ],
      'landsOn': {
        'base': {
          'branch': 'development',
          'quote': 'into development',
          'userMessageId': 'm-t1',
        },
      },
      'decisionIds': ['d1'],
    },
    {
      'title': 'Second item',
      'short': 'Second',
      'orderNote': 'after the first',
      'after': [1],
      'goals': [
        {
          'title': 'Do the second thing',
          'quote': 'then the second',
          'proof': {'kind': 'report'},
        },
      ],
      'landsOn': {
        'newBranch': {'name': 'feat/second', 'from': 'development'},
      },
    },
  ],
  'leftOut': [
    {'text': 'Rewrite the docs', 'why': 'not asked for'},
  ],
  'questionIds': <String>[],
};

/// One row of a `list_done` page.
Map<String, Object?> leadDoneRecordJson(
  String id, {
  String? title,
  String? summary,
  String state = 'done',
  int? finishedAt,
  int? closedAt,
  String? closedBy = 'user',
  int n = 3,
  int m = 3,
  List<String> branches = const ['fix/login-timeout'],
  List<String> mergedInto = const [],
  String? pr,
  bool noBranch = false,
  bool answer = false,
  int copiesKept = 0,
}) => {
  'id': id,
  'title': title ?? 'Task $id',
  'summary': ?summary,
  'state': state,
  'finishedAt': finishedAt ?? leadAt(9, 12),
  'closedAt': closedAt ?? leadAt(10, 42),
  'closedBy': ?closedBy,
  'n': n,
  'm': m,
  'branches': branches,
  if (copiesKept > 0) 'copiesKept': copiesKept,
  'mergedInto': mergedInto,
  'pr': ?pr,
  if (noBranch) 'noBranch': true,
  if (answer) 'answer': true,
};

/// The `lead` object of a state frame, with the slot count the bridge sends.
Map<String, Object?> leadRunJson({
  String status = 'running',
  int concurrency = 3,
  int slotsUsed = 0,
}) => {
  'sessionId': 's-lead',
  'tool': 'claude',
  'status': status,
  'concurrency': concurrency,
  'slotsUsed': slotsUsed,
};

/// A multi-question `ask` (three questions, each with a recommended option).
Map<String, Object?> leadMultiQuestionAskJson() => leadAskJson(
  questions: [
    for (final (i, text) in [
      'Which branch should this land on?',
      'Should the migration run on deploy?',
      'Keep the old endpoint?',
    ].indexed)
      {
        'id': 'q${i + 1}',
        'text': text,
        'options': [
          {'id': 'a', 'label': 'Yes', 'recommended': true},
          {'id': 'b', 'label': 'No'},
        ],
      },
  ],
);

/// A lead state a test swaps while the widgets or providers under it watch.
class LeadTestFrame extends Notifier<LeadStateModel?> {
  LeadTestFrame([this._first]);
  final LeadStateModel? _first;
  @override
  LeadStateModel? build() => _first;
  void set(LeadStateModel? s) => state = s;
}

/// The bridge's answer to the `list_done` [action] over [record], which is
/// newest first.
LeadOk leadDonePageReply(
  List<Map<String, Object?>> record,
  Map<String, Object?> action,
) => LeadOk({
  'total': record.length,
  'rows': [
    ...record.skip(action['offset']! as int).take(action['limit']! as int),
  ],
});

/// A project with every Tasks-tab group: two tasks needing the user (one with
/// a lead question), one working, a queued task on full slots, a queued task
/// behind a dependency, a paused task waiting on a task, a paused task with a
/// declared reason, and a done one. Task ids are t-need1, t-need2, t-work,
/// t-slot, t-dep, t-pwait, t-pdecl, t-done.
LeadStateModel leadTasksViewFixture({Map<String, Object?>? lead}) =>
    leadStateFixture(
      lead: lead ?? leadRunJson(slotsUsed: 3),
      tasks: [
        leadTaskJson('t-need1', state: 'needs_you', order: 1, needsYouIds: ['ny1']),
        leadTaskJson('t-need2', state: 'needs_you', order: 2, needsYouIds: ['ny2']),
        leadTaskJson('t-work', order: 3),
        leadTaskJson('t-slot', state: 'queued', order: 4),
        leadTaskJson('t-dep', state: 'queued', order: 5, afterTaskIds: ['t-work']),
        leadTaskJson(
          't-pwait',
          state: 'paused',
          order: 6,
          waitingOn: 'the API',
          waitingOnTaskId: 't-work',
        ),
        leadTaskJson('t-pdecl', state: 'paused', order: 7, waitingOn: 'a design call'),
        leadTaskJson('t-done', state: 'done', order: 8, finishedAt: leadAt(11, 0)),
      ],
      approvals: const [],
      needsYou: [
        leadNeedsYouJson(id: 'ny1', taskId: 't-need1', kind: 'worker_question'),
        leadNeedsYouJson(
          id: 'ny2',
          taskId: null,
          kind: 'lead_question',
          ask: leadMultiQuestionAskJson(),
        ),
      ],
      workers: [leadWorkerJson(sessionId: 'w-work', taskId: 't-work')],
    );
