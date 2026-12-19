import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../util/relative_time.dart';
import 'lead_approval_card.dart';
import 'lead_question_choices.dart';
import 'lead_selectable.dart';

// The wire choices `answer_needs_you` accepts.
const String _kStopTask = 'stop_task';
const String _kHandToFresh = 'hand_to_fresh';
const String _kRestart = 'restart';
const String _kMarkDoneAnyway = 'mark_done_anyway';
const String _kAskForProof = 'ask_for_proof';
const String _kRetry = 'retry';
const String _kRestartLead = 'restart_lead';
const String _kWakeLead = 'wake_lead';

/// The cut applied to a bridge-supplied reason before it is shown.
const int _kReasonMax = 200;

class _Btn {
  const _Btn(this.label, this.onPressed, [this.kind, this.flushStart = false]);

  final String label;
  final VoidCallback? onPressed;
  final CarbonButtonKind? kind;
  final bool flushStart;
}

/// Orders a card's actions the way Carbon groups buttons: the primary first
/// (the group is left-aligned), then the others, a danger action last. One
/// other action beside a lone primary is a ghost; otherwise they are
/// tertiary, Carbon's "primary, tertiary and danger tertiary" set. A single action with
/// nothing beside it is a primary, unless [loneGhost] says it only points
/// elsewhere: then it is a ghost whose label lines up with the text above.
List<_Btn> _arrange({
  _Btn? primary,
  List<_Btn> others = const [],
  _Btn? danger,
  bool loneGhost = false,
}) {
  _Btn as(_Btn b, CarbonButtonKind kind, {bool flush = false}) =>
      _Btn(b.label, b.onPressed, kind, flush);
  if (primary == null && danger == null && others.length == 1) {
    final only = others.single;
    return [
      loneGhost
          ? as(only, CarbonButtonKind.ghost, flush: true)
          : as(only, CarbonButtonKind.primary),
    ];
  }
  final secondary = primary != null && danger == null && others.length == 1
      ? CarbonButtonKind.ghost
      : CarbonButtonKind.tertiary;
  return [
    if (primary != null) as(primary, CarbonButtonKind.primary),
    for (final o in others) as(o, secondary),
    if (danger != null) as(danger, CarbonButtonKind.dangerTertiary),
  ];
}

class LeadNeedsYouCard extends ConsumerStatefulWidget {
  const LeadNeedsYouCard({
    super.key,
    required this.item,
    required this.state,
    required this.onOpenTask,
    this.onCloseLead,
  });

  final LeadNeedsYouModel item;
  final LeadStateModel state;
  final void Function(String taskId) onOpenTask;

  /// Null: no Close lead control.
  final VoidCallback? onCloseLead;

  @override
  ConsumerState<LeadNeedsYouCard> createState() => _LeadNeedsYouCardState();
}

class _LeadNeedsYouCardState extends ConsumerState<LeadNeedsYouCard> {
  bool _busy = false;

  LeadNeedsYouModel get _item => widget.item;

  String? _detailString(String key) {
    final v = widget.item.detail[key];
    return v is String && v.isNotEmpty ? v : null;
  }

