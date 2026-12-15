import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

/// Wire fixtures shared by the Lead service and provider tests.
Map<String, dynamic> leadGoalSummary(String id) => {
  'id': id,
  'title': 'Goal $id',
  'ref': 'g$id',
  'state': 'open',
  'proofKind': 'commands',
  'fresh': false,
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
  'proof': {
    'kind': 'commands',
    'commands': ['bun test'],
  },
  'state': 'open',
  'evidence': <Map<String, dynamic>>[],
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
  'allowedCommands': <Map<String, dynamic>>[],
  'approvedCommands': <Map<String, dynamic>>[],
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
  'backlog': leadBacklogJson(),
  'landings': <Map<String, dynamic>>[],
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
  String proofKind = 'commands',
  bool fresh = false,
}) => {
  'id': id,
  'title': title ?? 'Goal $id',
  'ref': ref.isEmpty ? 'goal $id' : ref,
  'state': state,
  'proofKind': proofKind,
  'fresh': fresh,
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
  bool research = false,
  String? landingId,
  String? publishes,
  Map<String, Object?>? wake,
  List<String> needsYouIds = const [],
  int asked = 0,
  String? firstMessageId,
  String firstWords = 'do the thing',
  int safeguardCount = 0,
  int routineCount = 0,
  Map<String, Object?>? integration,
  bool unmerged = false,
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
  if (unmerged) 'unmerged': true,
  'questionWithLead': ?questionWithLead,
  if (research) 'research': true,
  'landingId': ?landingId,
  'publishes': ?publishes,
  'wake': ?wake,
  'busy': false,
  'integration': ?integration,
  'needsYouIds': needsYouIds,
  'safeguardCount': safeguardCount,
  'routineCount': routineCount,
  'reportOnly': false,
};

Map<String, Object?> leadApprovalJson({
  String id = 'a1',
  String taskId = 't1',
  String? goalId = 't1-g3',
  String question = 'Run a database migration?',
  String command = 'bun run --filter antgrid-relay migrate',
  String? touches = 'touches your local dev database',
  String? blocksText,
  bool commandExact = true,
  bool hard = false,
  String? risk,
  String state = 'open',
  int? createdAt,
}) => {
  'id': id,
  'taskId': taskId,
  'goalId': ?goalId,
  'kind': 'worker_prompt',
  'command': command,
  'commandExact': commandExact,
  'hard': hard,
  'risk': ?risk,
  'question': question,
  'touches': ?touches,
  'blocksText': ?blocksText,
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
  List<String> goalIds = const [],
  String tool = 'claude',
  String? branch = 'lead/rate-limit',
  bool running = true,
  bool inControl = false,
  String? inControlVia,
}) => {
  'sessionId': sessionId,
  'taskId': taskId,
  'goalIds': goalIds,
  'tool': tool,
  'branch': ?branch,
  'checkoutKind': 'worktree',
  'running': running,
  'wantRunning': running,
  'inControl': inControl,
  'inControlVia': ?inControlVia,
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
  Map<String, Object?>? backlog,
  List<Map<String, Object?>>? landings,
  bool hasLead = true,
  bool storeUnreadable = false,
  bool storeWriteFailing = false,
  int? at,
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
    'backlog': backlog ?? leadBacklogJson(),
    'landings': landings ?? const <Map<String, Object?>>[],
  };
  return LeadStateModel.fromJson(json)!;
}

Map<String, Object?> _leadEvidenceJson(
  String id, {
  required String goalId,
  String kind = 'proof',
  String command = 'bun test',
  int exitCode = 0,
  String summary = '12 pass',
}) => {
  'id': id,
  'taskId': 't1',
  'goalId': goalId,
  'kind': kind,
  'sha': 'a41d7e0c9b2f3a4d5e6f708192a3b4c5d6e7f801',
  'cleanTree': true,
  'command': command,
  'exitCode': exitCode,
  'shell': 'bash',
  'summary': summary,
  'startedAt': leadAt(11, 5),
  'finishedAt': leadAt(11, 6),
};

