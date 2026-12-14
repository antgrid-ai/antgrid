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

@immutable
class LeadRunModel {
  const LeadRunModel({
    required this.sessionId,
    required this.tool,
    required this.status,
    required this.concurrency,
    this.since,
  });

  final String sessionId;
  final String tool;
  final LeadRunStatus status;
  final int concurrency;
  final int? since;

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
    );
  }
}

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

@immutable
class LeadPlanStep {
  const LeadPlanStep({
    required this.goalId,
    required this.text,
    required this.state,
  });

  final String goalId;
  final String text;

  /// `next`, `now` or `done`.
  final String state;

  static LeadPlanStep? fromJson(Map<String, dynamic> json) {
    final goalId = json['goalId'];
    final text = json['text'];
    final state = json['state'];
    if (goalId is! String || text is! String || state is! String) return null;
    return LeadPlanStep(goalId: goalId, text: text, state: state);
  }
}

@immutable
class LeadPlanModel {
  const LeadPlanModel({this.steps = const []});

  final List<LeadPlanStep> steps;

  static LeadPlanModel? fromJson(Map<String, dynamic> json) =>
      LeadPlanModel(steps: _list(json['steps'], LeadPlanStep.fromJson));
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
    this.plan = const LeadPlanModel(),
    this.now,
    this.lastActivityAt,
    this.dependsOnTaskId,
    this.hold,
    this.busy = false,
    this.doneSummary,
    this.doneWithoutProof = false,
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
  final LeadPlanModel plan;
  final LeadNowModel? now;
  final int? lastActivityAt;
  final String? dependsOnTaskId;
  final LeadHoldModel? hold;

  /// Whether the bridge holds an operation claim on the task. The claim's own
  /// fields are bridge bookkeeping.
  final bool busy;
  final String? doneSummary;
  final bool doneWithoutProof;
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
    final plan = json['plan'];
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
      plan: plan is Map<String, dynamic>
          ? (LeadPlanModel.fromJson(plan) ?? const LeadPlanModel())
          : const LeadPlanModel(),
      now: now is Map<String, dynamic> ? LeadNowModel.fromJson(now) : null,
      lastActivityAt: _int(json['lastActivityAt']),
      dependsOnTaskId: _str(json['dependsOnTaskId']),
      hold: hold is Map<String, dynamic> ? LeadHoldModel.fromJson(hold) : null,
      busy: json['busy'] is Map,
      doneSummary: _str(json['doneSummary']),
      doneWithoutProof: _bool(json['doneWithoutProof']),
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
    this.dependsOnTaskId,
    this.needsYouIds = const [],
    this.safeguardCount = 0,
    this.routineCount = 0,
    this.reportOnly = false,
    this.draft,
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
  final String? dependsOnTaskId;
  final List<String> needsYouIds;
  final int safeguardCount;
  final int routineCount;
  final bool reportOnly;

  /// Set only while [state] is [LeadTaskState.draft].
  final LeadTaskDetailModel? draft;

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
        dependsOnTaskId: draft.dependsOnTaskId,
        needsYouIds: needsYouIds,
        reportOnly:
            live.isNotEmpty &&
            live.every((g) => g.proofKind == LeadProofKind.report),
        draft: draft,
        summaryHash: summaryHash,
      );
    }

    final firstMessageId = json['firstMessageId'];
    if (firstMessageId is! String) return null;
    final now = json['now'];
    final hold = json['hold'];
    final integration = json['integration'];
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
      dependsOnTaskId: _str(json['dependsOnTaskId']),
      needsYouIds: needsYouIds,
      safeguardCount: _int(json['safeguardCount']) ?? 0,
      routineCount: _int(json['routineCount']) ?? 0,
      reportOnly: _bool(json['reportOnly']),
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

  static LeadNeedsYouModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final kind = json['kind'];
    final since = _int(json['since']);
    if (id is! String || kind is! String || since == null) return null;
    final rawDetail = json['detail'];
    final question = json['question'];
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
  });

  final String id;
  final int at;
  final String? taskId;

  /// `explicit`, `lead` or `user_rebind`; null while the message is unbound.
  final String? binding;
  final String via;
  final String preview;

  static LeadUserMessageModel? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final at = _int(json['at']);
    final via = json['via'];
    final preview = json['preview'];
    if (id is! String || at == null || via is! String || preview is! String) {
      return null;
    }
    return LeadUserMessageModel(
      id: id,
      at: at,
      taskId: _str(json['taskId']),
      binding: _str(json['binding']),
      via: via,
      preview: preview,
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

  bool get isOpen => lead != null && lead!.status != LeadRunStatus.closed;

  LeadTaskModel? taskById(String id) {
    for (final t in tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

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