  LeadTaskModel? get _task {
    final id = _item.taskId;
    if (id == null) return null;
    for (final t in widget.state.tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  LeadGoalModel? get _goal {
    final id = _item.goalId;
    final task = _task;
    if (id == null || task == null) return null;
    for (final g in task.goals) {
      if (g.id == id) return g;
    }
    return null;
  }

  Future<void> _choose(String choice) async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _busy = true);
    try {
      await actions.answerNeedsYou(_item.id, choice);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _answer({
    List<String>? optionIds,
    String? text,
    int? plainOptionIndex,
  }) async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _busy = true);
    try {
      await actions.answerQuestion(
        _item.id,
        optionIds: optionIds,
        text: text,
        plainOptionIndex: plainOptionIndex,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _answerLead(List<LeadChoiceAnswer> answers) async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _busy = true);
    try {
      await actions.answerLeadQuestion(_item.id, [
        for (final a in answers)
          (questionId: a.questionId, optionId: a.optionId, text: a.text),
      ]);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  VoidCallback? _act(String choice) =>
      _busy ? null : () => unawaited(_choose(choice));

  VoidCallback? _openWorker(String? sessionId) {
    if (sessionId == null) return null;
    return () => openLeadWorkerSession(ref, sessionId);
  }

  @override
  Widget build(BuildContext context) {
    final kind = _item.kind;
    final task = _task;
    final goal = _goal;
    final phone = leadIsPhone(context);
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final ty = theme.typography;
    final secondary = ty.body.copyWith(color: c.textSecondary);
    final taskTitle = task?.title ?? '';
    final tool = _detailString('tool') ?? widget.state.lead?.tool ?? '';

    String title;
    final body = <Widget>[];
    var buttons = <_Btn>[];

    Widget line(String text) => Text(text, style: secondary);

    switch (kind) {
      case LeadNeedsYouKind.workerExited:
        title = leadWorkerStoppedTitle(goal?.title ?? taskTitle);
        final code = _item.detail['exitCode'];
        final parts = leadWorkerExitParts(
          code is num ? code.toInt() : null,
          _detailString('during'),
        );
        body.add(
          Text.rich(
            TextSpan(
              style: secondary,
              children: [
                TextSpan(text: parts.lead),
                if (parts.during != null)
                  TextSpan(
                    text: parts.during,
                    style: ty.code.copyWith(color: c.textPrimary),
                  ),
                TextSpan(text: parts.tail),
              ],
            ),
          ),
        );
        buttons = _arrange(
          primary: _Btn(kLeadRestart, _act(_kRestart)),
          others: [
            _Btn(kLeadHandToFresh, _act(_kHandToFresh)),
            if (_item.workerId != null)
              _Btn(kLeadOpenItsTerminal, _openWorker(_item.workerId)),
          ],
        );
      case LeadNeedsYouKind.noProof:
        title = kLeadNoProofTitle;
        final ref = goal?.ref ?? 'the goal';
        body.add(line(leadNoProofBody(ref, goal?.expects)));
        body.add(line(kLeadNoProofNote));
        body.add(line(leadNoProofStaysOpen(ref)));
        buttons = _arrange(
          primary: _Btn(kLeadAskForProof, _act(_kAskForProof)),
          others: [
            _Btn(kLeadMarkDoneAnyway, _act(_kMarkDoneAnyway)),
            if (_item.workerId != null)
              _Btn(kLeadOpenItsTerminal, _openWorker(_item.workerId)),
          ],
        );
      case LeadNeedsYouKind.leadStopped:
        title = kLeadStoppedTitle;
        final reasonBody = leadStoppedReasonBody(_detailString('reason'), tool);
        if (reasonBody != null) body.add(line(reasonBody));
        body.add(line(kLeadStoppedNote));
        final close = widget.onCloseLead;
        buttons = _arrange(
          primary: reasonBody == null
              ? _Btn(kLeadRestartLead, _act(_kRestartLead))
              : null,
          others: [if (close != null) _Btn(kLeadCloseLead, close)],
        );
      case LeadNeedsYouKind.cleanupHeld:
        title = leadCleanupHeldTitle(taskTitle);
        body.add(line(leadCut(_detailString('reason') ?? '', _kReasonMax)));
        buttons = _arrange(others: [_Btn(kLeadRetry, _act(_kRetry))]);
      case LeadNeedsYouKind.workerQuestion:
        final question = _item.question;
        if (question == null) return const SizedBox.shrink();
        final plain = _item.plain;
        title = plain != null ? kLeadPlainQuestionTitle : kLeadQuestionTitle;
        if (_item.handedReason == LeadHandedReason.leadPassed) {
          body.add(line(kLeadQuestionWentToYou));
        }
        if (plain != null) {
          body.add(
            _PlainQuestionBody(
              key: ValueKey(question.questionId),
              plain: plain,
              question: question,
              busy: _busy,
              onAnswer: _answer,
            ),
          );
        } else {
          body.add(
            LeadSelectable(
              child: Text(
                question.prompt,
                style: ty.body.copyWith(color: c.textPrimary),
              ),
            ),
          );
          body.add(
            _WorkerQuestionBody(
              key: ValueKey(question.questionId),
              question: question,
              busy: _busy,
              onAnswer: _answer,
            ),
          );
        }
        buttons = _arrange(
          others: [
            if (_item.workerId != null)
              _Btn(kLeadOpenItsTerminal, _openWorker(_item.workerId)),
          ],
          loneGhost: true,
        );
      case LeadNeedsYouKind.workerFailed:
        final agent = _detailString('agent') ?? kLeadAnAgent;
        final reason = _detailString('reason');
        final message = _detailString('message');
        title = leadWorkerFailedTitle(agent, reason);
        body.add(line(leadWorkerFailedBody(agent, reason)));
        if (message != null) {
          body.add(
            Text(
              leadCut(message, _kReasonMax),
              style: ty.code.copyWith(color: c.textPrimary),
            ),
          );
        }
        body.add(line(leadWorkerFailedNote(reason)));
        buttons = _arrange(
          primary: _Btn(kLeadRetry, _act(_kRetry)),
          others: [
            if (_item.workerId != null)
              _Btn(kLeadOpenItsTerminal, _openWorker(_item.workerId)),
          ],
          danger: _Btn(kLeadStopTask, _act(_kStopTask)),
        );
      case LeadNeedsYouKind.leadQuestion:
        final ask = _item.ask;
        if (ask == null) return const SizedBox.shrink();
        title = kLeadAskTitle;
        body.add(
          LeadQuestionChoices(
            key: ValueKey(_item.id),
            questions: [
              for (final q in ask.questions)
                LeadChoiceQuestion(
                  id: q.id,
                  text: q.text,
                  options: [
                    for (final o in q.options)
                      LeadChoiceOption(
                        id: o.id,
                        label: o.label,
                        recommended: o.recommended,
                      ),
                  ],
                ),
            ],
            sendLabel: ask.questions.length == 1
                ? kLeadQuestionSend
                : kLeadAskSend,
            note: kLeadAskNote,
            busy: _busy,
            onSend: (answers) => unawaited(_answerLead(answers)),
          ),
        );
      case LeadNeedsYouKind.leadUnavailable:
        final reason = _detailString('reason');
        final resetsAt = _item.detail['resetsAt'];
        title = switch (reason) {
          'sign_in' => kLeadCantSignInTitle,
          'error' => kLeadKeepsFailingTitle,
          _ => leadUnavailableTitle(null),
        };
        body.add(
          line(
            reason == 'sign_in'
                ? leadSignInBody(tool)
                : reason == 'error' || resetsAt is! num
                ? kLeadUnavailableBody
                : leadUnavailableBackAt(dayAwareTime(leadTime(resetsAt))),
          ),
        );
        final message = _detailString('message');
        if (reason == 'error' && message != null) {
          body.add(
            Text(
              leadCut(message, _kReasonMax),
              style: ty.code.copyWith(color: c.textPrimary),
            ),
          );
        }
        final waking = _item.detail['wokenAt'] != null;
        buttons = _arrange(
          others: [
            _Btn(
              waking ? kLeadWaking : kLeadWakeLead,
              waking ? null : _act(_kWakeLead),
            ),
          ],
        );
      case LeadNeedsYouKind.approval ||
          LeadNeedsYouKind.cancelConfirm ||
          LeadNeedsYouKind.unknown:
        return const SizedBox.shrink();
    }

    final header = task == null
        ? (_item.taskId == null ? kLeadNeedsYouLead : kLeadStateNeedsYou)
        : goal == null
        ? '$kLeadStateNeedsYou · ${task.title}'
        : leadApprovalHeader(task.title, goal.title);
    final since = leadSince(clockTime(leadTime(_item.since)));

    final buttonWidgets = <Widget>[
      for (var i = 0; i < buttons.length; i++)
        CarbonButton(
          label: buttons[i].label,
          onPressed: buttons[i].onPressed,
          expand: phone,
          kind: buttons[i].kind!,
          flushStart: buttons[i].flushStart,
        ),
    ];

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: leadNeedsYouCard(title),
      child: LeadCardTile(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    header,
                    style: ty.label.copyWith(color: c.textSecondary),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
                Text(since, style: ty.label.copyWith(color: c.textSecondary)),
              ],
            ),
            const SizedBox(height: CarbonSpacing.spacing03),
            Text(title, style: ty.heading.copyWith(color: c.textPrimary)),
            for (final w in body) ...[
              const SizedBox(height: CarbonSpacing.spacing02),
              w,
            ],
            if (buttonWidgets.isNotEmpty) ...[
              const SizedBox(height: CarbonSpacing.spacing04),
              if (phone)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < buttonWidgets.length; i++) ...[
                      if (i > 0) const SizedBox(height: CarbonSpacing.spacing03),
                      buttonWidgets[i],
                    ],
                  ],
                )
              else
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Wrap(
                    spacing: CarbonSpacing.spacing03,
                    runSpacing: CarbonSpacing.spacing03,
                    children: buttonWidgets,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Whether the bridge would read [text] as the number of one of [count]
/// options: it takes a JS `Number()` integer in range, so ' 1', '1.0' and '0x1'
/// all count. Only applies when the option ids are exactly '0'..'n-1'.
bool _isOptionNumber(String text, int count) {
  final t = text.trim();
  if (t.isEmpty) return false;
  // Dart parses a signed '0x' form; JS Number() reads it as NaN.
  if (RegExp(r'^[+-]0[box]', caseSensitive: false).hasMatch(t)) return false;
  num? n;
  final radix = RegExp(r'^0([box])([0-9a-f]+)$', caseSensitive: false).firstMatch(t);
  if (radix != null) {
    n = int.tryParse(
      radix.group(2)!,
      radix: switch (radix.group(1)!.toLowerCase()) {
        'b' => 2,
        'o' => 8,
        _ => 16,
      },
    );
  } else {
    n = num.tryParse(t);
  }
  if (n == null || !n.isFinite || n != n.truncate()) return false;
  return n >= 0 && n < count;
}

/// The Lead's rewrite of an agent's question; the agent's own words stay one
/// tap away.
class _PlainQuestionBody extends StatefulWidget {
  const _PlainQuestionBody({
    super.key,
    required this.plain,
    required this.question,
    required this.busy,
    required this.onAnswer,
  });

  final LeadPlainQuestionModel plain;
  final LeadWorkerQuestionModel question;
  final bool busy;
  final Future<void> Function({
    List<String>? optionIds,
    String? text,
    int? plainOptionIndex,
  })
  onAnswer;

  @override
  State<_PlainQuestionBody> createState() => _PlainQuestionBodyState();
}

class _PlainQuestionBodyState extends State<_PlainQuestionBody> {
  bool _showOriginal = false;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final ty = theme.typography;
    final c = theme.colors;
    final plain = widget.plain;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        LeadQuestionChoices(
          questions: [
            LeadChoiceQuestion(
              id: widget.question.questionId,
              text: plain.prompt,
              options: [
                for (var i = 0; i < plain.options.length; i++)
                  LeadChoiceOption(
                    id: '$i',
                    label: plain.options[i].label,
                    detail: plain.options[i].detail,
                    recommended: i == plain.recommended,
                  ),
              ],
            ),
          ],
          sendLabel: kLeadQuestionSend,
          busy: widget.busy,
          onSend: (answers) {
            final a = answers.single;
            final id = a.optionId;
            unawaited(
              id != null
                  ? widget.onAnswer(plainOptionIndex: int.parse(id))
                  : widget.onAnswer(text: a.text),
            );
          },
        ),
        const SizedBox(height: CarbonSpacing.spacing03),
        Align(
          alignment: Alignment.centerLeft,
          child: CarbonLink(
            button: true,
            label: _showOriginal
                ? kLeadHideAgentsQuestion
                : kLeadSeeAgentsQuestion,
            onPressed: () => setState(() => _showOriginal = !_showOriginal),
          ),
        ),
        if (_showOriginal) ...[
          const SizedBox(height: CarbonSpacing.spacing03),
          LeadSelectable(
            child: Text(
              widget.question.prompt,
              style: ty.code.copyWith(color: c.textPrimary),
            ),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          _WorkerQuestionBody(
            question: widget.question,
            busy: widget.busy,
            onAnswer: ({optionIds, text}) =>
                widget.onAnswer(optionIds: optionIds, text: text),
          ),
        ],
      ],
    );
  }
}

class _WorkerQuestionBody extends StatefulWidget {
  const _WorkerQuestionBody({
    super.key,
    required this.question,
    required this.busy,
    required this.onAnswer,
  });

