import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

// Hand-mirrors the Lead wire shapes in `bridge/src/lead/contracts.ts`;
// `lead_state_mirror_gate_test.dart` fails when a bridge key is not read here.
//
// Every `fromJson` reads each wire key as a literal `json['key']` inside one
// block body, because that gate scrapes the text. A model that fails to parse
// returns null, and a list drops its unparseable items instead of the frame, so
// one damaged row never blanks the Lead.

int? _int(Object? v) => v is num ? v.toInt() : null;
String? _str(Object? v) => v is String ? v : null;
bool _bool(Object? v) => v is bool ? v : false;

List<String> _strings(Object? raw) => [
  if (raw is List)
    for (final s in raw)
      if (s is String) s,
];

List<T> _list<T>(Object? raw, T? Function(Map<String, dynamic>) parse) {
  if (raw is! List) return const [];
  return [
    for (final item in raw)
      if (item is Map<String, dynamic>)
        if (parse(item) case final T parsed) parsed,
  ];
}

enum LeadTaskState {
  draft('draft'),
  queued('queued'),
  working('working'),
  needsYou('needs_you'),
  inControl('in_control'),
  paused('paused'),
  done('done'),
  cancelled('cancelled'),
  unknown('unknown');

  const LeadTaskState(this.wire);
  final String wire;

  static LeadTaskState fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

/// How freely the Lead's workers may run commands.
enum LeadWorkerMode {
  auto('auto'),
  standard('default'),
  full('full');

  const LeadWorkerMode(this.wire);
  final String wire;

  static LeadWorkerMode? fromWire(Object? s) =>
      values.firstWhereOrNull((v) => v.wire == s);
}

/// How long a finished task waits before the bridge marks it done by itself.
enum LeadCleanupAfter {
  oneDay(1),
  threeDays(3),
  fiveDays(5),
  sevenDays(7),
  never(null);

  const LeadCleanupAfter(this.days);

  /// The wire value; null is the user's "never".
  final int? days;

  /// What a bridge that sends `markDoneAfterDays` offers.
  static const options = [oneDay, threeDays, fiveDays, never];

  /// What an older bridge offers: it refuses 5.
  static const legacyOptions = [oneDay, threeDays, sevenDays, never];

  /// Null for a period this app does not know, so the picker hides rather
  /// than guesses.
  static LeadCleanupAfter? fromWire(Object? days) => days == null
      ? never
      : values.firstWhereOrNull((v) => v.days == days);
}

enum LeadRunStatus {
  starting('starting'),
  running('running'),
  paused('paused'),
  stopped('stopped'),
  closed('closed'),
  unknown('unknown');

  const LeadRunStatus(this.wire);
  final String wire;