/// A `get_task` result for the story's first task: full goals with their proof
/// lines, evidence, a final check and two safeguards (one routine).
Map<String, Object?> leadDetailJson({
  String state = 'needs_you',
  bool withFinalCheck = true,
}) => {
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
      'proof': {
        'kind': 'commands',
        'commands': const ['bun test'],
      },
      'state': 'done',
      'doneAt': leadAt(11, 6),
      'proofLine': 'bun test passed at a41d7e0',
      'evidence': [
        {'evidenceId': 'e1'},
      ],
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
      'proof': {
        'kind': 'commands',
        'commands': const ['bun test'],
      },
      'state': 'active',
      'evidence': const <Map<String, Object?>>[],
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
      'evidence': const <Map<String, Object?>>[],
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
      'evidence': const <Map<String, Object?>>[],
    },
  ],
  'allowedCommands': [
    {'command': 'bun test', 'sourceMessageId': 'm-t1', 'at': leadAt(10, 2)},
  ],
  'approvedCommands': const <Map<String, Object?>>[],
  'needsYouIds': const ['ny1'],
  if (withFinalCheck)
    'finalCheck': [
      {'evidenceId': 'e2'},
    ],
  'safeguards': [
    {
      'id': 'sg1',
      'at': leadAt(11, 8),
      'goalId': 't1-g2',
      'kind': 'floor',
      'routine': false,
      'command': 'git reset --hard',
      'description': 'held a command you haven\'t allowed and asked you',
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
  'evidence': [
    _leadEvidenceJson('e1', goalId: 't1-g1'),
    if (withFinalCheck)
      _leadEvidenceJson(
        'e2',
        goalId: 't1-g3',
        kind: 'final_check',
        summary: 'tests pass',
      ),
  ],
};

/// A draft as a `lead:state` frame carries it: two goals (one the merge), their
/// quotes and one allowed command.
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
      'proof': {
        'kind': 'commands',
        'commands': const ['bun test'],
      },
      'state': 'open',
      'evidence': const <Map<String, Object?>>[],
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
      'proof': {'kind': 'merge'},
      'state': 'open',
      'evidence': const <Map<String, Object?>>[],
    },
  ],
  'allowedCommands': [
    {'command': 'bun test', 'sourceMessageId': 'm-$id', 'at': leadAt(11, 40)},
  ],
  'approvedCommands': const <Map<String, Object?>>[],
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
  LeadBaseGit? baseGit,
  VoidCallback? push,
}) => [
  focusedLeadSupportedProvider.overrideWithValue(supported),
  focusedProjectGitProvider.overrideWith((ref) => Stream.value(baseGit)),
  focusedProjectPushProvider.overrideWithValue(push),
  focusedLeadStateProvider.overrideWithValue(supported ? state : null),
  focusedLeadTaskDetailProvider.overrideWith(
    (ref, taskId) => AsyncData(details?[taskId]),
  ),
  leadRequestFnProvider.overrideWithValue((action) async {
    sentLog?.add(action);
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

Map<String, Object?> leadBacklogItemJson(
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

/// The backlog block of a `lead:state` frame; empty by default.
Map<String, Object?> leadBacklogJson({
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

Map<String, Object?> leadLandingJson(
  String id, {
  String branch = 'feat/settings',
  String from = 'development',
  String state = 'open',
  String? remote = 'origin',
  List<String> taskIds = const [],
  int landedCount = 0,
  int? readyAt,
  Map<String, Object?>? publish,
}) => {
  'id': id,
  'branch': branch,
  'from': from,
  'state': state,
  'remote': remote,
  'taskIds': taskIds,
  'landedCount': landedCount,
  'readyAt': ?readyAt,
  'publish': ?publish,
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
          'proof': {
            'kind': 'commands',
            'commands': ['bun test'],
          },
        },
      ],
      'commands': ['bun test'],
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
      'commands': <String>[],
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