  final LeadWorkerQuestionModel question;
  final bool busy;
  final Future<void> Function({List<String>? optionIds, String? text})
  onAnswer;

  @override
  State<_WorkerQuestionBody> createState() => _WorkerQuestionBodyState();
}

class _WorkerQuestionBodyState extends State<_WorkerQuestionBody> {
  final TextEditingController _text = TextEditingController();
  Set<String> _picked = <String>{};

  LeadWorkerQuestionModel get _q => widget.question;
  bool get _isText => _q.kind == LeadQuestionKind.text ||
      _q.kind == LeadQuestionKind.unknown;
  bool get _isSelect =>
      _q.kind == LeadQuestionKind.singleSelect ||
      _q.kind == LeadQuestionKind.multiSelect;

  /// Only when the ids are exactly '0'..'n-1' can a typed digit be mistaken
  /// for a pick.
  bool get _numbered {
    for (var i = 0; i < _q.options.length; i++) {
      if (_q.options[i].id != '$i') return false;
    }
    return _q.options.isNotEmpty;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  // The agent numbered every option it offered, including those cut from the
  // card, and the bridge refuses a number in that whole range.
  bool get _typedIsPick =>
      _isSelect &&
      _numbered &&
      _isOptionNumber(_text.text, _q.options.length + _q.more);

  void _sendText() {
    final text = _text.text.trim();
    if (text.isEmpty || widget.busy || _typedIsPick) return;
    unawaited(widget.onAnswer(text: text));
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final ty = theme.typography;
    final c = theme.colors;
    final phone = leadIsPhone(context);
    final hasText = _text.text.trim().isNotEmpty;
    final children = <Widget>[];

    if (_q.kind == LeadQuestionKind.singleSelect) {
      for (final o in _q.options) {
        children.add(
          CarbonClickableTile(
            semanticLabel: o.label,
            onPressed: widget.busy
                ? null
                : () => unawaited(widget.onAnswer(optionIds: [o.id])),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(o.label, style: ty.body.copyWith(color: c.textPrimary)),
                if (o.description != null && o.description!.isNotEmpty)
                  Text(
                    o.description!,
                    style: ty.body.copyWith(color: c.textSecondary),
                  ),
              ],
            ),
          ),
        );
      }
    } else if (_q.kind == LeadQuestionKind.multiSelect) {
      children.add(
        CarbonCheckboxGroup<String>(
          legend: kLeadQuestionPickAny,
          items: [
            for (final o in _q.options)
              CarbonCheckboxItem<String>(
                value: o.id,
                label: o.label,
                helperText: o.description,
              ),
          ],
          selected: _picked,
          onChanged: widget.busy
              ? null
              : (next) => setState(() => _picked = next),
        ),
      );
      children.add(
        CarbonButton(
          label: kLeadQuestionSend,
          kind: CarbonButtonKind.primary,
          expand: phone,
          onPressed: widget.busy || _picked.isEmpty
              ? null
              : () => unawaited(
                  widget.onAnswer(
                    optionIds: [
                      for (final o in _q.options)
                        if (_picked.contains(o.id)) o.id,
                    ],
                  ),
                ),
        ),
      );
    }