  static LeadRunStatus fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadGoalState {
  open('open'),
  active('active'),
  done('done'),
  dropped('dropped'),
  unknown('unknown');

  const LeadGoalState(this.wire);
  final String wire;

  static LeadGoalState fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

/// Who lets the agent go on after a goal it stops at.
enum LeadStopKind {
  /// The Lead reads the report.
  check,

  /// The user agrees.
  user;

  /// The stop a goal still holds; null when it has none, when it was passed,
  /// or when a newer bridge sent a kind this app cannot name.
  static LeadStopKind? unpassed(Object? stop) {
    if (stop is! Map || stop['passed'] == true || stop['passedAt'] != null) {
      return null;
    }
    return values.asNameMap()[stop['kind']];
  }
}

enum LeadProofKind {
  merge('merge'),
  report('report'),
  pullRequest('pull_request'),
  unknown('unknown');

  const LeadProofKind(this.wire);
  final String wire;

  static LeadProofKind fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadApprovalKind {
  workerPrompt('worker_prompt'),
  hardLine('hard_line'),
  leadPrompt('lead_prompt'),
  unknown('unknown');

  const LeadApprovalKind(this.wire);
  final String wire;

  static LeadApprovalKind fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadApprovalState {
  open('open'),
  approvedOnce('approved_once'),
  denied('denied'),
  withdrawn('withdrawn'),
  unknown('unknown');

  const LeadApprovalState(this.wire);
  final String wire;

  static LeadApprovalState fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadNeedsYouKind {
  approval('approval'),
  workerExited('worker_exited'),
  noProof('no_proof'),
  leadStopped('lead_stopped'),
  cancelConfirm('cancel_confirm'),
  cleanupHeld('cleanup_held'),
  workerQuestion('worker_question'),
  workerFailed('worker_failed'),
  leadQuestion('lead_question'),
  leadUnavailable('lead_unavailable'),
  unknown('unknown');

  const LeadNeedsYouKind(this.wire);
  final String wire;

  static LeadNeedsYouKind fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadQuestionKind {
  text('text'),
  singleSelect('single_select'),
  multiSelect('multi_select'),
  unknown('unknown');

  const LeadQuestionKind(this.wire);
  final String wire;

  static LeadQuestionKind fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadWaitsOn {
  lead('lead'),
  user('user');

  const LeadWaitsOn(this.wire);
  final String wire;

  /// An absent or unreadable value means the user, so a card is never hidden by
  /// a value this app cannot read.
  static LeadWaitsOn fromWire(String? s) =>
      values.firstWhere((v) => v.wire == s, orElse: () => user);
}

enum LeadAnsweredBy {
  user('user'),
  lead('lead'),
  session('session'),
  unknown('unknown');

  const LeadAnsweredBy(this.wire);
  final String wire;

  static LeadAnsweredBy fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadHandedReason {
  leadPassed('lead_passed'),
  userOpened('user_opened'),
  forwarded('forwarded'),
  leadUnavailable('lead_unavailable'),
  secret('secret'),
  sensitive('sensitive'),
  flagged('flagged'),
  taskHeld('task_held'),
  userInControl('user_in_control'),
  unknown('unknown');

  const LeadHandedReason(this.wire);
  final String wire;

  static LeadHandedReason fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadAnswerBasisKind {
  userWords('user_words'),
  goal('goal'),
  decision('decision'),
  yourCall('your_call'),
  unknown('unknown');

  const LeadAnswerBasisKind(this.wire);
  final String wire;

  static LeadAnswerBasisKind fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadTriageOutcome {
  discussion('discussion'),
  followUp('follow_up'),
  newGoal('new_goal'),
  newAsk('new_ask'),
  unclear('unclear'),
  unknown('unknown');

  const LeadTriageOutcome(this.wire);
  final String wire;

  static LeadTriageOutcome fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadDecisionState {
  live('live'),
  replaced('replaced'),
  undone('undone'),
  dropped('dropped'),
  unknown('unknown');

  const LeadDecisionState(this.wire);
  final String wire;

  static LeadDecisionState fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadDecisionScope {
  task('task'),
  project('project'),
  lead('lead'),
  unknown('unknown');

  const LeadDecisionScope(this.wire);
  final String wire;

  static LeadDecisionScope fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

/// The notices a project can mute. Approvals, questions, needs-you rows and a
/// stopped Lead have no value here because the bridge never mutes them.
enum LeadQuietPushKind {
  done('done'),
  workerExited('worker_exited');

  const LeadQuietPushKind(this.wire);
  final String wire;

  static LeadQuietPushKind? fromWire(Object? s) {
    for (final v in values) {
      if (v.wire == s) return v;
    }
    return null;
  }
}

/// Where a to-do plan was read from.
enum LeadPlanSourceKind {
  file('file'),
  chat('chat'),
  tracker('tracker'),
  unknown('unknown');

  const LeadPlanSourceKind(this.wire);
  final String wire;

  static LeadPlanSourceKind fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadTodosSource {
  user('user'),
  agent('agent'),
  lead('lead'),
  unknown('unknown');

  const LeadTodosSource(this.wire);
  final String wire;

  static LeadTodosSource fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadChangeKind {
  added('added'),
  confirmed('confirmed'),
  moved('moved'),
  depAdded('dep_added'),
  depRemoved('dep_removed'),
  reworded('reworded'),
  scopeProposed('scope_proposed'),
  splitProposed('split_proposed'),
  mergeProposed('merge_proposed'),
  dropProposed('drop_proposed'),
  suggested('suggested'),
  suggestionAdded('suggestion_added'),
  suggestionDismissed('suggestion_dismissed'),
  dropped('dropped'),
  ok('ok'),
  started('started'),
  ready('ready'),
  depGone('dep_gone'),
  unknown('unknown');

  const LeadChangeKind(this.wire);
  final String wire;

  static LeadChangeKind fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadPlanStatus {
  waiting('waiting'),
  confirmed('confirmed'),
  replaced('replaced'),
  unknown('unknown');

  const LeadPlanStatus(this.wire);
  final String wire;

  static LeadPlanStatus fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadNextUp {
  offered('offered'),
  started('started'),
  declined('declined'),
  none('none'),
  unknown('unknown');

  const LeadNextUp(this.wire);
  final String wire;

  static LeadNextUp fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadMessageVia {
  chat('chat'),
  addToTask('add_to_task'),
  hint('hint'),
  addGoal('add_goal'),
  answer('answer'),
  leadAnswer('lead_answer'),
  unknown('unknown');

  const LeadMessageVia(this.wire);
  final String wire;

  static LeadMessageVia fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

Set<LeadQuietPushKind> _quietPushes(Object? raw) => {
  if (raw is List)
    for (final k in raw)
      if (LeadQuietPushKind.fromWire(k) case final LeadQuietPushKind kind) kind,
};

@immutable
class LeadRunModel {
  const LeadRunModel({
    required this.sessionId,
    required this.tool,
    required this.status,
    required this.concurrency,
    this.slotsUsed = 0,
    this.since,
    this.workerMode,
    this.cleanupAfter,
    this.cleanupOptions = LeadCleanupAfter.legacyOptions,
    this.quietPushes = const {},
    this.freshFrom,
    this.freshAt,
    this.compacting = false,
  });

  final String sessionId;
  final String tool;
  final LeadRunStatus status;
  final int concurrency;

  /// Slots taken now, as the bridge counts them; never derived from tasks here.
  final int slotsUsed;
  final int? since;

  /// Null when the bridge sent nothing or a value this app does not know, so
  /// the picker hides rather than guesses.
  final LeadWorkerMode? workerMode;

  /// Null only for a value this app does not know, which hides the picker.
  final LeadCleanupAfter? cleanupAfter;

  /// The periods this bridge accepts, in menu order.
  final List<LeadCleanupAfter> cleanupOptions;

  /// Notices the user muted for this project; empty when none or when an older
  /// bridge sent none.
  final Set<LeadQuietPushKind> quietPushes;

  /// The Lead chat a fresh start replaced; null for one opened or switched.
  final String? freshFrom;

  /// When the conversation this chat carries was started fresh; null when it
  /// never was. It outlives a tool switch, unlike [freshFrom].
  final int? freshAt;

  /// The user's compaction is running; lines wait until it ends.
  final bool compacting;

  /// Whether the user still wants [kind] as a notification.
  bool notifies(LeadQuietPushKind kind) => !quietPushes.contains(kind);

  static LeadRunModel? fromJson(Map<String, dynamic> json) {
    final sessionId = json['sessionId'];
    final tool = json['tool'];
    final status = json['status'];
    final concurrency = json['concurrency'];
    if (sessionId is! String ||
        tool is! String ||
        tool.isEmpty ||
        status is! String ||
        concurrency is! num) {
      return null;
    }
    return LeadRunModel(
      sessionId: sessionId,
      tool: tool,
      status: LeadRunStatus.fromWire(status),
      concurrency: concurrency.toInt().clamp(1, 5),
      slotsUsed: (_int(json['slotsUsed']) ?? 0).clamp(0, 5),
      since: _int(json['since']),
      workerMode: LeadWorkerMode.fromWire(json['workerMode']),
      // Presence decides: null is the user's "never", so a missing key is not
      // the same as a null one.
      cleanupAfter: json.containsKey('markDoneAfterDays')
          ? LeadCleanupAfter.fromWire(json['markDoneAfterDays'])
          : json.containsKey('cleanupAfterDays')
          ? LeadCleanupAfter.fromWire(json['cleanupAfterDays'])
          : null,
      cleanupOptions: json.containsKey('markDoneAfterDays')
          ? LeadCleanupAfter.options
          : LeadCleanupAfter.legacyOptions,
      quietPushes: _quietPushes(json['quietPushes']),
      freshFrom: json['freshFrom'] is String ? json['freshFrom'] as String : null,
      freshAt: _int(json['freshAt']),
      compacting: json['compacting'] == true,
    );
  }
}

/// What a task is doing right now. [by] is `worker` (the agent's own words) or
/// `bridge`.
@immutable
class LeadNowModel {
  const LeadNowModel({required this.text, required this.at, required this.by});

  final String text;
  final int at;
  final String by;

  static LeadNowModel? fromJson(Map<String, dynamic> json) {
    final text = json['text'];
    final at = _int(json['at']);
    final by = json['by'];
    if (text is! String || at == null || by is! String) return null;
    return LeadNowModel(text: text, at: at, by: by);
  }
}

@immutable
class LeadHoldModel {
  const LeadHoldModel({required this.kind, required this.since});

  final String kind;
  final int since;

  static LeadHoldModel? fromJson(Map<String, dynamic> json) {
    final kind = json['kind'];
    final since = _int(json['since']);
    if (kind is! String || since == null) return null;
    return LeadHoldModel(kind: kind, since: since);
  }
}

/// Where the move of a user's own session to the Lead stands.
enum LeadHandOverStep {
  planned('planned'),
  waiting('waiting'),
  restarting('restarting'),
  running('running'),
  released('released'),
  unknown('unknown');

  const LeadHandOverStep(this.wire);
  final String wire;

  static LeadHandOverStep fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

/// A task that continues one of the user's own sessions.
@immutable
class LeadHandOverModel {
  const LeadHandOverModel({
    required this.sessionId,
    required this.name,
    this.tool = '',
    required this.step,
    this.since = 0,
    this.now = false,
    this.failed,
    this.takenBack = false,
  });

  final String sessionId;
  final String name;
  final String tool;
  final LeadHandOverStep step;

  /// When [step] was entered.
  final int since;

  /// The user chose not to wait for the open turn.
  final bool now;

  /// Why the last try did not work; the message is the bridge's and is never
  /// shown, [code] maps to the app's own words.
  final ({String code, String message})? failed;
  final bool takenBack;

  /// The Lead does not have the session yet and the user has something to see
  /// or do about it.
  bool get pending => switch (step) {
    LeadHandOverStep.waiting || LeadHandOverStep.restarting => true,
    LeadHandOverStep.planned => failed != null,
    _ => false,
  };

  static LeadHandOverModel? fromJson(Map<String, dynamic> json) {
    final sessionId = json['sessionId'];
    final name = json['name'];
    final step = json['step'];
    if (sessionId is! String || name is! String || step is! String) return null;
    final failed = json['failed'];
    final code = failed is Map ? _str(failed['code']) : null;
    return LeadHandOverModel(
      sessionId: sessionId,
      name: name,
      tool: _str(json['tool']) ?? '',
      step: LeadHandOverStep.fromWire(step),
      since: _int(json['since']) ?? 0,
      now: _bool(json['now']),
      failed: code == null
          ? null
          : (code: code, message: _str((failed as Map)['message']) ?? ''),
      takenBack: _bool(json['takenBack']),
    );
  }

  static LeadHandOverModel? parse(Object? raw) =>
      raw is Map<String, dynamic> ? fromJson(raw) : null;
}

/// A link back to the issue a to-do came from. The bridge accepts only https
/// without credentials; opening it still goes through the disclosed link path.
@immutable
class LeadTodoLink {
  const LeadTodoLink({required this.url, this.label});

  final String url;
  final String? label;

  static LeadTodoLink? parse(Object? raw) {
    if (raw is! Map) return null;
    final url = raw['url'];
    if (url is! String || url.isEmpty) return null;
    return LeadTodoLink(url: url, label: _str(raw['label']));
  }

  @override
  bool operator ==(Object other) =>
      other is LeadTodoLink && other.url == url && other.label == label;

  @override
  int get hashCode => Object.hash(url, label);
}

/// A file the bridge kept as proof for a goal. The bytes are fetched by [id];
/// [cited] is only the path as the worker's report wrote it.
@immutable
class LeadEvidenceModel {
  const LeadEvidenceModel({
    required this.id,
    required this.name,
    this.cited = '',
    this.bytes = 0,
    this.mediaType = '',
    this.at = 0,
  });

  final String id;
  final String name;
  final String cited;
  final int bytes;
  final String mediaType;
  final int at;

  static LeadEvidenceModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    if (id is! String || name is! String) return null;
    return LeadEvidenceModel(
      id: id,
      name: name,
      cited: _str(json['cited']) ?? '',
      bytes: _int(json['bytes']) ?? 0,
      mediaType: _str(json['mediaType']) ?? '',
      at: _int(json['at']) ?? 0,
    );
  }
}

/// One goal, in either wire shape: the summary a started task carries in a
/// `lead:state` frame (`proofKind`, `expects`) or the full goal of a draft and
/// of a `get_task` result (`proof`, quote, citation, and so on).
@immutable
class LeadGoalModel {
  const LeadGoalModel({
    required this.id,
    required this.title,
    required this.ref,
    required this.state,
    required this.proofKind,
    this.expects,
    this.into,
    this.quote,
    this.sourceMessageId,
    this.addedAt,
    this.addedAfterStart = false,
    this.dependsOn = const [],
    this.doneAt,
    this.proofLine,
    this.citation,
    this.waived = false,
    this.reopenedAt,
    this.replacedBy,
    this.replaces,
    this.assumed,
    this.changedBecause,
    this.stop,
    this.needsEvidence = false,
    this.fromIssue = false,
    this.evidence = const [],
    int? evidenceCount,
  }) : _evidenceCount = evidenceCount;

  final String id;
  final String title;
  final String ref;
  final LeadGoalState state;
  final LeadProofKind proofKind;

  /// The confirmation the worker's report must carry for this goal.
  final String? expects;

  /// The branch a merge or pull request goal targets, when the goal names one.
  final String? into;
  final String? quote;
  final String? sourceMessageId;
  final int? addedAt;
  final bool addedAfterStart;
  final List<String> dependsOn;
  final int? doneAt;
  final String? proofLine;
  final String? citation;
  final bool waived;
  final int? reopenedAt;
  final String? replacedBy;
  final String? replaces;

  /// How the Lead read an unclear ask; display only.
  final String? assumed;

  /// Why the Lead itself added, changed or dropped this goal; display only.
  final String? changedBecause;

  final LeadStopKind? stop;

  /// The user's words ask for a file that shows this goal is done.
  final bool needsEvidence;

  /// The quote is a linked issue's text, not the user's own words.
  final bool fromIssue;

  /// The kept files; filled by `get_task`, empty in a state frame.
  final List<LeadEvidenceModel> evidence;
  final int? _evidenceCount;

  /// How many files are kept, from the frame's count or the fetched list.
  int get evidenceCount =>
      evidence.length > (_evidenceCount ?? 0)
      ? evidence.length
      : (_evidenceCount ?? 0);

  bool get isMerge => proofKind == LeadProofKind.merge;

  static LeadGoalModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final state = json['state'];
    if (id is! String || title is! String || state is! String) return null;
    final proof = json['proof'];
    final String? kind;
    if (proof is Map) {
      kind = _str(proof['kind']);
    } else {
      kind = _str(json['proofKind']);
    }
    if (kind == null) return null;
    return LeadGoalModel(
      id: id,
      title: title,
      ref: _str(json['ref']) ?? title,
      state: LeadGoalState.fromWire(state),
      proofKind: LeadProofKind.fromWire(kind),
      expects: _str(json['expects']),
      into: proof is Map ? _str(proof['into']) : _str(json['into']),
      quote: _str(json['quote']),
      sourceMessageId: _str(json['sourceMessageId']),
      addedAt: _int(json['addedAt']),
      addedAfterStart: _bool(json['addedAfterStart']),
      dependsOn: _strings(json['dependsOn']),
      doneAt: _int(json['doneAt']),
      proofLine: _str(json['proofLine']),
      citation: _str(json['citation']),
      waived: _bool(json['waived']),
      reopenedAt: _int(json['reopenedAt']),
      replacedBy: _str(json['replacedBy']),
      replaces: _str(json['replaces']),
      assumed: _str(json['assumed']),
      changedBecause: _str(json['changedBecause']),
      stop: LeadStopKind.unpassed(json['stop']),
      needsEvidence: _bool(json['needsEvidence']),
      fromIssue: _bool(json['fromIssue']),
      evidence: _list(json['evidence'], LeadEvidenceModel.fromJson),
      evidenceCount: _int(json['evidenceCount']),
    );
  }
}

/// The stop to show after [goal], or null when it holds back no later work.
LeadStopKind? leadStopAfter(List<LeadGoalModel> goals, LeadGoalModel goal) {
  if (goal.stop == null || goal.state == LeadGoalState.dropped) return null;
  final unfinishedFollows = goals
      .skipWhile((g) => g.id != goal.id)
      .skip(1)
      .any(
        (g) =>
            g.state != LeadGoalState.done && g.state != LeadGoalState.dropped,
      );
  return unfinishedFollows ? goal.stop : null;
}

/// The branch a task works from and who chose it.
@immutable
class LeadTaskBaseModel {
  const LeadTaskBaseModel({
    required this.branch,
    required this.by,
    required this.at,
    this.quote,
    this.sourceMessageId,
  });

  final String branch;

  /// `default`, `lead` or `user`.
  final String by;
  final int at;
  final String? quote;
  final String? sourceMessageId;

  static LeadTaskBaseModel? fromJson(Map<String, dynamic> json) {
    final branch = json['branch'];
    if (branch is! String) return null;
    return LeadTaskBaseModel(
      branch: branch,
      by: _str(json['by']) ?? 'default',
      at: _int(json['at']) ?? 0,
      quote: _str(json['quote']),
      sourceMessageId: _str(json['sourceMessageId']),
    );
  }
}

/// The pull request a task's agent opened, once the Lead proved it.
@immutable
class LeadTaskPr {
  const LeadTaskPr({required this.url, required this.at});

  final String url;
  final int at;

  static LeadTaskPr? parse(Object? raw) {
    if (raw is! Map) return null;
    final url = raw['url'];
    if (url is! String || url.isEmpty) return null;
    return LeadTaskPr(url: url, at: _int(raw['at']) ?? 0);
  }
}

/// The new branch a task's agent works on. A state frame carries the bare name;
/// a draft and a `get_task` result carry the record the name sits in.
String? _newBranchName(Object? raw) {
  if (raw is String) return raw.isEmpty ? null : raw;
  if (raw is Map) return _str(raw['name']);
  return null;
}

/// How a pending agent question is answered: option ids the agent offered, or
/// free text.
@immutable
class LeadQuestionAnswerModel {
  const LeadQuestionAnswerModel({this.optionIds, this.text});

  final List<String>? optionIds;
  final String? text;

  static LeadQuestionAnswerModel? fromJson(Map<String, dynamic> json) {
    final ids = _strings(json['optionIds']);
    if (ids.isNotEmpty) return LeadQuestionAnswerModel(optionIds: ids);
    final text = _str(json['text']);
    if (text != null && text.isNotEmpty) {
      return LeadQuestionAnswerModel(text: text);
    }
    return null;
  }
}

@immutable
class LeadPlainOption {
  const LeadPlainOption({
    required this.label,
    this.detail,
    required this.answer,
  });

  final String label;
  final String? detail;
  final LeadQuestionAnswerModel answer;

  static LeadPlainOption? fromJson(Map<String, dynamic> json) {
    final label = json['label'];
    final answer = json['answer'];
    if (label is! String || answer is! Map<String, dynamic>) return null;
    final parsed = LeadQuestionAnswerModel.fromJson(answer);
    if (parsed == null) return null;
    return LeadPlainOption(
      label: label,
      detail: _str(json['detail']),
      answer: parsed,
    );
  }
}

/// The Lead's plain-terms rewrite of an agent's question.
@immutable
class LeadPlainQuestionModel {
  const LeadPlainQuestionModel({
    required this.prompt,
    required this.options,
    required this.recommended,
  });

  final String prompt;
  final List<LeadPlainOption> options;

  /// Index into [options].
  final int recommended;

  /// All or nothing: dropping one option would shift [recommended] onto a
  /// different choice, so an unreadable rewrite falls back to the agent's own
  /// question instead.
  static LeadPlainQuestionModel? fromJson(Map<String, dynamic> json) {
    final prompt = json['prompt'];
    final raw = json['options'];
    final recommended = _int(json['recommended']);
    if (prompt is! String || raw is! List || recommended == null) return null;
    final options = _list(raw, LeadPlainOption.fromJson);
    if (options.length < 2 ||
        options.length != raw.length ||
        recommended < 0 ||
        recommended >= options.length) {
      return null;
    }
    return LeadPlainQuestionModel(
      prompt: prompt,
      options: options,
      recommended: recommended,
    );
  }
}

@immutable
class LeadAnswerBasis {
  const LeadAnswerBasis({required this.kind, this.at, this.goalTitle});

  final LeadAnswerBasisKind kind;
  final int? at;
  final String? goalTitle;

  static LeadAnswerBasis? fromJson(Map<String, dynamic> json) {
    return LeadAnswerBasis(
      kind: LeadAnswerBasisKind.fromWire(_str(json['kind'])),
      at: _int(json['at']),
      goalTitle: _str(json['goalTitle']),
    );
  }
}

/// An answer the Lead gave to an agent's question for the owner. The copy a
/// needs-you row carries holds only [summary], [reason] and [basis].
@immutable
class LeadAnswerSummary {
  const LeadAnswerSummary({
    this.id = '',
    this.taskId = '',
    this.at = 0,
    required this.summary,
    required this.reason,
    required this.basis,
    this.agentQuestion = '',
  });

  final String id;
  final String taskId;
  final int at;
  final String summary;
  final String reason;
  final LeadAnswerBasis basis;
  final String agentQuestion;

  static LeadAnswerSummary? fromJson(Map<String, dynamic> json) {
    final summary = json['summary'];
    final reason = json['reason'];
    final basis = json['basis'];
    if (summary is! String ||
        reason is! String ||
        basis is! Map<String, dynamic>) {
      return null;
    }
    final parsed = LeadAnswerBasis.fromJson(basis);
    if (parsed == null) return null;
    return LeadAnswerSummary(
      id: _str(json['id']) ?? '',
      taskId: _str(json['taskId']) ?? '',
      at: _int(json['at']) ?? 0,
      summary: summary,
      reason: reason,
      basis: parsed,
      agentQuestion: _str(json['agentQuestion']) ?? '',
    );
  }

  static LeadAnswerSummary? fromStateJson(Map<String, dynamic> json) {
    final parsed = fromJson(json);
    return parsed == null || parsed.id.isEmpty || parsed.taskId.isEmpty
        ? null
        : parsed;
  }
}

/// The newest held agent question of a task: with the Lead, not yet the user.
@immutable
class LeadQuestionWithLead {
  const LeadQuestionWithLead({
    required this.id,
    required this.since,
    this.workerId,
    this.goalId,
  });

  final String id;
  final int since;

  /// The worker session whose question is held, so only its goal says the
  /// lead is reading it.
  final String? workerId;
  final String? goalId;

  static LeadQuestionWithLead? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final since = _int(json['since']);
    if (id is! String || since == null) return null;
    return LeadQuestionWithLead(
      id: id,
      since: since,
      workerId: _str(json['workerId']),
      goalId: _str(json['goalId']),
    );
  }
}

@immutable
class LeadMessageTriageModel {
  const LeadMessageTriageModel({
    required this.outcome,
    this.taskIds = const [],
    required this.at,
    this.assumed,
    this.forwardedAt,
    this.notThisAt,
  });

  final LeadTriageOutcome outcome;
  final List<String> taskIds;
  final int at;
  final String? assumed;
  final int? forwardedAt;
  final int? notThisAt;

  static LeadMessageTriageModel? fromJson(Map<String, dynamic> json) {
    final at = _int(json['at']);
    if (at == null) return null;
    return LeadMessageTriageModel(
      outcome: LeadTriageOutcome.fromWire(_str(json['outcome'])),
      taskIds: _strings(json['taskIds']),
      at: at,
      assumed: _str(json['assumed']),
      forwardedAt: _int(json['forwardedAt']),
      notThisAt: _int(json['notThisAt']),
    );
  }
}

/// The question an answer row replies to.
@immutable
class LeadAnswerTo {
  const LeadAnswerTo({required this.needsYouId, required this.question});

  final String needsYouId;
  final String question;

  static LeadAnswerTo? fromJson(Map<String, dynamic> json) {
    final needsYouId = json['needsYouId'];
    final question = json['question'];
    if (needsYouId is! String || question is! String) return null;
    return LeadAnswerTo(needsYouId: needsYouId, question: question);
  }
}

@immutable
class LeadLeadQuestionOption {
  const LeadLeadQuestionOption({
    required this.id,
    required this.label,
    this.recommended = false,
  });

  final String id;
  final String label;
  final bool recommended;

  static LeadLeadQuestionOption? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final label = json['label'];
    if (id is! String || label is! String) return null;
    return LeadLeadQuestionOption(
      id: id,
      label: label,
      recommended: _bool(json['recommended']),
    );
  }
}

@immutable
class LeadLeadQuestionItem {
  const LeadLeadQuestionItem({
    required this.id,
    required this.text,
    required this.options,
  });

  final String id;
  final String text;
  final List<LeadLeadQuestionOption> options;

  static LeadLeadQuestionItem? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final text = json['text'];
    if (id is! String || text is! String) return null;
    final options = _list(json['options'], LeadLeadQuestionOption.fromJson);
    if (options.length < 2) return null;
    return LeadLeadQuestionItem(id: id, text: text, options: options);
  }
}

/// A question the Lead asks the owner about a plan or a message.
@immutable
class LeadLeadQuestionModel {
  const LeadLeadQuestionModel({
    required this.questions,
    this.aboutMessageIds = const [],
    this.answerMessageIds = const [],
    this.withdrawnBy,
    this.itemIndex,
  });

  final List<LeadLeadQuestionItem> questions;
  final List<String> aboutMessageIds;
  final List<String> answerMessageIds;
  final String? withdrawnBy;

  /// 0-based plan item the question is about; null when it is about the whole
  /// plan.
  final int? itemIndex;

  static LeadLeadQuestionModel? fromJson(Map<String, dynamic> json) {
    final questions = _list(json['questions'], LeadLeadQuestionItem.fromJson);
    if (questions.isEmpty) return null;
    return LeadLeadQuestionModel(
      questions: questions,
      aboutMessageIds: _strings(json['aboutMessageIds']),
      answerMessageIds: _strings(json['answerMessageIds']),
      withdrawnBy: _str(json['withdrawnBy']),
      itemIndex: _int(json['itemIndex']),
    );
  }
}

/// A choice the owner settled that agents must keep honouring.
@immutable
class LeadDecisionModel {
  const LeadDecisionModel({
    required this.id,
    required this.text,
    this.quote = '',
    this.quoteClipped = false,
    this.why,
    required this.scope,
    this.taskId,
    this.scopeBy = 'lead',
    required this.state,
    this.replaces,
    this.replacedBy,
    required this.at,
    this.endedAt,
    this.endedBy,
  });

  final String id;
  final String text;
  final String quote;
  final bool quoteClipped;
  final String? why;
  final LeadDecisionScope scope;

  /// Null for project scope, and for a task decision not on a task yet.
  final String? taskId;

  /// `lead` or `user`.
  final String scopeBy;
  final LeadDecisionState state;
  final String? replaces;
  final String? replacedBy;
  final int at;
  final int? endedAt;

  /// `lead` or `user`.
  final String? endedBy;

  bool get isLive => state == LeadDecisionState.live;

  static LeadDecisionModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final text = json['text'];
    final at = _int(json['at']);
    if (id is! String || text is! String || at == null) return null;
    return LeadDecisionModel(
      id: id,
      text: text,
      quote: _str(json['quote']) ?? '',
      quoteClipped: _bool(json['quoteClipped']),
      why: _str(json['why']),
      scope: LeadDecisionScope.fromWire(_str(json['scope'])),
      taskId: _str(json['taskId']),
      scopeBy: _str(json['scopeBy']) ?? 'lead',
      state: LeadDecisionState.fromWire(_str(json['state'])),
      replaces: _str(json['replaces']),
      replacedBy: _str(json['replacedBy']),
      at: at,
      endedAt: _int(json['endedAt']),
      endedBy: _str(json['endedBy']),
    );
  }
}

@immutable
class LeadWakeModel {
  const LeadWakeModel({required this.dueAt, required this.note});

  final int dueAt;
  final String note;

  static LeadWakeModel? fromJson(Map<String, dynamic> json) {
    final dueAt = _int(json['dueAt']);
    final note = json['note'];
    if (dueAt == null || note is! String) return null;
    return LeadWakeModel(dueAt: dueAt, note: note);
  }
}

@immutable
class LeadTodosConfirmed {
  const LeadTodosConfirmed({
    required this.at,
    required this.by,
    this.planId,
    required this.okMessageId,
  });

  final int at;

  /// `plan`, `card`, `panel` or `suggestion`.
  final String by;
  final String? planId;
  final String okMessageId;

  static LeadTodosConfirmed? fromJson(Map<String, dynamic> json) {
    final at = _int(json['at']);
    final by = json['by'];
    final okMessageId = json['okMessageId'];
    if (at == null || by is! String || okMessageId is! String) return null;
    return LeadTodosConfirmed(
      at: at,
      by: by,
      planId: _str(json['planId']),
      okMessageId: okMessageId,
    );
  }
}

@immutable
class LeadTodosNeedsOk {
  const LeadTodosNeedsOk({
    required this.at,
    required this.reason,
    required this.changeId,
  });

  final int at;
  final String reason;
  final String changeId;

  static LeadTodosNeedsOk? fromJson(Map<String, dynamic> json) {
    final at = _int(json['at']);
    final reason = json['reason'];
    final changeId = json['changeId'];
    if (at == null || reason is! String || changeId is! String) return null;
    return LeadTodosNeedsOk(at: at, reason: reason, changeId: changeId);
  }
}

@immutable
class LeadTodosPendingGoal {
  const LeadTodosPendingGoal({
    required this.title,
    this.ref,
    required this.text,
    required this.proofKind,
    this.expects,
    this.stop,
  });

  final String title;
  final String? ref;
  final String text;
  final LeadProofKind proofKind;
  final String? expects;
  final LeadStopKind? stop;

  static LeadTodosPendingGoal? fromJson(Map<String, dynamic> json) {
    final title = json['title'];
    final text = json['text'];
    final proof = json['proof'];
    if (title is! String || text is! String || proof is! Map) return null;
    return LeadTodosPendingGoal(
      title: title,
      ref: _str(json['ref']),
      text: text,
      proofKind: LeadProofKind.fromWire(_str(proof['kind'])),
      expects: _str(json['expects']),
      stop: LeadStopKind.unpassed(json['stop']),
    );
  }
}

/// A Lead proposal the owner has not OK'd; it never touches live goals.
@immutable
class LeadTodosPending {
  const LeadTodosPending({
    this.title,
    this.short,
    this.goals,
    this.dropWhy,
  });

  final String? title;
  final String? short;

  /// Null when the proposal leaves the goals as they are; empty clears them.
  final List<LeadTodosPendingGoal>? goals;

  /// Set when the proposal is to drop the item.
  final String? dropWhy;

  static LeadTodosPending? fromJson(Map<String, dynamic> json) {
    final drop = json['drop'];
    return LeadTodosPending(
      title: _str(json['title']),
      short: _str(json['short']),
      goals: json['goals'] is List
          ? _list(json['goals'], LeadTodosPendingGoal.fromJson)
          : null,
      dropWhy: drop is Map ? _str(drop['why']) : null,
    );
  }
}

@immutable
class LeadTodosDropped {
  const LeadTodosDropped({
    required this.at,
    required this.by,
    this.userMessageId,
    this.reason,
    this.leadSuggested,
  });

  final int at;

  /// `user` or `bridge`.
  final String by;
  final String? userMessageId;
  final String? reason;
  final String? leadSuggested;

  static LeadTodosDropped? fromJson(Map<String, dynamic> json) {
    final at = _int(json['at']);
    final by = json['by'];
    if (at == null || by is! String) return null;
    return LeadTodosDropped(
      at: at,
      by: by,
      userMessageId: _str(json['userMessageId']),
      reason: _str(json['reason']),
      leadSuggested: _str(json['leadSuggested']),
    );
  }
}

@immutable
class LeadTodosStartedBy {
  const LeadTodosStartedBy({
    required this.kind,
    this.userMessageId,
    required this.at,
  });

  /// `user`, `keep_going` or `message`.
  final String kind;
  final String? userMessageId;
  final int at;

  static LeadTodosStartedBy? fromJson(Map<String, dynamic> json) {
    final kind = json['kind'];
    final at = _int(json['at']);
    if (kind is! String || at == null) return null;
    return LeadTodosStartedBy(
      kind: kind,
      userMessageId: _str(json['userMessageId']),
      at: at,
    );
  }
}

@immutable
class LeadTodosChange {
  const LeadTodosChange({
    required this.id,
    required this.at,
    required this.actor,
    this.userMessageId,
    required this.kind,
    required this.detail,
    this.reason,
  });

  final String id;
  final int at;

  /// `user_panel`, `user_chat`, `lead` or `bridge`.
  final String actor;
  final String? userMessageId;
  final LeadChangeKind kind;
  final String detail;
  final String? reason;

  static LeadTodosChange? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final at = _int(json['at']);
    final actor = json['actor'];
    final detail = json['detail'];
    final kind = LeadChangeKind.fromWire(_str(json['kind']));
    if (id is! String ||
        at == null ||
        actor is! String ||
        detail is! String ||
        kind == LeadChangeKind.unknown) {
      return null;
    }
    return LeadTodosChange(
      id: id,
      at: at,
      actor: actor,
      userMessageId: _str(json['userMessageId']),
      kind: kind,
      detail: detail,
      reason: _str(json['reason']),
    );
  }
}

/// What the to-do list records about a task: where it came from, what it waits on
/// and what the owner has OK'd. A draft carries it without [changes] and
/// [pending].
@immutable
class LeadTodosMetaModel {
  const LeadTodosMetaModel({
    required this.source,
    this.fromFile,
    this.link,
    this.foundInTaskId,
    this.why,
    this.whyQuoted = false,
    this.whyMessageId,
    this.confirmed,
    this.suggestedAt,
    this.needsOk,
    this.pending,
    this.handPlaced = false,
    this.orderNote,
    this.dropped,
    this.startedBy,
    this.changes = const [],
  });

  final LeadTodosSource source;
  final String? fromFile;

  /// The issue the item came from, when it was imported from a tracker.
  final LeadTodoLink? link;
  final String? foundInTaskId;
  final String? why;
  final bool whyQuoted;
  final String? whyMessageId;
  final LeadTodosConfirmed? confirmed;

  /// Set while the item is a suggestion nobody added yet.
  final int? suggestedAt;
  final LeadTodosNeedsOk? needsOk;
  final LeadTodosPending? pending;
  final bool handPlaced;
  final String? orderNote;
  final LeadTodosDropped? dropped;
  final LeadTodosStartedBy? startedBy;
  final List<LeadTodosChange> changes;

  static LeadTodosMetaModel? fromJson(Map<String, dynamic> json) {
    final source = LeadTodosSource.fromWire(_str(json['source']));
    if (source == LeadTodosSource.unknown) return null;
    final confirmed = json['confirmed'];
    final suggested = json['suggested'];
    final needsOk = json['needsOk'];
    final pending = json['pending'];
    final dropped = json['dropped'];
    final startedBy = json['startedBy'];
    return LeadTodosMetaModel(
      source: source,
      fromFile: _str(json['fromFile']),
      link: LeadTodoLink.parse(json['link']),
      foundInTaskId: _str(json['foundInTaskId']),
      why: _str(json['why']),
      whyQuoted: _bool(json['whyQuoted']),
      whyMessageId: _str(json['whyMessageId']),
      confirmed: confirmed is Map<String, dynamic>
          ? LeadTodosConfirmed.fromJson(confirmed)
          : null,
      suggestedAt: suggested is Map ? _int(suggested['at']) : null,
      needsOk: needsOk is Map<String, dynamic>
          ? LeadTodosNeedsOk.fromJson(needsOk)
          : null,
      pending: pending is Map<String, dynamic>
          ? LeadTodosPending.fromJson(pending)
          : null,
      handPlaced: _bool(json['handPlaced']),
      orderNote: _str(json['orderNote']),
      dropped: dropped is Map<String, dynamic>
          ? LeadTodosDropped.fromJson(dropped)
          : null,
      startedBy: startedBy is Map<String, dynamic>
          ? LeadTodosStartedBy.fromJson(startedBy)
          : null,
      changes: _list(json['changes'], LeadTodosChange.fromJson),
    );
  }
}

/// A compact to-do row of a `lead:state` frame.
@immutable
class LeadTodoItemModel {
  const LeadTodoItemModel({
    required this.id,
    required this.title,
    required this.short,
    required this.position,
    required this.source,
    this.fromFile,
    this.link,
    this.foundInTitle,
    this.why,
    this.afterTaskIds = const [],
    this.waitsOn,
    this.confirmedAt,
    this.needsOkReason,
    this.suggested = false,
    this.handPlaced = false,
    this.ready = false,
    this.orderNote,
    this.firstMessageId,
    this.digest,
  });

  final String id;
  final String title;
  final String short;

  /// Fingerprint of what the owner saw; sent back so the bridge can refuse a
  /// start or OK for an item that changed since.
  final String? digest;

  /// Rank among the open items that are not suggestions; 0 for a suggestion.
  final int position;
  final LeadTodosSource source;
  final String? fromFile;
  final LeadTodoLink? link;
  final String? foundInTitle;
  final String? why;
  final List<String> afterTaskIds;

  /// Title of the first dependency that is not done.
  final String? waitsOn;
  final int? confirmedAt;
  final String? needsOkReason;
  final bool suggested;
  final bool handPlaced;
  final bool ready;
  final String? orderNote;
  final String? firstMessageId;

  static LeadTodoItemModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final short = json['short'];
    final position = _int(json['position']);
    final source = LeadTodosSource.fromWire(_str(json['source']));
    if (id is! String ||
        title is! String ||
        short is! String ||
        position == null ||
        source == LeadTodosSource.unknown) {
      return null;
    }
    final needsOk = json['needsOk'];
    return LeadTodoItemModel(
      id: id,
      title: title,
      short: short,
      position: position,
      source: source,
      fromFile: _str(json['fromFile']),
      link: LeadTodoLink.parse(json['link']),
      foundInTitle: _str(json['foundInTitle']),
      why: _str(json['why']),
      afterTaskIds: _strings(json['afterTaskIds']),
      waitsOn: _str(json['waitsOn']),
      confirmedAt: _int(json['confirmedAt']),
      needsOkReason: needsOk is Map ? _str(needsOk['reason']) : null,
      suggested: _bool(json['suggested']),
      handPlaced: _bool(json['handPlaced']),
      ready: _bool(json['ready']),
      orderNote: _str(json['orderNote']),
      firstMessageId: _str(json['firstMessageId']),
      digest: _str(json['digest']),
    );
  }
}

/// A plan's header. The goals arrive with a `get_plan` result.
@immutable
class LeadPlanHeaderModel {
  const LeadPlanHeaderModel({
    required this.id,
    required this.at,
    required this.status,
    this.sourceLabel = '',
    this.sourceKind = LeadPlanSourceKind.unknown,
    this.itemCount = 0,
    this.itemTitles = const [],
    this.questionIds = const [],
    this.askedBy,
    this.confirmedAt,
    this.answered = 0,
  });

  final String id;
  final int at;
  final LeadPlanStatus status;
  final String sourceLabel;

  /// Where the plan was read from; the heading names a tracker by
  /// [sourceLabel] and never infers the kind from the label's text.
  final LeadPlanSourceKind sourceKind;
  final int itemCount;
  final List<String> itemTitles;
  final List<String> questionIds;
  final String? askedBy;
  final int? confirmedAt;

  /// Questions of the plan the owner has answered.
  final int answered;

  static LeadPlanHeaderModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final at = _int(json['at']);
    if (id is! String || at == null) return null;
    return LeadPlanHeaderModel(
      id: id,
      at: at,
      status: LeadPlanStatus.fromWire(_str(json['status'])),
      sourceLabel: _str(json['sourceLabel']) ?? '',
      sourceKind: LeadPlanSourceKind.fromWire(_str(json['sourceKind'])),
      itemCount: _int(json['itemCount']) ?? 0,
      itemTitles: _strings(json['itemTitles']),
      questionIds: _strings(json['questionIds']),
      askedBy: _str(json['askedBy']),
      confirmedAt: _int(json['confirmedAt']),
      answered: _int(json['answered']) ?? 0,
    );
  }
}

/// One line of a change set: what changed in the to-do list and why.
@immutable
class LeadChangeLine {
  const LeadChangeLine({
    required this.kind,
    this.title = '',
    this.why,
    this.actor = '',
    required this.taskId,
  });

  final LeadChangeKind kind;
  final String title;
  final String? why;

  /// `user_panel`, `user_chat`, `lead` or `bridge`.
  final String actor;
  final String taskId;

  static LeadChangeLine? fromJson(Map<String, dynamic> json) {
    final kind = LeadChangeKind.fromWire(_str(json['kind']));
    final taskId = json['taskId'];
    if (kind == LeadChangeKind.unknown || taskId is! String) return null;
    return LeadChangeLine(
      kind: kind,
      title: _str(json['title']) ?? '',
      why: _str(json['why']),
      actor: _str(json['actor']) ?? '',
      taskId: taskId,
    );
  }
}

/// The to-do list changes made around one finished task, for the card that says
/// what moved.
@immutable
class LeadChangeSetModel {
  const LeadChangeSetModel({
    required this.id,
    required this.at,
    this.finishedTaskId,
    this.nextUpTaskId,
    required this.nextUp,
    this.changes = const [],
  });

  final String id;
  final int at;
  final String? finishedTaskId;
  final String? nextUpTaskId;
  final LeadNextUp nextUp;
  final List<LeadChangeLine> changes;

  static LeadChangeSetModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final at = _int(json['at']);
    if (id is! String || at == null) return null;
    return LeadChangeSetModel(
      id: id,
      at: at,
      finishedTaskId: _str(json['finishedTaskId']),
      nextUpTaskId: _str(json['nextUpTaskId']),
      nextUp: LeadNextUp.fromWire(_str(json['nextUp'])),
      changes: _list(json['changes'], LeadChangeLine.fromJson),
    );
  }
}

@immutable
class LeadDroppedModel {
  const LeadDroppedModel({
    required this.id,
    this.title = '',
    required this.at,
    required this.by,
    this.reason,
    this.leadSuggested,
  });

  final String id;
  final String title;
  final int at;

  /// `user` or `bridge`.
  final String by;
  final String? reason;
  final String? leadSuggested;

  static LeadDroppedModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final at = _int(json['at']);
    final by = json['by'];
    if (id is! String || at == null || by is! String) return null;
    return LeadDroppedModel(
      id: id,
      title: _str(json['title']) ?? '',
      at: at,
      by: by,
      reason: _str(json['reason']),
      leadSuggested: _str(json['leadSuggested']),
    );
  }
}

/// Something a plan left out, and why.
@immutable
class LeadLeftOutModel {
  const LeadLeftOutModel({
    this.id,
    required this.text,
    required this.why,
    this.at,
  });

  final String? id;
  final String text;
  final String why;
  final int? at;

  static LeadLeftOutModel? fromJson(Map<String, dynamic> json) {
    final text = json['text'];
    final why = json['why'];
    if (text is! String || why is! String) return null;
    return LeadLeftOutModel(
      id: _str(json['id']),
      text: text,
      why: why,
      at: _int(json['at']),
    );
  }
}

/// The to-do list block of a `lead:state` frame.
@immutable
class LeadTodosModel {
  const LeadTodosModel({
    this.keepGoing = false,
    this.keepGoingWaits = false,
    this.items = const [],
    this.plans = const [],
    this.leftOut = const [],
    this.changeSets = const [],
    this.dropped = const [],
    this.droppedCount = 0,
    this.nextReadyId,
  });

  final bool keepGoing;

  /// Keep going is on but waits on work that depends on an open card.
  final bool keepGoingWaits;
  final List<LeadTodoItemModel> items;
  final List<LeadPlanHeaderModel> plans;
  final List<LeadLeftOutModel> leftOut;
  final List<LeadChangeSetModel> changeSets;
  final List<LeadDroppedModel> dropped;
  final int droppedCount;
  final String? nextReadyId;

  /// Confirmed items in the order the owner will see them run.
  List<LeadTodoItemModel> get upNext => [
    for (final i in items)
      if (!i.suggested) i,
  ]..sort((a, b) => a.position.compareTo(b.position));

  List<LeadTodoItemModel> get suggestions => [
    for (final i in items)
      if (i.suggested) i,
  ];

  static LeadTodosModel? fromJson(Map<String, dynamic> json) {
    return LeadTodosModel(
      keepGoing: _bool(json['keepGoing']),
      keepGoingWaits: _bool(json['keepGoingWaits']),
      items: _list(json['items'], LeadTodoItemModel.fromJson),
      plans: _list(json['plans'], LeadPlanHeaderModel.fromJson),
      leftOut: _list(json['leftOut'], LeadLeftOutModel.fromJson),
      changeSets: _list(json['changeSets'], LeadChangeSetModel.fromJson),
      dropped: _list(json['dropped'], LeadDroppedModel.fromJson),
      droppedCount: _int(json['droppedCount']) ?? 0,
      nextReadyId: _str(json['nextReadyId']),
    );
  }
}

/// Where a plan item's work lands: a branch the owner named, or a new one.
@immutable
class LeadLandsOn {
  const LeadLandsOn({
    required this.branch,
    required this.isNewBranch,
    this.from,
    this.quote,
    this.userMessageId,
  });

  final String branch;
  final bool isNewBranch;

  /// The branch a new branch is cut from.
  final String? from;
  final String? quote;
  final String? userMessageId;

  static LeadLandsOn? parse(Object? raw) {
    if (raw is! Map) return null;
    final base = raw['base'];
    if (base is Map) {
      final branch = base['branch'];
      if (branch is! String) return null;
      return LeadLandsOn(
        branch: branch,
        isNewBranch: false,
        quote: _str(base['quote']),
        userMessageId: _str(base['userMessageId']),
      );
    }
    final created = raw['newBranch'];
    if (created is Map) {
      final name = created['name'];
      if (name is! String) return null;
      return LeadLandsOn(
        branch: name,
        isNewBranch: true,
        from: _str(created['from']),
        quote: _str(created['fromQuote']),
        userMessageId: _str(created['userMessageId']),
      );
    }
    return null;
  }
}

@immutable
class LeadPlanGoal {
  const LeadPlanGoal({
    required this.title,
    required this.quote,
    this.userMessageId,
    required this.proofKind,
    this.expects,
    this.stop,
  });

  final String title;
  final String quote;
  final String? userMessageId;
  final LeadProofKind proofKind;
  final String? expects;
  final LeadStopKind? stop;

  static LeadPlanGoal? fromJson(Map<String, dynamic> json) {
    final title = json['title'];
    final quote = json['quote'];
    final proof = json['proof'];
    if (title is! String || quote is! String || proof is! Map) return null;
    return LeadPlanGoal(
      title: title,
      quote: quote,
      userMessageId: _str(json['userMessageId']),
      proofKind: LeadProofKind.fromWire(_str(proof['kind'])),
      expects: _str(json['expects']),
      stop: LeadStopKind.unpassed(json['stop']),
    );
  }
}

@immutable
class LeadPlanItem {
  const LeadPlanItem({
    required this.title,
    required this.short,
    this.why,
    this.orderNote = '',
    this.after = const [],
    this.goals = const [],
    this.landsOn,
    this.decisionIds = const [],
    this.link,
  });

  final String title;
  final String short;
  final String? why;

  /// The tracker issue this item comes from.
  final LeadTodoLink? link;
  final String orderNote;

  /// 1-based positions of the plan items this one waits for.
  final List<int> after;
  final List<LeadPlanGoal> goals;
  final LeadLandsOn? landsOn;

  /// Decisions the item's task takes on when the owner confirms the plan.
  final List<String> decisionIds;

  static LeadPlanItem? fromJson(Map<String, dynamic> json) {
    final title = json['title'];
    final short = json['short'];
    if (title is! String || short is! String) return null;
    final after = json['after'];
    return LeadPlanItem(
      title: title,
      short: short,
      why: _str(json['why']),
      orderNote: _str(json['orderNote']) ?? '',
      after: [
        if (after is List)
          for (final n in after)
            if (n is num) n.toInt(),
      ],
      goals: _list(json['goals'], LeadPlanGoal.fromJson),
      landsOn: LeadLandsOn.parse(json['landsOn']),
      decisionIds: _strings(json['decisionIds']),
      link: LeadTodoLink.parse(json['link']),
    );
  }
}

/// Where a plan came from: a file of the project, or messages in the chat.
@immutable
class LeadPlanSource {
  const LeadPlanSource({
    required this.isFile,
    this.path,
    this.userMessageIds = const [],
    this.kind = LeadPlanSourceKind.unknown,
    this.trackerName,
  });

  final bool isFile;
  final String? path;
  final List<String> userMessageIds;
  final LeadPlanSourceKind kind;

  /// The tracker's name when [kind] is a tracker.
  final String? trackerName;

  bool get isTracker => kind == LeadPlanSourceKind.tracker;

  static LeadPlanSource? parse(Object? raw) {
    if (raw is! Map) return null;
    return switch (raw['kind']) {
      'file' => LeadPlanSource(
        isFile: true,
        path: _str(raw['path']),
        kind: LeadPlanSourceKind.file,
      ),
      'chat' => LeadPlanSource(
        isFile: false,
        userMessageIds: _strings(raw['userMessageIds']),
        kind: LeadPlanSourceKind.chat,
      ),
      'tracker' => LeadPlanSource(
        isFile: false,
        kind: LeadPlanSourceKind.tracker,
        trackerName: _str(raw['name']),
      ),
      _ => null,
    };
  }
}

/// A whole plan, the `get_plan` result.
@immutable
class LeadPlanModel {
  const LeadPlanModel({
    required this.id,
    required this.at,
    required this.status,
    this.source,
    this.askedBy,
    this.intro = '',
    this.items = const [],
    this.leftOut = const [],
    this.questionIds = const [],
    this.confirmedAt,
    this.taskIds = const [],
  });

  final String id;
  final int at;
  final LeadPlanStatus status;
  final LeadPlanSource? source;
  final String? askedBy;
  final String intro;
  final List<LeadPlanItem> items;
  final List<LeadLeftOutModel> leftOut;
  final List<String> questionIds;
  final int? confirmedAt;
  final List<String> taskIds;

  static LeadPlanModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final at = _int(json['at']);
    final items = _list(json['items'], LeadPlanItem.fromJson);
    if (id is! String || at == null || items.isEmpty) return null;
    return LeadPlanModel(
      id: id,
      at: at,
      status: LeadPlanStatus.fromWire(_str(json['status'])),
      source: LeadPlanSource.parse(json['source']),
      askedBy: _str(json['askedBy']),
      intro: _str(json['intro']) ?? '',
      items: items,
      leftOut: _list(json['leftOut'], LeadLeftOutModel.fromJson),
      questionIds: _strings(json['questionIds']),
      confirmedAt: _int(json['confirmedAt']),
      taskIds: _strings(json['taskIds']),
    );
  }
}

@immutable
class LeadSafeguardModel {
  const LeadSafeguardModel({
    required this.id,
    required this.at,
    this.goalId,
    required this.kind,
    required this.routine,
    required this.command,
    required this.description,
    this.snapshotId,
    this.undoUntil,
    this.undoneAt,
  });

  final String id;
  final int at;
  final String? goalId;
  final String kind;
  final bool routine;
  final String command;
  final String description;
  final String? snapshotId;
  final String? undoUntil;
  final int? undoneAt;

  static LeadSafeguardModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final at = _int(json['at']);
    final kind = json['kind'];
    final routine = json['routine'];
    final command = json['command'];
    final description = json['description'];
    if (id is! String ||
        at == null ||
        kind is! String ||
        routine is! bool ||
        command is! String ||
        description is! String) {
      return null;
    }
    return LeadSafeguardModel(
      id: id,
      at: at,
      goalId: _str(json['goalId']),
      kind: kind,
      routine: routine,
      command: command,
      description: description,
      snapshotId: _str(json['snapshotId']),
      undoUntil: _str(json['undoUntil']),
      undoneAt: _int(json['undoneAt']),
    );
  }
}

/// A task's full detail: a draft's body in a `lead:state` frame, and the
/// `get_task` result for any task.
@immutable
class LeadTaskDetailModel {
  const LeadTaskDetailModel({
    required this.id,
    required this.title,
    required this.short,
    this.slug = '',
    this.areas = const [],
    required this.state,
    required this.order,
    required this.createdAt,
    this.startedAt,
    this.finishedAt,
    this.closedAt,
    this.closedBy,
    required this.firstMessageId,
    this.goals = const [],
    this.now,
    this.lastActivityAt,
    this.afterTaskIds = const [],
    this.todos,
    this.wake,
    this.hold,
    this.busy = false,
    this.doneSummary,
    this.doneWithoutProof = false,
    this.reopenedAfterDone = false,
    this.reopenedAt,
    this.base,
    this.newBranch,
    this.pr,
    this.historyDropped,
    this.safeguards = const [],
    this.firstWords,
    this.needsYouIds = const [],
    this.noBranch = false,
    this.handOver,
    this.waitingOn,
    this.waitingOnTaskId,
    this.answeredAt,
    this.changes,
  });

  final String id;
  final String title;
  final String short;
  final String slug;
  final List<String> areas;
  final LeadTaskState state;
  final int order;
  final int createdAt;
  final int? startedAt;
  final int? finishedAt;
  final int? closedAt;
  final LeadClosedBy? closedBy;
  final String firstMessageId;
  final List<LeadGoalModel> goals;
  final LeadNowModel? now;
  final int? lastActivityAt;

  /// Tasks that must be done before this one starts.
  final List<String> afterTaskIds;
  final LeadTodosMetaModel? todos;
  final LeadWakeModel? wake;

  final LeadHoldModel? hold;

  /// Whether the bridge holds an operation claim on the task. The claim's own
  /// fields are bridge bookkeeping.
  final bool busy;
  final String? doneSummary;
  final bool doneWithoutProof;

  /// A finished task was reopened to take an ending goal.
  final bool reopenedAfterDone;

  /// When a finished task last went back to work, for any reason.
  final int? reopenedAt;

  /// The branch the task's agent works from.
  final LeadTaskBaseModel? base;

  /// The name of the new branch the task's agent works on, when the owner asked
  /// for one.
  final String? newBranch;
  final LeadTaskPr? pr;
  final int? historyDropped;
  final List<LeadSafeguardModel> safeguards;
  final String? firstWords;
  final List<String> needsYouIds;

  /// The agent works in the user's own project folder, not a copy.
  final bool noBranch;
  final LeadHandOverModel? handOver;

  /// Why the user holds this task while it is paused.
  final String? waitingOn;

  /// The task this paused task waits for, when one was named.
  final String? waitingOnTaskId;

  /// When the task's answer was last written; see [LeadTaskModel.hasReport].
  final int? answeredAt;
  final LeadTaskChanges? changes;

  /// The issue the task's to-do came from.
  LeadTodoLink? get link => todos?.link;

  String? get baseBranch => base?.branch;

  static LeadTaskDetailModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final short = json['short'];
    final state = json['state'];
    final order = _int(json['order']);
    final createdAt = _int(json['createdAt']);
    final firstMessageId = json['firstMessageId'];
    final goals = json['goals'];
    if (id is! String ||
        title is! String ||
        short is! String ||
        state is! String ||
        order == null ||
        createdAt == null ||
        firstMessageId is! String ||
        goals is! List) {
      return null;
    }
    final now = json['now'];
    final hold = json['hold'];
    final base = json['base'];
    final todos = json['todos'];
    final wake = json['wake'];
    return LeadTaskDetailModel(
      id: id,
      title: title,
      short: short,
      slug: _str(json['slug']) ?? '',
      areas: _strings(json['areas']),
      state: LeadTaskState.fromWire(state),
      order: order,
      createdAt: createdAt,
      startedAt: _int(json['startedAt']),
      finishedAt: _int(json['finishedAt']),
      closedAt: _int(json['closedAt']),
      closedBy: LeadClosedBy.fromWire(json['closedBy']),
      firstMessageId: firstMessageId,
      goals: _list(goals, LeadGoalModel.fromJson),
      now: now is Map<String, dynamic> ? LeadNowModel.fromJson(now) : null,
      lastActivityAt: _int(json['lastActivityAt']),
      afterTaskIds: _strings(json['afterTaskIds']),
      todos: todos is Map<String, dynamic>
          ? LeadTodosMetaModel.fromJson(todos)
          : null,
      wake: wake is Map<String, dynamic> ? LeadWakeModel.fromJson(wake) : null,
      hold: hold is Map<String, dynamic> ? LeadHoldModel.fromJson(hold) : null,
      busy: json['busy'] is Map,
      doneSummary: _str(json['doneSummary']),
      doneWithoutProof: _bool(json['doneWithoutProof']),
      reopenedAfterDone: json['reopenedAfterDone'] is Map,
      reopenedAt: _int(json['reopenedAt']),
      base: base is Map<String, dynamic>
          ? LeadTaskBaseModel.fromJson(base)
          : null,
      newBranch: _newBranchName(json['newBranch']),
      pr: LeadTaskPr.parse(json['pr']),
      historyDropped: _int(json['historyDropped']),
      safeguards: _list(json['safeguards'], LeadSafeguardModel.fromJson),
      firstWords: _str(json['firstWords']),
      needsYouIds: _strings(json['needsYouIds']),
      noBranch: json['noBranch'] == true,
      handOver: LeadHandOverModel.parse(json['handOver']),
      waitingOn: _str(json['waitingOn']),
      waitingOnTaskId: _str(json['waitingOnTaskId']),
      answeredAt: _int(json['answeredAt']),
      changes: LeadTaskChanges.parse(json['changes']),
    );
  }
}

/// Whether [task]'s newest report is about the work as it stands; mirrors the
/// bridge's `isAnswerNew`. One from before the task was last reopened says
/// nothing of the work since.
bool leadReportIsNew(LeadTaskModel task, LeadTaskDetailModel? detail) {
  final at = task.answeredAt;
  final reopened = detail?.reopenedAt;
  return at != null && (reopened == null || at > reopened);
}

/// What a task's agents committed, counted. A task without one predates the
/// count or could not be read, which is not the same as no changes.
@immutable
class LeadTaskChanges {
  const LeadTaskChanges({
    required this.files,
    this.additions = 0,
    this.deletions = 0,
    this.at = 0,
  });

  /// Zero means the agent committed nothing.
  final int files;
  final int additions;
  final int deletions;

  /// When the bridge last worked it out.
  final int at;

  static LeadTaskChanges? parse(Object? raw) => raw is Map
      ? LeadTaskChanges.fromJson(Map<String, dynamic>.from(raw))
      : null;

  static LeadTaskChanges? fromJson(Map<String, dynamic> json) {
    final files = _int(json['files']);
    if (files == null || files < 0) return null;
    return LeadTaskChanges(
      files: files,
      additions: _int(json['additions']) ?? 0,
      deletions: _int(json['deletions']) ?? 0,
      at: _int(json['at']) ?? 0,
    );
  }
}

/// One file of a `get_changes` result.
@immutable
class LeadChangedFile {
  const LeadChangedFile({
    required this.id,
    required this.path,
    this.oldPath,
    required this.status,
    this.additions = 0,
    this.deletions = 0,
    this.binary = false,
  });

  /// What `get_change_diff` is asked for; the app never sends a path.
  final String id;
  final String path;

  /// The path a renamed file came from.
  final String? oldPath;

  /// The git status letter.
  final String status;
  final int additions;
  final int deletions;
  final bool binary;

  static LeadChangedFile? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final path = json['path'];
    if (id is! String || path is! String) return null;
    return LeadChangedFile(
      id: id,
      path: path,
      oldPath: _str(json['oldPath']),
      status: _str(json['status']) ?? 'M',
      additions: _int(json['additions']) ?? 0,
      deletions: _int(json['deletions']) ?? 0,
      binary: json['binary'] == true,
    );
  }
}

/// A `get_changes` result.
@immutable
class LeadChangeList {
  const LeadChangeList({
    required this.files,
    required this.additions,
    required this.deletions,
    this.notListed = 0,
  });

  final List<LeadChangedFile> files;

  /// Over every file, listed or not.
  final int additions;
  final int deletions;

  /// How many changed files [files] leaves out.
  final int notListed;

  static LeadChangeList? fromJson(Map<String, dynamic> json) {
    final files = json['files'];
    final totals = json['totals'];
    if (files is! List || totals is! Map) return null;
    return LeadChangeList(
      files: _list(files, LeadChangedFile.fromJson),
      additions: _int(totals['additions']) ?? 0,
      deletions: _int(totals['deletions']) ?? 0,
      notListed: _int(json['notListed']) ?? 0,
    );
  }
}

/// A `get_change_diff` result: one file's patches.
@immutable
class LeadChangeDiff {
  const LeadChangeDiff({
    required this.path,
    this.oldPath,
    required this.diff,
    this.truncated = false,
  });

  final String path;
  final String? oldPath;
  final String diff;

  /// The end was too long for the bridge to send.
  final bool truncated;

  static LeadChangeDiff? fromJson(Map<String, dynamic> json) {
    final path = json['path'];
    final diff = json['diff'];
    if (path is! String || diff is! String) return null;
    return LeadChangeDiff(
      path: path,
      oldPath: _str(json['oldPath']),
      diff: diff,
      truncated: json['truncated'] == true,
    );
  }
}

/// Where a finished task's work is.
enum LeadWorkPlace {
  pullRequest,
  merged,
  nothingChanged,
  answer,
  projectFolder,
  branch,
}

/// The light task summary every surface reads. A draft carries its full body in
/// [draft], and the summary fields are derived from it.
@immutable
class LeadTaskModel {
  const LeadTaskModel({
    required this.id,
    required this.title,
    required this.short,
    required this.state,
    required this.order,
    this.areas = const [],
    this.asked = 0,
    required this.firstMessageId,
    this.firstWords = '',
    this.finishedAt,
    this.closesAt,
    this.n = 0,
    this.m = 0,
    this.goals = const [],
    this.now,
    this.hold,
    this.busy = false,
    this.lastActivityAt,
    this.doneSummary,
    this.doneWithoutProof = false,
    this.afterTaskIds = const [],
    this.questionWithLead,
    this.newBranch,
    this.pr,
    this.wake,
    this.noBranch = false,
    this.handOver,
    this.link,
    this.waitingOn,
    this.waitingOnTaskId,
    this.waitGone,
    this.needsYouIds = const [],
    this.safeguardCount = 0,
    this.routineCount = 0,
    this.reportOnly = false,
    this.draft,
    this.digest,
    this.summaryHash = 0,
    this.answeredAt,
    this.changes,
  });

  final String id;
  final String title;
  final String short;
  final LeadTaskState state;
  final int order;
  final List<String> areas;

  /// When the user asked for the task.
  final int asked;

  /// The task card's anchor in the chat.
  final String firstMessageId;
  final String firstWords;

  /// When the task became done or cancelled.
  final int? finishedAt;

  /// When the bridge will close this finished task by itself. Null when it
  /// never will, or while something on the task still waits for an answer.
  final int? closesAt;

  /// Goals done, and goals counted.
  final int n;
  final int m;
  final List<LeadGoalModel> goals;
  final LeadNowModel? now;
  final LeadHoldModel? hold;
  final bool busy;
  final int? lastActivityAt;
  final String? doneSummary;
  final bool doneWithoutProof;

  /// Tasks that must be done before this one starts.
  final List<String> afterTaskIds;

  /// The newest held agent question, which the Lead sees before the owner.
  final LeadQuestionWithLead? questionWithLead;

  /// The new branch the task's agent works on, when the owner asked for one.
  final String? newBranch;

  /// Set once the Lead proved the agent opened a pull request.
  final LeadTaskPr? pr;
  final LeadWakeModel? wake;

  /// The agent works in the user's own project folder and changes nothing.
  final bool noBranch;
  final LeadHandOverModel? handOver;

  /// The issue the task's to-do came from.
  final LeadTodoLink? link;

  /// Why the user holds this task, present only while it is paused.
  final String? waitingOn;

  /// The task a paused task waits for, when one was named.
  final String? waitingOnTaskId;

  /// Set when the task waits on one that was cancelled or removed, so the wait
  /// cannot end by itself; no title when the bridge no longer has that task.
  final ({String? title})? waitGone;
  final List<String> needsYouIds;
  final int safeguardCount;
  final int routineCount;
  final bool reportOnly;

  /// Set only while [state] is [LeadTaskState.draft].
  final LeadTaskDetailModel? draft;

  /// Fingerprint of a draft as the owner sees it; sent back with a start.
  final String? digest;

  /// Hash of the raw task map, so a detail fetch can key on whether this
  /// task's summary changed rather than on every state frame.
  final int summaryHash;

  /// When the answer the bridge keeps for this task was last written.
  final int? answeredAt;

  final LeadTaskChanges? changes;

  /// A report is kept for this task. A follow-up reopens the task and leaves the
  /// earlier one readable meanwhile.
  bool get hasReport => answeredAt != null;

  /// The report is an answer: the task ran without a branch, so there is nothing
  /// to review but what it says.
  bool get hasAnswer => hasReport && noBranch;

  /// Finished with an answer to read rather than work to review.
  bool get isAnswered => state == LeadTaskState.done && hasAnswer;

  /// A finished goal merged the work.
  bool get merged =>
      goals.any((g) => g.isMerge && g.state == LeadGoalState.done);

  bool get changedNothing => changes?.files == 0;

  /// Where the task's work is once it finished, as far as the task itself says.
  LeadWorkPlace get workPlace => pr != null
      ? LeadWorkPlace.pullRequest
      : merged
      ? LeadWorkPlace.merged
      : changedNothing
      ? LeadWorkPlace.nothingChanged
      : isAnswered
      ? LeadWorkPlace.answer
      : noBranch
      ? LeadWorkPlace.projectFolder
      : LeadWorkPlace.branch;

  /// The branch a draft's agent will work from; a started task's frame does
  /// not carry it.
  String? get baseBranch => draft?.base?.branch;

  static LeadTaskModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final short = json['short'];
    final state = json['state'];
    final order = _int(json['order']);
    final goals = json['goals'];
    if (id is! String ||
        title is! String ||
        short is! String ||
        state is! String ||
        order == null ||
        goals is! List) {
      return null;
    }
    final firstWords = _str(json['firstWords']) ?? '';
    final needsYouIds = _strings(json['needsYouIds']);
    final summaryHash = const DeepCollectionEquality().hash(json);

    if (state == 'draft') {
      final draft = LeadTaskDetailModel.fromJson(json);
      if (draft == null) return null;
      final live = [
        for (final g in draft.goals)
          if (g.state != LeadGoalState.dropped) g,
      ];
      return LeadTaskModel(
        id: id,
        title: title,
        short: short,
        state: LeadTaskState.draft,
        order: order,
        areas: draft.areas,
        asked: draft.createdAt,
        firstMessageId: draft.firstMessageId,
        firstWords: firstWords,
        finishedAt: draft.finishedAt,
        n: 0,
        m: live.length,
        goals: draft.goals,
        now: draft.now,
        hold: draft.hold,
        busy: draft.busy,
        lastActivityAt: draft.lastActivityAt,
        doneSummary: draft.doneSummary,
        doneWithoutProof: draft.doneWithoutProof,
        afterTaskIds: draft.afterTaskIds,
        newBranch: draft.newBranch,
        pr: draft.pr,
        wake: draft.wake,
        noBranch: draft.noBranch,
        handOver: draft.handOver,
        link: draft.link,
        waitingOn: draft.waitingOn,
        waitingOnTaskId: draft.waitingOnTaskId,
        needsYouIds: needsYouIds,
        reportOnly:
            live.isNotEmpty &&
            live.every((g) => g.proofKind == LeadProofKind.report),
        draft: draft,
        digest: _str(json['digest']),
        summaryHash: summaryHash,
        answeredAt: draft.answeredAt,
        changes: LeadTaskChanges.parse(json['changes']),
      );
    }

    final firstMessageId = json['firstMessageId'];
    if (firstMessageId is! String) return null;
    final now = json['now'];
    final hold = json['hold'];
    final questionWithLead = json['questionWithLead'];
    final wake = json['wake'];
    final waitGone = json['waitGone'];
    return LeadTaskModel(
      id: id,
      title: title,
      short: short,
      state: LeadTaskState.fromWire(state),
      order: order,
      areas: _strings(json['areas']),
      asked: _int(json['asked']) ?? 0,
      firstMessageId: firstMessageId,
      firstWords: firstWords,
      finishedAt: _int(json['finishedAt']),
      closesAt: _int(json['closesAt']),
      n: _int(json['n']) ?? 0,
      m: _int(json['m']) ?? 0,
      goals: _list(goals, LeadGoalModel.fromJson),
      now: now is Map<String, dynamic> ? LeadNowModel.fromJson(now) : null,
      hold: hold is Map<String, dynamic> ? LeadHoldModel.fromJson(hold) : null,
      busy: json['busy'] == true,
      lastActivityAt: _int(json['lastActivityAt']),
      doneSummary: _str(json['doneSummary']),
      doneWithoutProof: _bool(json['doneWithoutProof']),
      afterTaskIds: _strings(json['afterTaskIds']),
      questionWithLead: questionWithLead is Map<String, dynamic>
          ? LeadQuestionWithLead.fromJson(questionWithLead)
          : null,
      newBranch: _newBranchName(json['newBranch']),
      pr: LeadTaskPr.parse(json['pr']),
      wake: wake is Map<String, dynamic> ? LeadWakeModel.fromJson(wake) : null,
      noBranch: json['noBranch'] == true,
      handOver: LeadHandOverModel.parse(json['handOver']),
      link: LeadTodoLink.parse(json['link']),
      waitingOn: _str(json['waitingOn']),
      waitingOnTaskId: _str(json['waitingOnTaskId']),
      waitGone: waitGone is Map<String, dynamic>
          ? (title: _str(waitGone['title']))
          : null,
      needsYouIds: needsYouIds,
      safeguardCount: _int(json['safeguardCount']) ?? 0,
      routineCount: _int(json['routineCount']) ?? 0,
      reportOnly: _bool(json['reportOnly']),
      summaryHash: summaryHash,
      // A bridge without `reportAt` keeps reports only for tasks it sends
      // `answeredAt` for.
      answeredAt: _int(json['reportAt']) ?? _int(json['answeredAt']),
      changes: LeadTaskChanges.parse(json['changes']),
    );
  }
}

@immutable
class LeadApprovalModel {
  const LeadApprovalModel({
    required this.id,
    this.taskId,
    this.goalId,
    required this.kind,
    required this.command,
    this.hard = false,
    this.risk,
    this.workerId,
    required this.createdAt,
    required this.state,
    this.answeredAt,
    this.answeredBy,
  });

  final String id;

  /// Null for a `lead_prompt`: the Lead's own request belongs to no task.
  final String? taskId;
  final String? goalId;
  final LeadApprovalKind kind;
  final String command;
  final bool hard;
  final String? risk;
  final String? workerId;
  final int createdAt;
  final LeadApprovalState state;
  final int? answeredAt;

  /// `app`.
  final String? answeredBy;

  static LeadApprovalModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final taskId = json['taskId'];
    final kind = json['kind'];
    final command = json['command'];
    final createdAt = _int(json['createdAt']);
    final state = json['state'];
    if (id is! String ||
        (taskId != null && taskId is! String) ||
        kind is! String ||
        command is! String ||
        createdAt == null ||
        state is! String) {
      return null;
    }
    return LeadApprovalModel(
      id: id,
      taskId: taskId as String?,
      goalId: _str(json['goalId']),
      kind: LeadApprovalKind.fromWire(kind),
      command: command,
      hard: json['hard'] == true,
      risk: _str(json['risk']),
      workerId: _str(json['workerId']),
      createdAt: createdAt,
      state: LeadApprovalState.fromWire(state),
      answeredAt: _int(json['answeredAt']),
      answeredBy: _str(json['answeredBy']),
    );
  }
}

@immutable
class LeadQuestionOption {
  const LeadQuestionOption({
    required this.id,
    required this.label,
    this.description,
  });

  final String id;
  final String label;
  final String? description;
}

/// A question a worker asked, which only the owner answers.
@immutable
class LeadWorkerQuestionModel {
  const LeadWorkerQuestionModel({
    required this.questionId,
    required this.kind,
    required this.prompt,
    this.isSecret = false,
    this.options = const [],
    this.more = 0,
  });

  final String questionId;
  final LeadQuestionKind kind;
  final String prompt;
  final bool isSecret;
  final List<LeadQuestionOption> options;

  /// Options the worker offered beyond those carried here.
  final int more;

  static LeadWorkerQuestionModel? fromJson(Map<String, dynamic> json) {
    final questionId = json['questionId'];
    final prompt = json['prompt'];
    if (questionId is! String || prompt is! String) return null;
    final options = <LeadQuestionOption>[];
    final raw = json['options'];
    if (raw is List) {
      for (final o in raw) {
        if (o is! Map<String, dynamic>) continue;
        final option = _option(o);
        if (option != null) options.add(option);
      }
    }
    return LeadWorkerQuestionModel(
      questionId: questionId,
      kind: LeadQuestionKind.fromWire(_str(json['kind'])),
      prompt: prompt,
      isSecret: _bool(json['isSecret']),
      options: options,
      more: _int(json['more']) ?? 0,
    );
  }

  static LeadQuestionOption? _option(Map<String, dynamic> json) {
    final id = json['id'];
    final label = json['label'];
    if (id is! String || label is! String) return null;
    return LeadQuestionOption(
      id: id,
      label: label,
      description: _str(json['description']),
    );
  }
}

@immutable
class LeadNeedsYouModel {
  const LeadNeedsYouModel({
    required this.id,
    this.taskId,
    this.goalId,
    required this.kind,
    this.approvalId,
    this.workerId,
    required this.since,
    this.detail = const {},
    this.question,
    this.resolvedAt,
    this.waitsOn = LeadWaitsOn.user,
    this.leadSeenAt,
    this.plain,
    this.answeredBy,
    this.leadAnswer,
    this.handedReason,
    this.ask,
  });

  final String id;

  /// Null for an item about the Lead itself.
  final String? taskId;
  final String? goalId;
  final LeadNeedsYouKind kind;
  final String? approvalId;
  final String? workerId;
  final int since;

  /// Strings, numbers and booleans only.
  final Map<String, Object> detail;

  /// Set for a [LeadNeedsYouKind.workerQuestion].
  final LeadWorkerQuestionModel? question;
  final int? resolvedAt;

  /// A row held for the Lead is never a card for the owner.
  final LeadWaitsOn waitsOn;

  /// When the report carrying this question reached the Lead.
  final int? leadSeenAt;

  /// The Lead's plain-terms rewrite of [question].
  final LeadPlainQuestionModel? plain;
  final LeadAnsweredBy? answeredBy;
  final LeadAnswerSummary? leadAnswer;
  final LeadHandedReason? handedReason;

  /// Set for a [LeadNeedsYouKind.leadQuestion].
  final LeadLeadQuestionModel? ask;

  static LeadNeedsYouModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final kind = json['kind'];
    final since = _int(json['since']);
    if (id is! String || kind is! String || since == null) return null;
    final rawDetail = json['detail'];
    final question = json['question'];
    final plain = json['plain'];
    final leadAnswer = json['leadAnswer'];
    final ask = json['ask'];
    return LeadNeedsYouModel(
      id: id,
      taskId: _str(json['taskId']),
      goalId: _str(json['goalId']),
      kind: LeadNeedsYouKind.fromWire(kind),
      approvalId: _str(json['approvalId']),
      workerId: _str(json['workerId']),
      since: since,
      detail: {
        if (rawDetail is Map)
          for (final e in rawDetail.entries)
            if (e.key is String &&
                (e.value is String || e.value is num || e.value is bool))
              e.key as String: e.value as Object,
      },
      question: question is Map<String, dynamic>
          ? LeadWorkerQuestionModel.fromJson(question)
          : null,
      resolvedAt: _int(json['resolvedAt']),
      waitsOn: LeadWaitsOn.fromWire(_str(json['waitsOn'])),
      leadSeenAt: _int(json['leadSeenAt']),
      plain: plain is Map<String, dynamic>
          ? LeadPlainQuestionModel.fromJson(plain)
          : null,
      answeredBy: json['answeredBy'] is String
          ? LeadAnsweredBy.fromWire(json['answeredBy'] as String)
          : null,
      leadAnswer: leadAnswer is Map<String, dynamic>
          ? LeadAnswerSummary.fromJson(leadAnswer)
          : null,
      handedReason: json['handedReason'] is String
          ? LeadHandedReason.fromWire(json['handedReason'] as String)
          : null,
      ask: ask is Map<String, dynamic> ? LeadLeadQuestionModel.fromJson(ask) : null,
    );
  }
}

@immutable
class LeadWorkerExit {
  const LeadWorkerExit({this.code, this.during});

  final int? code;
  final String? during;
}

@immutable
class LeadWorkerModel {
  const LeadWorkerModel({
    required this.sessionId,
    required this.taskId,
    required this.tool,
    this.branch,
    required this.checkoutKind,
    required this.running,
    required this.wantRunning,
    required this.inControl,
    this.inControlSince,
    this.inControlByTyping = false,
    this.exited,
    this.handedOver = false,
  });

  final String sessionId;
  final String taskId;
  final String tool;
  final String? branch;
  final String checkoutKind;
  final bool running;
  final bool wantRunning;
  final bool inControl;
  final int? inControlSince;

  /// The owner took control by typing into the worker, not by stepping in.
  final bool inControlByTyping;
  final LeadWorkerExit? exited;

  /// The user's own session, not one the Lead made.
  final bool handedOver;

  /// It works in the user's project folder and not in a copy.
  bool get inProjectFolder => checkoutKind == 'project';

  static LeadWorkerModel? fromJson(Map<String, dynamic> json) {
    final sessionId = json['sessionId'];
    final taskId = json['taskId'];
    final tool = json['tool'];
    final checkoutKind = json['checkoutKind'];
    final running = json['running'];
    final wantRunning = json['wantRunning'];
    final inControl = json['inControl'];
    if (sessionId is! String ||
        taskId is! String ||
        tool is! String ||
        checkoutKind is! String ||
        running is! bool ||
        wantRunning is! bool ||
        inControl is! bool) {
      return null;
    }
    final exited = json['exited'];
    return LeadWorkerModel(
      sessionId: sessionId,
      taskId: taskId,
      tool: tool,
      branch: _str(json['branch']),
      checkoutKind: checkoutKind,
      running: running,
      wantRunning: wantRunning,
      inControl: inControl,
      inControlSince: _int(json['inControlSince']),
      inControlByTyping: json['inControlVia'] == 'typed',
      handedOver: _bool(json['handedOver']),
      exited: exited is Map
          ? LeadWorkerExit(
              code: _int(exited['code']),
              during: _str(exited['during']),
            )
          : null,
    );
  }
}

@immutable
class LeadUserMessageModel {
  const LeadUserMessageModel({
    required this.id,
    required this.at,
    this.taskId,
    this.binding,
    required this.via,
    required this.preview,
    this.triage,
    this.alsoTaskIds = const [],
    this.answerTo,
    this.handOver,
  });

  final String id;
  final int at;
  final String? taskId;

  /// `explicit`, `lead` or `user_rebind`; null while the message is unbound.
  final String? binding;
  final String via;
  final String preview;

  /// How the Lead read the message; null until it did.
  final LeadMessageTriageModel? triage;

  /// Further tasks that cite this message; the primary stays in [taskId].
  final List<String> alsoTaskIds;

  /// Set on an answer row: the question it replies to.
  final LeadAnswerTo? answerTo;

  /// The session the user attached to this message.
  final ({String sessionId, String name})? handOver;

  LeadMessageVia get viaKind => LeadMessageVia.fromWire(via);

  static LeadUserMessageModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final at = _int(json['at']);
    final via = json['via'];
    final preview = json['preview'];
    if (id is! String || at == null || via is! String || preview is! String) {
      return null;
    }
    final triage = json['triage'];
    final answerTo = json['answerTo'];
    final handOver = json['handOver'];
    final handOverId = handOver is Map ? _str(handOver['sessionId']) : null;
    final handOverName = handOver is Map ? _str(handOver['name']) : null;
    return LeadUserMessageModel(
      id: id,
      at: at,
      taskId: _str(json['taskId']),
      binding: _str(json['binding']),
      via: via,
      preview: preview,
      triage: triage is Map<String, dynamic>
          ? LeadMessageTriageModel.fromJson(triage)
          : null,
      alsoTaskIds: _strings(json['alsoTaskIds']),
      answerTo: answerTo is Map<String, dynamic>
          ? LeadAnswerTo.fromJson(answerTo)
          : null,
      handOver: handOverId == null || handOverName == null
          ? null
          : (sessionId: handOverId, name: handOverName),
    );
  }
}

/// A full `lead:state` frame body. Every frame replaces the previous one.
@immutable
class LeadStateModel {
  const LeadStateModel({
    required this.projectId,
    required this.at,
    this.storeUnreadable = false,
    this.storeWriteFailing = false,
    this.lead,
    this.tasks = const [],
    this.approvals = const [],
    this.needsYou = const [],
    this.workers = const [],
    this.userMessages = const [],
    required this.quiet,
    this.leadAnswers = const [],
    this.decisions = const [],
    this.todos = const LeadTodosModel(),
    this.doneCount,
  });

