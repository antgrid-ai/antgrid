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

List<String> _evidenceIds(Object? raw) => [
  if (raw is List)
    for (final r in raw)
      if (r is Map && r['evidenceId'] is String) r['evidenceId'] as String,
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
  ask('ask'),
  auto('auto'),
  full('full');

  const LeadWorkerMode(this.wire);
  final String wire;

  static LeadWorkerMode? fromWire(Object? s) =>
      values.firstWhereOrNull((v) => v.wire == s);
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

enum LeadProofKind {
  commands('commands'),
  merge('merge'),
  report('report'),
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
  leadRequest('lead_request'),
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
  approvedTask('approved_task'),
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
  stuck('stuck'),
  runaway('runaway'),
  workerExited('worker_exited'),
  noProof('no_proof'),
  leadStopped('lead_stopped'),
  baseBlocked('base_blocked'),
  cancelConfirm('cancel_confirm'),
  cleanupHeld('cleanup_held'),
  finalCheckBlocked('final_check_blocked'),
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
  unknown('unknown');

  const LeadDecisionScope(this.wire);
  final String wire;

  static LeadDecisionScope fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadLandingState {
  open('open'),
  ready('ready'),
  publishing('publishing'),
  published('published'),
  unknown('unknown');

  const LeadLandingState(this.wire);
  final String wire;

  static LeadLandingState fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

enum LeadBacklogSource {
  user('user'),
  agent('agent'),
  lead('lead'),
  unknown('unknown');

  const LeadBacklogSource(this.wire);
  final String wire;

  static LeadBacklogSource fromWire(String? s) => values.firstWhere(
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
  createPr('create_pr'),
  unknown('unknown');

  const LeadMessageVia(this.wire);
  final String wire;

  static LeadMessageVia fromWire(String? s) => values.firstWhere(
    (v) => v.wire == s && v != unknown,
    orElse: () => unknown,
  );
}

@immutable
class LeadRunModel {
  const LeadRunModel({
    required this.sessionId,
    required this.tool,
    required this.status,
    required this.concurrency,
    this.since,
    this.workerMode,
  });

  final String sessionId;
  final String tool;
  final LeadRunStatus status;
  final int concurrency;
  final int? since;

  /// Null when the bridge sent nothing or a value this app does not know, so
  /// the picker hides rather than guesses.
  final LeadWorkerMode? workerMode;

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
      since: _int(json['since']),
      workerMode: LeadWorkerMode.fromWire(json['workerMode']),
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

/// One goal, in either wire shape: the summary a started task carries in a
/// `lead:state` frame (`proofKind`, `fresh`) or the full goal of a draft and of
/// a `get_task` result (`proof`, quote, evidence ids, and so on).
@immutable
class LeadGoalModel {
  const LeadGoalModel({
    required this.id,
    required this.title,
    required this.ref,
    required this.state,
    required this.proofKind,
    this.fresh = false,
    this.quote,
    this.sourceMessageId,
    this.addedAt,
    this.addedAfterStart = false,
    this.dependsOn = const [],
    this.proofCommands = const [],
    this.doneAt,
    this.proofLine,
    this.evidence = const [],
    this.citation,
    this.waived = false,
    this.reopenedAt,
    this.proofRunning = false,
    this.replacedBy,
    this.replaces,
    this.assumed,
  });

  final String id;
  final String title;
  final String ref;
  final LeadGoalState state;
  final LeadProofKind proofKind;
  final bool fresh;
  final String? quote;
  final String? sourceMessageId;
  final int? addedAt;
  final bool addedAfterStart;
  final List<String> dependsOn;
  final List<String> proofCommands;
  final int? doneAt;
  final String? proofLine;
  final List<String> evidence;
  final String? citation;
  final bool waived;
  final int? reopenedAt;
  final bool proofRunning;
  final String? replacedBy;
  final String? replaces;

  /// How the Lead read an unclear ask; display only.
  final String? assumed;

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
      fresh: _bool(json['fresh']),
      quote: _str(json['quote']),
      sourceMessageId: _str(json['sourceMessageId']),
      addedAt: _int(json['addedAt']),
      addedAfterStart: _bool(json['addedAfterStart']),
      dependsOn: _strings(json['dependsOn']),
      proofCommands: proof is Map ? _strings(proof['commands']) : const [],
      doneAt: _int(json['doneAt']),
      proofLine: _str(json['proofLine']),
      evidence: _evidenceIds(json['evidence']),
      citation: _str(json['citation']),
      waived: _bool(json['waived']),
      reopenedAt: _int(json['reopenedAt']),
      proofRunning: json['proofRun'] is Map,
      replacedBy: _str(json['replacedBy']),
      replaces: _str(json['replaces']),
      assumed: _str(json['assumed']),
    );
  }
}

/// The integration record. The summary a state frame carries holds only
/// [state] and [mergedSha]; the rest arrives with a `get_task` result.
@immutable
class LeadIntegrationModel {
  const LeadIntegrationModel({
    required this.state,
    this.mergedSha,
    this.base,
    this.workerId,
    this.branch,
    this.preMergeBaseSha,
    this.mode,
    this.refusedCode,
    this.partial = false,
    this.at,
    this.finalCheck,
  });

  final String state;
  final String? mergedSha;
  final String? base;
  final String? workerId;
  final String? branch;
  final String? preMergeBaseSha;
  final String? mode;
  final String? refusedCode;
  final bool partial;
  final int? at;

  /// `running`, `passed`, `failed` or `blocked`.
  final String? finalCheck;

  static LeadIntegrationModel? fromJson(Map<String, dynamic> json) {
    final state = json['state'];
    if (state is! String) return null;
    return LeadIntegrationModel(
      state: state,
      mergedSha: _str(json['mergedSha']),
      base: _str(json['base']),
      workerId: _str(json['workerId']),
      branch: _str(json['branch']),
      preMergeBaseSha: _str(json['preMergeBaseSha']),
      mode: _str(json['mode']),
      refusedCode: _str(json['refusedCode']),
      partial: _bool(json['partial']),
      at: _int(json['at']),
      finalCheck: _str(json['finalCheck']),
    );
  }
}

/// The branch a task merges into (or, for a report-only task, works from) and
/// who chose it.
@immutable
class LeadTaskBaseModel {
  const LeadTaskBaseModel({
    required this.branch,
    required this.by,
    required this.at,
    this.quote,
    this.sourceMessageId,
    this.landingId,
    this.from,
  });

  final String branch;

  /// `default`, `lead` or `user`.
  final String by;
  final int at;
  final String? quote;
  final String? sourceMessageId;

  /// The landing the task lands on, when it has one.
  final String? landingId;

  /// The branch the landing is cut from.
  final String? from;

  static LeadTaskBaseModel? fromJson(Map<String, dynamic> json) {
    final branch = json['branch'];
    if (branch is! String) return null;
    return LeadTaskBaseModel(
      branch: branch,
      by: _str(json['by']) ?? 'default',
      at: _int(json['at']) ?? 0,
      quote: _str(json['quote']),
      sourceMessageId: _str(json['sourceMessageId']),
      landingId: _str(json['landingId']),
      from: _str(json['from']),
    );
  }
}

@immutable
class LeadEvidenceModel {
  const LeadEvidenceModel({
    required this.id,
    required this.taskId,
    this.goalId,
    required this.kind,
    this.workerId,
    this.branch,
    required this.sha,
    required this.cleanTree,
    required this.command,
    this.exitCode,
    this.outputTail,
    required this.shell,
    this.summary,
    required this.startedAt,
    required this.finishedAt,
  });

  final String id;
  final String taskId;
  final String? goalId;

  /// `proof` or `final_check`.
  final String kind;
  final String? workerId;
  final String? branch;
  final String sha;
  final bool cleanTree;
  final String command;

  /// Null when the command timed out or was killed.
  final int? exitCode;

  /// Only a `get_evidence` result carries it.
  final String? outputTail;
  final String shell;
  final String? summary;
  final int startedAt;
  final int finishedAt;

  String get sha7 => sha.length > 7 ? sha.substring(0, 7) : sha;

  static LeadEvidenceModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final taskId = json['taskId'];
    final kind = json['kind'];
    final sha = json['sha'];
    final cleanTree = json['cleanTree'];
    final command = json['command'];
    final shell = json['shell'];
    final startedAt = _int(json['startedAt']);
    final finishedAt = _int(json['finishedAt']);
    if (id is! String ||
        taskId is! String ||
        kind is! String ||
        sha is! String ||
        cleanTree is! bool ||
        command is! String ||
        shell is! String ||
        startedAt == null ||
        finishedAt == null) {
      return null;
    }
    return LeadEvidenceModel(
      id: id,
      taskId: taskId,
      goalId: _str(json['goalId']),
      kind: kind,
      workerId: _str(json['workerId']),
      branch: _str(json['branch']),
      sha: sha,
      cleanTree: cleanTree,
      command: command,
      exitCode: _int(json['exitCode']),
      outputTail: _str(json['outputTail']),
      shell: shell,
      summary: _str(json['summary']),
      startedAt: startedAt,
      finishedAt: finishedAt,
    );
  }
}

@immutable
class LeadAllowedCommand {
  const LeadAllowedCommand({
    required this.command,
    required this.sourceMessageId,
    required this.at,
  });

  final String command;
  final String sourceMessageId;
  final int at;

  static LeadAllowedCommand? fromJson(Map<String, dynamic> json) {
    final command = json['command'];
    final sourceMessageId = json['sourceMessageId'];
    final at = _int(json['at']);
    if (command is! String || sourceMessageId is! String || at == null) {
      return null;
    }
    return LeadAllowedCommand(
      command: command,
      sourceMessageId: sourceMessageId,
      at: at,
    );
  }
}

@immutable
class LeadApprovedCommand {
  const LeadApprovedCommand({
    required this.command,
    required this.approvalId,
    required this.at,
    this.once,
  });

  final String command;
  final String approvalId;
  final int at;
  final bool? once;

  static LeadApprovedCommand? fromJson(Map<String, dynamic> json) {
    final command = json['command'];
    final approvalId = json['approvalId'];
    final at = _int(json['at']);
    if (command is! String || approvalId is! String || at == null) return null;
    return LeadApprovedCommand(
      command: command,
      approvalId: approvalId,
      at: at,
      once: json['once'] is bool ? json['once'] as bool : null,
    );
  }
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
class LeadBacklogConfirmed {
  const LeadBacklogConfirmed({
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

  static LeadBacklogConfirmed? fromJson(Map<String, dynamic> json) {
    final at = _int(json['at']);
    final by = json['by'];
    final okMessageId = json['okMessageId'];
    if (at == null || by is! String || okMessageId is! String) return null;
    return LeadBacklogConfirmed(
      at: at,
      by: by,
      planId: _str(json['planId']),
      okMessageId: okMessageId,
    );
  }
}

@immutable
class LeadBacklogNeedsOk {
  const LeadBacklogNeedsOk({
    required this.at,
    required this.reason,
    required this.changeId,
  });

  final int at;
  final String reason;
  final String changeId;

  static LeadBacklogNeedsOk? fromJson(Map<String, dynamic> json) {
    final at = _int(json['at']);
    final reason = json['reason'];
    final changeId = json['changeId'];
    if (at == null || reason is! String || changeId is! String) return null;
    return LeadBacklogNeedsOk(at: at, reason: reason, changeId: changeId);
  }
}

@immutable
class LeadBacklogPendingGoal {
  const LeadBacklogPendingGoal({
    required this.title,
    this.ref,
    required this.text,
    required this.proofKind,
    this.proofCommands = const [],
  });

  final String title;
  final String? ref;
  final String text;
  final LeadProofKind proofKind;
  final List<String> proofCommands;

  static LeadBacklogPendingGoal? fromJson(Map<String, dynamic> json) {
    final title = json['title'];
    final text = json['text'];
    final proof = json['proof'];
    if (title is! String || text is! String || proof is! Map) return null;
    return LeadBacklogPendingGoal(
      title: title,
      ref: _str(json['ref']),
      text: text,
      proofKind: LeadProofKind.fromWire(_str(proof['kind'])),
      proofCommands: _strings(proof['commands']),
    );
  }
}

/// A Lead proposal the owner has not OK'd; it never touches live goals.
@immutable
class LeadBacklogPending {
  const LeadBacklogPending({
    this.title,
    this.short,
    this.goals,
    this.commands,
    this.dropWhy,
  });

  final String? title;
  final String? short;

  /// Null when the proposal leaves the goals as they are; empty clears them.
  final List<LeadBacklogPendingGoal>? goals;

  /// Null when the proposal leaves the commands as they are; empty clears them.
  final List<String>? commands;

  /// Set when the proposal is to drop the item.
  final String? dropWhy;

  static LeadBacklogPending? fromJson(Map<String, dynamic> json) {
    final drop = json['drop'];
    return LeadBacklogPending(
      title: _str(json['title']),
      short: _str(json['short']),
      goals: json['goals'] is List
          ? _list(json['goals'], LeadBacklogPendingGoal.fromJson)
          : null,
      commands: json['commands'] is List ? _strings(json['commands']) : null,
      dropWhy: drop is Map ? _str(drop['why']) : null,
    );
  }
}

@immutable
class LeadBacklogDropped {
  const LeadBacklogDropped({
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

  static LeadBacklogDropped? fromJson(Map<String, dynamic> json) {
    final at = _int(json['at']);
    final by = json['by'];
    if (at == null || by is! String) return null;
    return LeadBacklogDropped(
      at: at,
      by: by,
      userMessageId: _str(json['userMessageId']),
      reason: _str(json['reason']),
      leadSuggested: _str(json['leadSuggested']),
    );
  }
}

@immutable
class LeadBacklogStartedBy {
  const LeadBacklogStartedBy({
    required this.kind,
    this.userMessageId,
    required this.at,
  });

  /// `user`, `keep_going` or `message`.
  final String kind;
  final String? userMessageId;
  final int at;

  static LeadBacklogStartedBy? fromJson(Map<String, dynamic> json) {
    final kind = json['kind'];
    final at = _int(json['at']);
    if (kind is! String || at == null) return null;
    return LeadBacklogStartedBy(
      kind: kind,
      userMessageId: _str(json['userMessageId']),
      at: at,
    );
  }
}

@immutable
class LeadBacklogChange {
  const LeadBacklogChange({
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

  static LeadBacklogChange? fromJson(Map<String, dynamic> json) {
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
    return LeadBacklogChange(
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

/// What the backlog records about a task: where it came from, what it waits on
/// and what the owner has OK'd. A draft carries it without [changes] and
/// [pending].
@immutable
class LeadBacklogMetaModel {
  const LeadBacklogMetaModel({
    required this.source,
    this.fromFile,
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

  final LeadBacklogSource source;
  final String? fromFile;
  final String? foundInTaskId;
  final String? why;
  final bool whyQuoted;
  final String? whyMessageId;
  final LeadBacklogConfirmed? confirmed;

  /// Set while the item is a suggestion nobody added yet.
  final int? suggestedAt;
  final LeadBacklogNeedsOk? needsOk;
  final LeadBacklogPending? pending;
  final bool handPlaced;
  final String? orderNote;
  final LeadBacklogDropped? dropped;
  final LeadBacklogStartedBy? startedBy;
  final List<LeadBacklogChange> changes;

  static LeadBacklogMetaModel? fromJson(Map<String, dynamic> json) {
    final source = LeadBacklogSource.fromWire(_str(json['source']));
    if (source == LeadBacklogSource.unknown) return null;
    final confirmed = json['confirmed'];
    final suggested = json['suggested'];
    final needsOk = json['needsOk'];
    final pending = json['pending'];
    final dropped = json['dropped'];
    final startedBy = json['startedBy'];
    return LeadBacklogMetaModel(
      source: source,
      fromFile: _str(json['fromFile']),
      foundInTaskId: _str(json['foundInTaskId']),
      why: _str(json['why']),
      whyQuoted: _bool(json['whyQuoted']),
      whyMessageId: _str(json['whyMessageId']),
      confirmed: confirmed is Map<String, dynamic>
          ? LeadBacklogConfirmed.fromJson(confirmed)
          : null,
      suggestedAt: suggested is Map ? _int(suggested['at']) : null,
      needsOk: needsOk is Map<String, dynamic>
          ? LeadBacklogNeedsOk.fromJson(needsOk)
          : null,
      pending: pending is Map<String, dynamic>
          ? LeadBacklogPending.fromJson(pending)
          : null,
      handPlaced: _bool(json['handPlaced']),
      orderNote: _str(json['orderNote']),
      dropped: dropped is Map<String, dynamic>
          ? LeadBacklogDropped.fromJson(dropped)
          : null,
      startedBy: startedBy is Map<String, dynamic>
          ? LeadBacklogStartedBy.fromJson(startedBy)
          : null,
      changes: _list(json['changes'], LeadBacklogChange.fromJson),
    );
  }
}

/// A compact backlog row of a `lead:state` frame.
@immutable
class LeadBacklogItemModel {
  const LeadBacklogItemModel({
    required this.id,
    required this.title,
    required this.short,
    required this.position,
    required this.source,
    this.fromFile,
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
  final LeadBacklogSource source;
  final String? fromFile;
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

  static LeadBacklogItemModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final short = json['short'];
    final position = _int(json['position']);
    final source = LeadBacklogSource.fromWire(_str(json['source']));
    if (id is! String ||
        title is! String ||
        short is! String ||
        position == null ||
        source == LeadBacklogSource.unknown) {
      return null;
    }
    final needsOk = json['needsOk'];
    return LeadBacklogItemModel(
      id: id,
      title: title,
      short: short,
      position: position,
      source: source,
      fromFile: _str(json['fromFile']),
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

/// A plan's header. The goals and commands arrive with a `get_plan` result.
@immutable
class LeadPlanHeaderModel {
  const LeadPlanHeaderModel({
    required this.id,
    required this.at,
    required this.status,
    this.sourceLabel = '',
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
      itemCount: _int(json['itemCount']) ?? 0,
      itemTitles: _strings(json['itemTitles']),
      questionIds: _strings(json['questionIds']),
      askedBy: _str(json['askedBy']),
      confirmedAt: _int(json['confirmedAt']),
      answered: _int(json['answered']) ?? 0,
    );
  }
}

/// One line of a change set: what changed in the backlog and why.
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

/// The backlog changes made around one finished task, for the card that says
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

/// The backlog block of a `lead:state` frame.
@immutable
class LeadBacklogModel {
  const LeadBacklogModel({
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
  final List<LeadBacklogItemModel> items;
  final List<LeadPlanHeaderModel> plans;
  final List<LeadLeftOutModel> leftOut;
  final List<LeadChangeSetModel> changeSets;
  final List<LeadDroppedModel> dropped;
  final int droppedCount;
  final String? nextReadyId;

  /// Confirmed items in the order the owner will see them run.
  List<LeadBacklogItemModel> get upNext => [
    for (final i in items)
      if (!i.suggested) i,
  ]..sort((a, b) => a.position.compareTo(b.position));

  List<LeadBacklogItemModel> get suggestions => [
    for (final i in items)
      if (i.suggested) i,
  ];

  /// The newest plan still waiting for the owner's OK.
  LeadPlanHeaderModel? get waitingPlan {
    LeadPlanHeaderModel? newest;
    for (final p in plans) {
      if (p.status != LeadPlanStatus.waiting) continue;
      if (newest == null || p.at >= newest.at) newest = p;
    }
    return newest;
  }

  static LeadBacklogModel? fromJson(Map<String, dynamic> json) {
    return LeadBacklogModel(
      keepGoing: _bool(json['keepGoing']),
      keepGoingWaits: _bool(json['keepGoingWaits']),
      items: _list(json['items'], LeadBacklogItemModel.fromJson),
      plans: _list(json['plans'], LeadPlanHeaderModel.fromJson),
      leftOut: _list(json['leftOut'], LeadLeftOutModel.fromJson),
      changeSets: _list(json['changeSets'], LeadChangeSetModel.fromJson),
      dropped: _list(json['dropped'], LeadDroppedModel.fromJson),
      droppedCount: _int(json['droppedCount']) ?? 0,
      nextReadyId: _str(json['nextReadyId']),
    );
  }
}

@immutable
class LeadLandingPublish {
  const LeadLandingPublish({
    required this.taskId,
    required this.requestedAt,
    this.failedAt,
    this.prUrl,
  });

  final String taskId;
  final int requestedAt;
  final int? failedAt;
  final String? prUrl;

  static LeadLandingPublish? fromJson(Map<String, dynamic> json) {
    final taskId = json['taskId'];
    final requestedAt = _int(json['requestedAt']);
    if (taskId is! String || requestedAt == null) return null;
    return LeadLandingPublish(
      taskId: taskId,
      requestedAt: requestedAt,
      failedAt: _int(json['failedAt']),
      prUrl: _str(json['prUrl']),
    );
  }
}

/// A branch several tasks land on before one pull request.
@immutable
class LeadLandingModel {
  const LeadLandingModel({
    required this.id,
    required this.branch,
    required this.from,
    required this.state,
    this.readyAt,
    this.remote,
    this.taskIds = const [],
    this.landedCount = 0,
    this.publish,
  });

  final String id;
  final String branch;
  final String from;
  final LeadLandingState state;
  final int? readyAt;

  /// Null when the project has no remote.
  final String? remote;

  /// Only tasks that are in the frame.
  final List<String> taskIds;
  final int landedCount;
  final LeadLandingPublish? publish;

  static LeadLandingModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final branch = json['branch'];
    final from = json['from'];
    if (id is! String || branch is! String || from is! String) return null;
    final publish = json['publish'];
    return LeadLandingModel(
      id: id,
      branch: branch,
      from: from,
      state: LeadLandingState.fromWire(_str(json['state'])),
      readyAt: _int(json['readyAt']),
      remote: _str(json['remote']),
      taskIds: _strings(json['taskIds']),
      landedCount: _int(json['landedCount']) ?? 0,
      publish: publish is Map<String, dynamic>
          ? LeadLandingPublish.fromJson(publish)
          : null,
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
    this.proofCommands = const [],
  });

  final String title;
  final String quote;
  final String? userMessageId;
  final LeadProofKind proofKind;
  final List<String> proofCommands;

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
      proofCommands: _strings(proof['commands']),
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
    this.commands = const [],
    this.landsOn,
    this.decisionIds = const [],
  });

  final String title;
  final String short;
  final String? why;
  final String orderNote;

  /// 1-based positions of the plan items this one waits for.
  final List<int> after;
  final List<LeadPlanGoal> goals;
  final List<String> commands;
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
      commands: _strings(json['commands']),
      landsOn: LeadLandsOn.parse(json['landsOn']),
      decisionIds: _strings(json['decisionIds']),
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
  });

  final bool isFile;
  final String? path;
  final List<String> userMessageIds;

  static LeadPlanSource? parse(Object? raw) {
    if (raw is! Map) return null;
    return switch (raw['kind']) {
      'file' => LeadPlanSource(isFile: true, path: _str(raw['path'])),
      'chat' => LeadPlanSource(
        isFile: false,
        userMessageIds: _strings(raw['userMessageIds']),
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
    required this.firstMessageId,
    this.goals = const [],
    this.allowedCommands = const [],
    this.approvedCommands = const [],
    this.now,
    this.lastActivityAt,
    this.afterTaskIds = const [],
    this.backlog,
    this.research = false,
    this.wake,
    this.publishes,
    this.hold,
    this.busy = false,
    this.doneSummary,
    this.doneWithoutProof = false,
    this.mergeAfterDone = false,
    this.integration,
    this.base,
    this.finalCheck = const [],
    this.historyDropped,
    this.safeguards = const [],
    this.firstWords,
    this.needsYouIds = const [],
    this.evidence = const [],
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
  final String firstMessageId;
  final List<LeadGoalModel> goals;
  final List<LeadAllowedCommand> allowedCommands;
  final List<LeadApprovedCommand> approvedCommands;
  final LeadNowModel? now;
  final int? lastActivityAt;

  /// Tasks that must be done before this one starts.
  final List<String> afterTaskIds;
  final LeadBacklogMetaModel? backlog;

  /// A label only: a research task is not enforced to be report-only.
  final bool research;
  final LeadWakeModel? wake;

  /// The landing this task opens a pull request for.
  final String? publishes;
  final LeadHoldModel? hold;

  /// Whether the bridge holds an operation claim on the task. The claim's own
  /// fields are bridge bookkeeping.
  final bool busy;
  final String? doneSummary;
  final bool doneWithoutProof;

  /// A task that finished without a merge was reopened to take one.
  final bool mergeAfterDone;
  final LeadIntegrationModel? integration;
  final LeadTaskBaseModel? base;

  /// The base once a merge has been attempted, else the one chosen for it.
  String? get baseBranch => integration?.base ?? base?.branch;

  /// Evidence ids of the final check, in run order.
  final List<String> finalCheck;
  final int? historyDropped;
  final List<LeadSafeguardModel> safeguards;
  final String? firstWords;
  final List<String> needsYouIds;

  /// Only a `get_task` result carries rows.
  final List<LeadEvidenceModel> evidence;

  List<LeadEvidenceModel> _byIds(List<String> ids) => [
    for (final id in ids)
      for (final e in evidence)
        if (e.id == id) e,
  ];

  List<LeadEvidenceModel> evidenceFor(LeadGoalModel g) => _byIds(g.evidence);

  List<LeadEvidenceModel> get finalCheckEvidence => _byIds(finalCheck);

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
    final integration = json['integration'];
    final base = json['base'];
    final backlog = json['backlog'];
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
      firstMessageId: firstMessageId,
      goals: _list(goals, LeadGoalModel.fromJson),
      allowedCommands: _list(
        json['allowedCommands'],
        LeadAllowedCommand.fromJson,
      ),
      approvedCommands: _list(
        json['approvedCommands'],
        LeadApprovedCommand.fromJson,
      ),
      now: now is Map<String, dynamic> ? LeadNowModel.fromJson(now) : null,
      lastActivityAt: _int(json['lastActivityAt']),
      afterTaskIds: _strings(json['afterTaskIds']),
      backlog: backlog is Map<String, dynamic>
          ? LeadBacklogMetaModel.fromJson(backlog)
          : null,
      research: _bool(json['research']),
      wake: wake is Map<String, dynamic> ? LeadWakeModel.fromJson(wake) : null,
      publishes: _str(json['publishes']),
      hold: hold is Map<String, dynamic> ? LeadHoldModel.fromJson(hold) : null,
      busy: json['busy'] is Map,
      doneSummary: _str(json['doneSummary']),
      doneWithoutProof: _bool(json['doneWithoutProof']),
      mergeAfterDone: json['mergeAfterDone'] is Map,
      integration: integration is Map<String, dynamic>
          ? LeadIntegrationModel.fromJson(integration)
          : null,
      base: base is Map<String, dynamic>
          ? LeadTaskBaseModel.fromJson(base)
          : null,
      finalCheck: _evidenceIds(json['finalCheck']),
      historyDropped: _int(json['historyDropped']),
      safeguards: _list(json['safeguards'], LeadSafeguardModel.fromJson),
      firstWords: _str(json['firstWords']),
      needsYouIds: _strings(json['needsYouIds']),
      evidence: _list(json['evidence'], LeadEvidenceModel.fromJson),
    );
  }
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
    this.n = 0,
    this.m = 0,
    this.goals = const [],
    this.now,
    this.hold,
    this.busy = false,
    this.lastActivityAt,
    this.doneSummary,
    this.doneWithoutProof = false,
    this.integration,
    this.afterTaskIds = const [],
    this.questionWithLead,
    this.research = false,
    this.landingId,
    this.publishes,
    this.wake,
    this.needsYouIds = const [],
    this.safeguardCount = 0,
    this.routineCount = 0,
    this.reportOnly = false,
    this.unmerged = false,
    this.draft,
    this.digest,
    this.summaryHash = 0,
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
  final LeadIntegrationModel? integration;

  /// Tasks that must be done before this one starts.
  final List<String> afterTaskIds;

  /// The newest held agent question, which the Lead sees before the owner.
  final LeadQuestionWithLead? questionWithLead;
  final bool research;
  final String? landingId;
  final String? publishes;
  final LeadWakeModel? wake;
  final List<String> needsYouIds;
  final int safeguardCount;
  final int routineCount;
  final bool reportOnly;

  /// Finished without its work landing on [baseBranch]; the Done card offers
  /// to merge it.
  final bool unmerged;

  /// Set only while [state] is [LeadTaskState.draft].
  final LeadTaskDetailModel? draft;

  /// Fingerprint of a draft as the owner sees it; sent back with a start.
  final String? digest;

  /// Hash of the raw task map, so a detail fetch can key on whether this
  /// task's summary changed rather than on every state frame.
  final int summaryHash;

  /// Where this task merges to: the merge's own base once one ran, else the
  /// draft's choice.
  String? get baseBranch => integration?.base ?? draft?.base?.branch;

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
        research: draft.research,
        landingId: draft.base?.landingId,
        publishes: draft.publishes,
        wake: draft.wake,
        needsYouIds: needsYouIds,
        reportOnly:
            live.isNotEmpty &&
            live.every((g) => g.proofKind == LeadProofKind.report),
        draft: draft,
        digest: _str(json['digest']),
        summaryHash: summaryHash,
      );
    }

    final firstMessageId = json['firstMessageId'];
    if (firstMessageId is! String) return null;
    final now = json['now'];
    final hold = json['hold'];
    final integration = json['integration'];
    final questionWithLead = json['questionWithLead'];
    final wake = json['wake'];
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
      n: _int(json['n']) ?? 0,
      m: _int(json['m']) ?? 0,
      goals: _list(goals, LeadGoalModel.fromJson),
      now: now is Map<String, dynamic> ? LeadNowModel.fromJson(now) : null,
      hold: hold is Map<String, dynamic> ? LeadHoldModel.fromJson(hold) : null,
      busy: json['busy'] == true,
      lastActivityAt: _int(json['lastActivityAt']),
      doneSummary: _str(json['doneSummary']),
      doneWithoutProof: _bool(json['doneWithoutProof']),
      integration: integration is Map<String, dynamic>
          ? LeadIntegrationModel.fromJson(integration)
          : null,
      afterTaskIds: _strings(json['afterTaskIds']),
      questionWithLead: questionWithLead is Map<String, dynamic>
          ? LeadQuestionWithLead.fromJson(questionWithLead)
          : null,
      research: _bool(json['research']),
      landingId: _str(json['landingId']),
      publishes: _str(json['publishes']),
      wake: wake is Map<String, dynamic> ? LeadWakeModel.fromJson(wake) : null,
      needsYouIds: needsYouIds,
      safeguardCount: _int(json['safeguardCount']) ?? 0,
      routineCount: _int(json['routineCount']) ?? 0,
      reportOnly: _bool(json['reportOnly']),
      unmerged: _bool(json['unmerged']),
      summaryHash: summaryHash,
    );
  }
}

@immutable
class LeadApprovalModel {
  const LeadApprovalModel({
    required this.id,
    required this.taskId,
    this.goalId,
    required this.kind,
    required this.command,
    required this.commandExact,
    required this.hard,
    this.risk,
    this.question,
    this.touches,
    this.blocksText,
    this.workerId,
    required this.createdAt,
    required this.state,
    this.answeredAt,
    this.answeredBy,
  });

  final String id;
  final String taskId;
  final String? goalId;
  final LeadApprovalKind kind;
  final String command;
  final bool commandExact;
  final bool hard;
  final String? risk;
  final String? question;
  final String? touches;
  final String? blocksText;
  final String? workerId;
  final int createdAt;
  final LeadApprovalState state;
  final int? answeredAt;

  /// `app` or `auto`.
  final String? answeredBy;

  bool get offersApproveForTask => commandExact && !hard;

  static LeadApprovalModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final taskId = json['taskId'];
    final kind = json['kind'];
    final command = json['command'];
    final commandExact = json['commandExact'];
    final hard = json['hard'];
    final createdAt = _int(json['createdAt']);
    final state = json['state'];
    if (id is! String ||
        taskId is! String ||
        kind is! String ||
        command is! String ||
        commandExact is! bool ||
        hard is! bool ||
        createdAt == null ||
        state is! String) {
      return null;
    }
    return LeadApprovalModel(
      id: id,
      taskId: taskId,
      goalId: _str(json['goalId']),
      kind: LeadApprovalKind.fromWire(kind),
      command: command,
      commandExact: commandExact,
      hard: hard,
      risk: _str(json['risk']),
      question: _str(json['question']),
      touches: _str(json['touches']),
      blocksText: _str(json['blocksText']),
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
    this.goalIds = const [],
    required this.tool,
    this.branch,
    required this.checkoutKind,
    required this.running,
    required this.wantRunning,
    required this.inControl,
    this.inControlSince,
    this.inControlByTyping = false,
    this.exited,
  });

  final String sessionId;
  final String taskId;
  final List<String> goalIds;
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
      goalIds: _strings(json['goalIds']),
      tool: tool,
      branch: _str(json['branch']),
      checkoutKind: checkoutKind,
      running: running,
      wantRunning: wantRunning,
      inControl: inControl,
      inControlSince: _int(json['inControlSince']),
      inControlByTyping: json['inControlVia'] == 'typed',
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
    this.backlog = const LeadBacklogModel(),
    this.landings = const [],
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
  final LeadBacklogModel backlog;
  final List<LeadLandingModel> landings;

  bool get isOpen => lead != null && lead!.status != LeadRunStatus.closed;

  LeadTaskModel? taskById(String id) {
    for (final t in tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  LeadDecisionModel? decisionById(String id) =>
      decisions.firstWhereOrNull((d) => d.id == id);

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

  LeadLandingModel? landingById(String id) =>
      landings.firstWhereOrNull((l) => l.id == id);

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
    final backlog = json['backlog'];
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
      backlog: backlog is Map<String, dynamic>
          ? (LeadBacklogModel.fromJson(backlog) ?? const LeadBacklogModel())
          : const LeadBacklogModel(),
      landings: _list(json['landings'], LeadLandingModel.fromJson),
    );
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
      case 'integrated':
        final taskId = json['taskId'];
        final sha = json['sha'];
        if (taskId is! String || sha is! String) return null;
        return LeadIntegratedNotice(taskId: taskId, sha: sha);
      default:
        return null;
    }
  }
}

final class LeadClosedNotice extends LeadNotice {
  const LeadClosedNotice({required this.kept});

  final List<LeadKeptTask> kept;
}

final class LeadIntegratedNotice extends LeadNotice {
  const LeadIntegratedNotice({required this.taskId, required this.sha});

  final String taskId;
  final String sha;
}