    if (_q.more > 0) {
      children.add(
        Text(
          kLeadQuestionMore(_q.more),
          style: ty.body.copyWith(color: c.textSecondary),
        ),
      );
    }

    children.add(
      CarbonTextInput(
        controller: _text,
        variant: _q.isSecret
            ? CarbonTextInputVariant.password
            : CarbonTextInputVariant.text,
        placeholder: _isText ? kLeadQuestionAnswerHint : kLeadQuestionOtherHint,
        maxLength: 1000,
        maxLines: _q.isSecret ? 1 : 4,
        errorText: _typedIsPick ? kLeadQuestionPickOption : null,
        enabled: !widget.busy,
        onChanged: (_) => setState(() {}),
      ),
    );
    children.add(
      Align(
        alignment: phone ? Alignment.center : Alignment.centerRight,
        child: CarbonButton(
          label: kLeadQuestionSend,
          kind: _isText ? CarbonButtonKind.primary : CarbonButtonKind.secondary,
          expand: phone,
          onPressed: widget.busy || !hasText || _typedIsPick ? null : _sendText,
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: CarbonSpacing.spacing03),
          children[i],
        ],
      ],
    );
  }
}

/// Every open approval and needs-you card, oldest first, pinned between the
/// chat and the composer.
class LeadPinnedStack extends ConsumerWidget {
  const LeadPinnedStack({
    super.key,
    required this.state,
    required this.onOpenTask,
    required this.approvalKeys,
    this.onCloseLead,
  });

