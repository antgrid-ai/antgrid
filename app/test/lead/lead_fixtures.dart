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
  'plan': {'steps': <Map<String, dynamic>>[]},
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
};