  final String projectId;
  final int at;
  final bool storeUnreadable;
  final bool storeWriteFailing;
  final LeadRunModel? lead;
  final List<LeadTaskModel> tasks;
  final List<LeadApprovalModel> approvals;
  final List<LeadNeedsYouModel> needsYou;
  final List<LeadWorkerModel> workers;
  final List<LeadUserMessageModel> userMessages;
  final bool quiet;

  /// Answers the Lead gave to agent questions, newest window only.
  final List<LeadAnswerSummary> leadAnswers;
  final List<LeadDecisionModel> decisions;
  final LeadTodosModel todos;

  /// Rows in the bridge's record of closed tasks, which are not in [tasks].
  /// Null for a bridge that keeps no such record.
  final int? doneCount;

  bool get isOpen => lead != null && lead!.status != LeadRunStatus.closed;

  LeadTaskModel? taskById(String id) {
    for (final t in tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  LeadDecisionModel? decisionById(String id) =>
      decisions.firstWhereOrNull((d) => d.id == id);

  LeadTodoItemModel? todoById(String id) =>
      todos.items.firstWhereOrNull((i) => i.id == id);

  LeadUserMessageModel? userMessageById(String id) =>
      userMessages.firstWhereOrNull((m) => m.id == id);

  /// The short name of a task or to-do. A confirmed to-do is cited by id like a
  /// task but travels only in the to-do list, so the name is looked up in both.
  String? shortNameOf(String id) {
    final t = taskById(id);
    if (t != null) return t.short.isEmpty ? t.title : t.short;
    final i = todoById(id);
    if (i != null) return i.short.isEmpty ? i.title : i.short;
    return null;
  }

  /// Live decisions a task carries.
  List<LeadDecisionModel> liveFor(String taskId) => [
    for (final d in decisions)
      if (d.scope == LeadDecisionScope.task && d.taskId == taskId && d.isLive) d,
  ];

  /// Decisions of a task that were replaced, undone or dropped.
  List<LeadDecisionModel> endedFor(String taskId) => [
    for (final d in decisions)
      if (d.scope == LeadDecisionScope.task && d.taskId == taskId && !d.isLive) d,
  ];

  /// Live decisions about how the Lead reports to the user.
  List<LeadDecisionModel> get leadLive => [
    for (final d in decisions)
      if (d.scope == LeadDecisionScope.lead && d.isLive) d,
  ];

  List<LeadDecisionModel> get leadEnded => [
    for (final d in decisions)
      if (d.scope == LeadDecisionScope.lead && !d.isLive) d,
  ];

  List<LeadDecisionModel> get projectLive => [
    for (final d in decisions)
      if (d.scope == LeadDecisionScope.project && d.isLive) d,
  ];

  List<LeadDecisionModel> get projectEnded => [
    for (final d in decisions)
      if (d.scope == LeadDecisionScope.project && !d.isLive) d,
  ];

  /// Live task decisions no task has taken on yet.
  List<LeadDecisionModel> get unused => [
    for (final d in decisions)
      if (d.scope == LeadDecisionScope.task && d.taskId == null && d.isLive) d,
  ];

  LeadWorkerModel? workerBySession(String sessionId) {
    for (final w in workers) {
      if (w.sessionId == sessionId) return w;
    }
    return null;
  }

  static LeadStateModel? fromJson(Map<String, dynamic> json) {
    final projectId = json['projectId'];
    final at = _int(json['at']);
    final tasks = json['tasks'];
    final quiet = json['quiet'];
    if (projectId is! String || at == null || tasks is! List || quiet is! bool) {
      return null;
    }
    final lead = json['lead'];
    final todos = json['todos'];
    return LeadStateModel(
      projectId: projectId,
      at: at,
      storeUnreadable: _bool(json['storeUnreadable']),
      storeWriteFailing: _bool(json['storeWriteFailing']),
      lead: lead is Map<String, dynamic> ? LeadRunModel.fromJson(lead) : null,
      tasks: _list(tasks, LeadTaskModel.fromJson),
      approvals: _list(json['approvals'], LeadApprovalModel.fromJson),
      needsYou: _list(json['needsYou'], LeadNeedsYouModel.fromJson),
      workers: _list(json['workers'], LeadWorkerModel.fromJson),
      userMessages: _list(json['userMessages'], LeadUserMessageModel.fromJson),
      quiet: quiet,
      leadAnswers: _list(json['leadAnswers'], LeadAnswerSummary.fromStateJson),
      decisions: _list(json['decisions'], LeadDecisionModel.fromJson),
      todos: todos is Map<String, dynamic>
          ? (LeadTodosModel.fromJson(todos) ?? const LeadTodosModel())
          : const LeadTodosModel(),
      doneCount: _int(json['doneCount']),
    );
  }
}

/// Who marked a finished task done.
enum LeadClosedBy {
  user('user'),
  timer('timer');

  const LeadClosedBy(this.wire);
  final String wire;

  static LeadClosedBy? fromWire(Object? s) =>
      values.firstWhereOrNull((v) => v.wire == s);
}

/// One closed task from the bridge's record. The task itself is gone from the
/// state frame, so this is all there is to show for it.
@immutable
class LeadDoneRecord {
  const LeadDoneRecord({
    required this.id,
    required this.title,
    this.summary,
    this.cancelled = false,
    this.takenBack = false,
    this.handedOver = false,
    required this.finishedAt,
    required this.closedAt,
    this.closedBy,
    this.n = 0,
    this.m = 0,
    this.branches = const [],
    this.copiesKept = 0,
    this.mergedInto = const [],
    this.pr,
    this.noBranch = false,
    this.answer = false,
    this.changes,
  });

  final String id;
  final String title;
  final String? summary;
  final bool cancelled;

  /// Cancelled because the user took the session back.
  final bool takenBack;

  /// The task worked in a session of the user's own.
  final bool handedOver;
  final int finishedAt;
  final int closedAt;

  /// Null when the bridge does not know.
  final LeadClosedBy? closedBy;

  /// Goals done, and goals counted.
  final int n;
  final int m;

  /// Branches that still held the work when the task closed.
  final List<String> branches;

  /// Copies the close left on disk.
  final int copiesKept;

  /// Where merge goals landed the work.
  final List<String> mergedInto;
  final String? pr;

  /// The task worked in the user's own project folder and never had a copy.
  final bool noBranch;

  /// The bridge still keeps the task's answer.
  final bool answer;

  final LeadTaskChanges? changes;

  /// Its branches hold nothing of its own. False while that is not known.
  bool get changedNothing =>
      changes?.files == 0 && mergedInto.isEmpty && pr == null;

  LeadDoneRecord withCopiesKept(int copiesKept) => LeadDoneRecord(
    id: id,
    title: title,
    summary: summary,
    cancelled: cancelled,
    takenBack: takenBack,
    handedOver: handedOver,
    finishedAt: finishedAt,
    closedAt: closedAt,
    closedBy: closedBy,
    n: n,
    m: m,
    branches: branches,
    copiesKept: copiesKept,
    mergedInto: mergedInto,
    pr: pr,
    noBranch: noBranch,
    answer: answer,
    changes: changes,
  );

  static LeadDoneRecord? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final state = json['state'];
    final finishedAt = _int(json['finishedAt']);
    final closedAt = _int(json['closedAt']);
    if (id is! String ||
        title is! String ||
        (state != 'done' && state != 'cancelled') ||
        finishedAt == null ||
        closedAt == null) {
      return null;
    }
    return LeadDoneRecord(
      id: id,
      title: title,
      summary: _str(json['summary']),
      cancelled: state == 'cancelled',
      takenBack: state == 'cancelled' && json['takenBack'] == true,
      handedOver: json['handedOver'] == true,
      finishedAt: finishedAt,
      closedAt: closedAt,
      closedBy: LeadClosedBy.fromWire(json['closedBy']),
      n: _int(json['n']) ?? 0,
      m: _int(json['m']) ?? 0,
      branches: _strings(json['branches']),
      copiesKept: _int(json['copiesKept']) ?? 0,
      mergedInto: _strings(json['mergedInto']),
      pr: _str(json['pr']),
      noBranch: json['noBranch'] == true,
      answer: json['answer'] == true,
      changes: LeadTaskChanges.parse(json['changes']),
    );
  }
}

/// A `list_done` result: rows newest first, and how many the record holds.
@immutable
class LeadDonePage {
  const LeadDonePage({required this.rows, required this.total});