  final LeadStateModel state;
  final void Function(String taskId) onOpenTask;

  /// Owned by the caller so "Answer it" can scroll an approval into view.
  final Map<String, GlobalKey> approvalKeys;
  final VoidCallback? onCloseLead;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = <({int at, Widget Function() build})>[];
    for (final a in state.approvals) {
      if (a.state != LeadApprovalState.open) continue;
      LeadTaskModel? owner;
      for (final t in state.tasks) {
        if (t.id == a.taskId) owner = t;
      }
      if (owner == null && a.kind != LeadApprovalKind.leadPrompt) continue;
      entries.add((
        at: a.createdAt,
        // The focus node sits above the keyed subtree so a reveal can move
        // focus to the card from the key's context.
        build: () => Focus(
          skipTraversal: true,
          child: KeyedSubtree(
            key: approvalKeys.putIfAbsent(a.id, GlobalKey.new),
            child: LeadApprovalCard(approval: a, task: owner),
          ),
        ),
      ));
    }
    for (final n in state.needsYou) {
      if (n.resolvedAt != null) continue;
      if (n.kind == LeadNeedsYouKind.approval ||
          n.kind == LeadNeedsYouKind.cancelConfirm ||
          n.kind == LeadNeedsYouKind.unknown) {
        continue;
      }
      entries.add((
        at: n.since,
        build: () => Focus(
          skipTraversal: true,
          child: KeyedSubtree(
            key: approvalKeys.putIfAbsent('needs_you:${n.id}', GlobalKey.new),
            child: LeadNeedsYouCard(
              key: ValueKey(n.id),
              item: n,
              state: state,
              onOpenTask: onOpenTask,
              onCloseLead: onCloseLead,
            ),
          ),
        ),
      ));
    }
    entries.sort((a, b) => a.at.compareTo(b.at));

    final writeFailing = state.storeWriteFailing;
    if (entries.isEmpty && !writeFailing) return const SizedBox.shrink();

    final cards = <Widget>[];
    for (final e in entries) {
      if (cards.isNotEmpty) {
        cards.add(const SizedBox(height: CarbonSpacing.spacing03));
      }
      cards.add(e.build());
    }

    // A share of what is left above the on-screen keyboard: a hint typed into
    // a stuck card would otherwise squeeze the transcript list to nothing.
    final room =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    return Semantics(
      container: true,
      label: kLeadNeedsYouPinnedAria,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: room * 0.4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (writeFailing)
              const CarbonNotification(
                kind: CarbonNotificationKind.warning,
                title: kLeadStoreWriteFailing,
              ),
            if (cards.isNotEmpty)
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: cards,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Replaces the Lead chat when the bridge could not read the lead's data.
/// Reset keeps the unreadable file aside, so nothing is lost for good and no
/// confirmation is asked.
class LeadStoreUnreadableCard extends ConsumerWidget {
  const LeadStoreUnreadableCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = CarbonTheme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing05),
        child: LeadCardTile(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                kLeadStoreUnreadable,
                textAlign: TextAlign.center,
                style: theme.typography.heading.copyWith(
                  color: theme.colors.textPrimary,
                ),
              ),
              const SizedBox(height: CarbonSpacing.spacing04),
              CarbonButton(
                label: kLeadReset,
                kind: CarbonButtonKind.primary,
                onPressed: () => unawaited(
                  LeadActions.of(context, ref).resetStore(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