  final List<LeadDoneRecord> rows;
  final int total;

  static LeadDonePage? fromJson(Map<String, dynamic> json) {
    final rows = json['rows'];
    final total = _int(json['total']);
    if (rows is! List || total == null) return null;
    return LeadDonePage(
      rows: _list(rows, LeadDoneRecord.fromJson),
      total: total,
    );
  }
}

/// A goal an answer settled, titled as it was then.
typedef LeadAnswerGoal = ({String id, String title});

/// One report that proved goals of a task.
@immutable
class LeadAnswer {
  const LeadAnswer({
    required this.goals,
    required this.text,
    this.at,
    this.endCut = false,
  });

  final List<LeadAnswerGoal> goals;

  /// The agent's own Markdown.
  final String text;

  /// When the agent sent the report; null when the bridge did not note it.
  final int? at;

  /// The end was too long for the bridge to keep.
  final bool endCut;

  static LeadAnswer? fromJson(Map<String, dynamic> json) {
    final text = json['text'];
    if (text is! String || text.trim().isEmpty) return null;
    return LeadAnswer(
      goals: _list(json['goals'], (g) {
        final id = g['id'];
        final title = g['title'];
        return id is String && title is String ? (id: id, title: title) : null;
      }),
      text: text,
      at: _int(json['at']),
      endCut: json['endCut'] == true,
    );
  }
}

/// A `get_answer` result, in the order the goals were proved.
@immutable
class LeadAnswers {
  const LeadAnswers({required this.answers, this.olderDropped = false});

  final List<LeadAnswer> answers;

  /// The report the agent sent last. A goal proved late can cite an earlier
  /// report, so the last in the list is only the best guess without the times.
  LeadAnswer get newest => answers.reduce(
    (a, b) => (a.at ?? 0) > (b.at ?? a.at ?? 0) ? a : b,
  );

  /// Older answers went to make room.
  final bool olderDropped;

  static LeadAnswers? fromJson(Map<String, dynamic> json) {
    final answers = json['answers'];
    if (answers is! List) return null;
    return LeadAnswers(
      answers: _list(answers, LeadAnswer.fromJson),
      olderDropped: json['olderDropped'] == true,
    );
  }
}

/// Why a closed task's copy is still on disk.
enum LeadKeptCopyReason {
  uncommitted('uncommitted'),
  noBranch('no_branch'),
  unowned('unowned'),
  unreadable('unreadable'),
  missing('missing'),
  held('held'),

  /// Nothing would be lost, so Antgrid removes it by itself.
  free('free'),
  unknown('unknown');

  const LeadKeptCopyReason(this.wire);
  final String wire;

  static LeadKeptCopyReason fromWire(Object? v) =>
      values.firstWhere((e) => e.wire == v, orElse: () => unknown);
}

/// One copy from `list_kept_copies`.
@immutable
class LeadKeptCopy {
  const LeadKeptCopy({
    required this.copyId,
    required this.path,
    this.branch,
    required this.reason,
    this.changedFiles,
    this.looseCommit,
    this.inUse = false,
    this.removable = false,
    required this.seen,
  });

  final String copyId;
  final String path;
  final String? branch;
  final LeadKeptCopyReason reason;

  /// Files with uncommitted changes, untracked ones included.
  final int? changedFiles;

  /// The latest commit, when no branch has it.
  final String? looseCommit;
  final bool inUse;
  final bool removable;

  /// The state of the folder these facts describe; removal sends it back.
  final String seen;

  static LeadKeptCopy? fromJson(Map<String, dynamic> json) {
    final copyId = json['copyId'];
    final path = json['path'];
    final seen = json['seen'];
    if (copyId is! String || path is! String || seen is! String) return null;
    return LeadKeptCopy(
      copyId: copyId,
      path: path,
      branch: _str(json['branch']),
      reason: LeadKeptCopyReason.fromWire(json['reason']),
      changedFiles: _int(json['changedFiles']),
      looseCommit: _str(json['looseCommit']),
      inUse: json['inUse'] == true,
      removable: json['removable'] == true,
      seen: seen,
    );
  }
}

/// A `list_kept_copies` result.
@immutable
class LeadKeptCopies {
  const LeadKeptCopies({required this.copies});

  final List<LeadKeptCopy> copies;

  static LeadKeptCopies? fromJson(Map<String, dynamic> json) {
    final copies = json['copies'];
    if (copies is! List) return null;
    return LeadKeptCopies(copies: _list(copies, LeadKeptCopy.fromJson));
  }
}

@immutable
class LeadKeptTask {
  const LeadKeptTask({
    required this.taskId,
    required this.title,
    this.branches = const [],
  });

  final String taskId;
  final String title;
  final List<String> branches;

  static LeadKeptTask? fromJson(Map<String, dynamic> json) {
    final taskId = json['taskId'];
    final title = json['title'];
    if (taskId is! String || title is! String) return null;
    return LeadKeptTask(
      taskId: taskId,
      title: title,
      branches: _strings(json['branches']),
    );
  }
}

/// The body of a `lead:notice` frame.
sealed class LeadNotice {
  const LeadNotice();

  /// Parses the notice object itself, not the frame around it. An unknown kind
  /// is null so a newer bridge's notice is dropped rather than misread.
  static LeadNotice? fromJson(Map<String, dynamic> json) {
    switch (json['kind']) {
      case 'closed':
        final kept = json['kept'];
        if (kept is! List) return null;
        return LeadClosedNotice(kept: _list(kept, LeadKeptTask.fromJson));
      default:
        return null;
    }
  }
}

final class LeadClosedNotice extends LeadNotice {
  const LeadClosedNotice({required this.kept});

  final List<LeadKeptTask> kept;
}
