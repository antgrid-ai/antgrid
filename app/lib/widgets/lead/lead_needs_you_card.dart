import 'dart:async';
import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_status_bar_strings.dart' show leadStatusNeedYou;
import '../../lead/lead_stepper_strings.dart';
import '../../lead/lead_primary.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_open_cards.dart'
    show leadApprovalPinned, leadNeedsYouPinned;
import '../../models/lead_state.dart';
import '../../providers/providers.dart' show focusAgentInputProvider;
import '../../util/relative_time.dart';
import '../carbon_bottom_sheet.dart';
import '../carbon_confirm.dart';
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

/// The cut applied to a bridge-supplied message before it is shown.
const int _kReasonMax = 200;

// The bridge caps a blocker at this length (mark_goal_done), so none is cut here.
const int _kBlockerMax = 300;

class _Btn {
  const _Btn(this.label, this.onPressed, {this.busy = false});

  final String label;
  final VoidCallback? onPressed;
  final bool busy;
}

typedef _Placed = ({_Btn btn, CarbonButtonKind kind, bool flush});

/// Orders a card's actions the way Carbon groups buttons: the primary first
/// (the group is left-aligned), then the others, a danger action last. One
/// other action beside a lone primary is a ghost; otherwise they are
/// tertiary, Carbon's "primary, tertiary and danger tertiary" set. A single
/// action with nothing beside it is a primary, unless [loneGhost] says it
/// only points elsewhere: then it is a ghost whose label lines up with the
/// text above.
List<_Placed> _arrange({
  _Btn? primary,
  List<_Btn> others = const [],
  _Btn? danger,
  bool loneGhost = false,
}) {
  _Placed as(_Btn b, CarbonButtonKind kind, {bool flush = false}) =>
      (btn: b, kind: kind, flush: flush);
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
    this.onCloseLead,
    this.onLeave,
  });

  final LeadNeedsYouModel item;
  final LeadStateModel state;

  /// Null: no Close lead control.
  final VoidCallback? onCloseLead;

  /// Called after a button moves the user elsewhere, so a host drawn over that
  /// place (the phone's sheet) gets out of the way.
  final VoidCallback? onLeave;

  @override
  ConsumerState<LeadNeedsYouCard> createState() => _LeadNeedsYouCardState();
}

class _LeadNeedsYouCardState extends ConsumerState<LeadNeedsYouCard> {
  /// The choice whose request is running, so only its button spins.
  String? _pending;
  bool _answering = false;

  bool get _busy => _pending != null || _answering;

  LeadNeedsYouModel get _item => widget.item;

  String? _detailString(String key) {
    final v = widget.item.detail[key];
    return v is String && v.isNotEmpty ? v : null;
  }

  LeadTaskModel? get _task {
    final id = _item.taskId;
    return id == null ? null : widget.state.taskById(id);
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
    setState(() => _pending = choice);
    try {
      await actions.answerNeedsYou(_item.id, choice);
    } finally {
      if (mounted) setState(() => _pending = null);
    }
  }

  Future<void> _answer({
    List<String>? optionIds,
    String? text,
    int? plainOptionIndex,
  }) async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _answering = true);
    try {
      await actions.answerQuestion(
        _item.id,
        optionIds: optionIds,
        text: text,
        plainOptionIndex: plainOptionIndex,
      );
    } finally {
      if (mounted) setState(() => _answering = false);
    }
  }

  Future<void> _answerLead(List<LeadChoiceAnswer> answers) async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _answering = true);
    try {
      await actions.answerLeadQuestion(_item.id, [
        for (final a in answers)
          (questionId: a.questionId, optionId: a.optionId, text: a.text),
      ]);
    } finally {
      if (mounted) setState(() => _answering = false);
    }
  }

  _Btn _choiceButton(String label, String choice) => _Btn(
    label,
    // The spinning button keeps a callback so it does not read as disabled.
    !_busy || _pending == choice ? () => unawaited(_choose(choice)) : null,
    busy: _pending == choice,
  );

  VoidCallback? _openWorker(String? sessionId) {
    if (sessionId == null) return null;
    return () {
      openLeadWorkerSession(ref, sessionId);
      widget.onLeave?.call();
    };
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
    var buttons = <_Placed>[];
    // Questions bring their own scroll so their Next or Send stays fixed with
    // the card's buttons; they take the card's top and buttons to place.
    Widget Function(List<Widget> top, List<Widget> buttons)? choices;

    Widget line(String text) => Text(text, style: secondary);

    switch (kind) {
      case LeadNeedsYouKind.workerExited:
        title = leadWorkerStoppedTitle(goal?.title ?? taskTitle);
        final parts = leadWorkerExitParts(
          _detailString('during'),
          hasTerminal: _item.workerId != null,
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
          primary: _choiceButton(kLeadRestart, _kRestart),
          others: [
            _choiceButton(kLeadHandToFresh, _kHandToFresh),
            if (_item.workerId != null)
              _Btn(kLeadOpenItsTerminal, _openWorker(_item.workerId)),
          ],
        );
      case LeadNeedsYouKind.noProof:
        title = kLeadNoProofTitle;
        final blocker = _detailString('blocker')?.trim() ?? '';
        body.add(line(leadNoProofBody(goal?.title, goal?.expects)));
        if (blocker.isNotEmpty) {
          body.add(line(leadNoProofBlocker(leadCut(blocker, _kBlockerMax))));
        }
        body.add(line(kLeadNoProofNote));
        // The two answers to this card read as a pair, the terminal link as
        // only a way to look.
        buttons = [
          (
            btn: _choiceButton(kLeadKeepWaitingForProof, _kAskForProof),
            kind: CarbonButtonKind.primary,
            flush: false,
          ),
          (
            btn: _choiceButton(kLeadAcceptWithoutProof, _kMarkDoneAnyway),
            kind: CarbonButtonKind.secondary,
            flush: false,
          ),
          if (_item.workerId != null)
            (
              btn: _Btn(kLeadOpenItsTerminal, _openWorker(_item.workerId)),
              kind: CarbonButtonKind.ghost,
              flush: false,
            ),
        ];
      case LeadNeedsYouKind.leadStopped:
        title = kLeadStoppedTitle;
        final reasonBody = leadStoppedReasonBody(_detailString('reason'), tool);
        if (reasonBody != null) body.add(line(reasonBody));
        body.add(line(kLeadStoppedNote));
        final close = widget.onCloseLead;
        buttons = _arrange(
          primary: reasonBody == null
              ? _choiceButton(kLeadRestartLead, _kRestartLead)
              : null,
          danger: close == null ? null : _Btn(kLeadCloseLead, close),
        );
      case LeadNeedsYouKind.cleanupHeld:
        title = leadCleanupHeldTitle(taskTitle);
        body.add(line(leadCleanupHeldBody(_detailString('reason'))));
        buttons = _arrange(others: [_choiceButton(kLeadRetry, _kRetry)]);
      case LeadNeedsYouKind.workerQuestion:
        final question = _item.question;
        if (question == null) return const SizedBox.shrink();
        final plain = _item.plain;
        title = plain != null ? kLeadPlainQuestionTitle : kLeadQuestionTitle;
        if (_item.handedReason == LeadHandedReason.leadPassed) {
          body.add(line(kLeadQuestionWentToYou));
        }
        if (plain != null) {
          final before = [...body];
          body.clear();
          choices = (top, extra) => _PlainQuestionBody(
            key: ValueKey(question.questionId),
            plain: plain,
            question: question,
            draftKey: _item.id,
            busy: _busy,
            onAnswer: _answer,
            header: [
              ...top,
              for (final w in before) ...[
                const SizedBox(height: CarbonSpacing.spacing02),
                w,
              ],
              const SizedBox(height: CarbonSpacing.spacing02),
            ],
            extraButtons: extra,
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
              draftKey: _item.id,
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
          primary: _choiceButton(kLeadRetry, _kRetry),
          others: [
            if (_item.workerId != null)
              _Btn(kLeadOpenItsTerminal, _openWorker(_item.workerId)),
          ],
          danger: _choiceButton(kLeadStopTask, _kStopTask),
        );
      case LeadNeedsYouKind.leadQuestion:
        final ask = _item.ask;
        if (ask == null) return const SizedBox.shrink();
        title = kLeadAskTitle;
        if (ask.withdrawnBy != null) {
          body.add(line(kLeadAskWithdrawn));
          break;
        }
        choices = (top, extra) => LeadQuestionChoices(
            key: ValueKey(_item.id),
            draftKey: _item.id,
            header: [...top, const SizedBox(height: CarbonSpacing.spacing02)],
            extraButtons: extra,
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
            waking
                ? const _Btn(kLeadWaking, null)
                : _choiceButton(kLeadWakeLead, _kWakeLead),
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
      for (final b in buttons)
        CarbonButton(
          label: b.btn.label,
          onPressed: b.btn.onPressed,
          busy: b.btn.busy,
          expand: phone,
          kind: b.kind,
          // A question's own Send or Next shares the row, so a ghost here has
          // no text edge to line up with.
          flushStart: b.flush && choices == null,
        ),
    ];

    final top = <Widget>[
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
    ];

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: leadNeedsYouCard(title),
      child: LeadCardTile(
        child:
            choices?.call(top, buttonWidgets) ??
            LeadCardScroll(
              content: [
                ...top,
                for (final w in body) ...[
                  const SizedBox(height: CarbonSpacing.spacing02),
                  w,
                ],
              ],
              footer: [
                if (buttonWidgets.isNotEmpty) ...[
                  const SizedBox(height: CarbonSpacing.spacing04),
                  if (phone)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < buttonWidgets.length; i++) ...[
                          if (i > 0)
                            const SizedBox(height: CarbonSpacing.spacing03),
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
    required this.draftKey,
    required this.busy,
    required this.onAnswer,
    required this.header,
    required this.extraButtons,
  });

  final Object draftKey;

  final List<Widget> header;
  final List<Widget> extraButtons;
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

  String get _draftId => '${widget.draftKey}:original';

  @override
  void initState() {
    super.initState();
    final saved = PageStorage.maybeOf(
      context,
    )?.readState(context, identifier: _draftId);
    if (saved is bool) _showOriginal = saved;
  }

  void _toggleOriginal() {
    setState(() => _showOriginal = !_showOriginal);
    PageStorage.maybeOf(
      context,
    )?.writeState(context, _showOriginal, identifier: _draftId);
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final ty = theme.typography;
    final c = theme.colors;
    final plain = widget.plain;
    return LeadQuestionChoices(
      draftKey: widget.draftKey,
      header: widget.header,
      extraButtons: widget.extraButtons,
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
      trailing: [
        const SizedBox(height: CarbonSpacing.spacing03),
        Align(
          alignment: Alignment.centerLeft,
          child: CarbonLink(
            button: true,
            label: _showOriginal
                ? kLeadHideAgentsQuestion
                : kLeadSeeAgentsQuestion,
            onPressed: _toggleOriginal,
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
            draftKey: widget.draftKey,
            busy: widget.busy,
            // The rewrite's own Send is the card's primary.
            holdsPrimary: false,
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
    required this.draftKey,
    required this.busy,
    required this.onAnswer,
    this.holdsPrimary = true,
  });

  /// False when the card already has a primary button outside this body.
  final bool holdsPrimary;

  /// Keeps the typed text and ticked boxes in the ambient [PageStorage], as
  /// [LeadQuestionChoices.draftKey] does for its answers.
  final Object draftKey;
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

  /// Whether the running answer is this body's, not the rewrite's above it.
  bool _sent = false;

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

  String get _draftId => '${widget.draftKey}:raw';

  @override
  void initState() {
    super.initState();
    final saved = PageStorage.maybeOf(
      context,
    )?.readState(context, identifier: _draftId);
    if (saved is Map) {
      final text = saved['text'];
      final picked = saved['picked'];
      if (text is String) _text.text = text;
      if (picked is List) _picked = {...picked.whereType<String>()};
    }
  }

  @override
  void didUpdateWidget(_WorkerQuestionBody old) {
    super.didUpdateWidget(old);
    if (old.busy && !widget.busy) _sent = false;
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

  List<String> get _pickedIds => [
    for (final o in _q.options)
      if (_picked.contains(o.id)) o.id,
  ];

  /// A ticked option wins over the field; typing clears the ticks, so whichever
  /// was touched last is what is visibly selected.
  void _send() {
    if (widget.busy) return;
    final ids = _pickedIds;
    final text = _text.text.trim();
    if (ids.isEmpty && (text.isEmpty || _typedIsPick)) return;
    setState(() => _sent = true);
    unawaited(
      ids.isEmpty
          ? widget.onAnswer(text: text)
          : widget.onAnswer(optionIds: ids),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Typing and ticking both end in a rebuild, so saving here covers them.
    PageStorage.maybeOf(context)?.writeState(context, <String, Object?>{
      'text': _text.text,
      'picked': _picked.toList(),
    }, identifier: _draftId);
    final theme = CarbonTheme.of(context);
    final ty = theme.typography;
    final c = theme.colors;
    final phone = leadIsPhone(context);
    final hasPick = _pickedIds.isNotEmpty;
    final canSend =
        hasPick || (_text.text.trim().isNotEmpty && !_typedIsPick);
    final children = <Widget>[];

    if (_q.kind == LeadQuestionKind.singleSelect) {
      for (final o in _q.options) {
        children.add(
          LeadRadioRow(
            label: o.label,
            detail: o.description,
            selected: _picked.contains(o.id),
            onPressed: widget.busy
                ? null
                : () => setState(() => _picked = {o.id}),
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
        label: kLeadQuestionAnswerHint,
        placeholder: _isText ? null : kLeadQuestionOtherHint,
        maxLength: 1000,
        maxLines: _q.isSecret ? 1 : 4,
        errorText: !hasPick && _typedIsPick ? kLeadQuestionPickOption : null,
        enabled: !widget.busy,
        onChanged: (value) => setState(() {
          if (value.trim().isNotEmpty) _picked = <String>{};
        }),
      ),
    );
    children.add(
      Align(
        alignment: phone ? Alignment.center : Alignment.centerLeft,
        child: CarbonButton(
          label: kLeadQuestionSend,
          kind: leadButtonKind(
            CarbonButtonKind.primary,
            holdsPrimary: widget.holdsPrimary,
          ),
          expand: phone,
          busy: widget.busy && _sent,
          onPressed: (widget.busy && _sent) || (!widget.busy && canSend)
              ? _send
              : null,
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

class _StackEntry {
  const _StackEntry({
    required this.id,
    required this.at,
    required this.label,
    required this.build,
  });

  /// Stable across state frames, and the same ids [leadPinnedIds] gives.
  final String id;
  final int at;
  final String label;
  final Widget Function() build;
}


/// Every open approval and needs-you card, oldest first, as ONE card with a
/// stepper. Every card stays mounted while another is shown, and while the
/// stack is folded, so a half-typed answer survives a step or a fold.
///
/// Inline (desktop) it is pinned between the chat and the composer, capped at
/// half the room above the keyboard, and `leadNeedsYouFoldedProvider` hides it
/// entirely while a card that was pinned at the fold is still pinned; the
/// status bar's count unfolds it. With [onCloseSheet] it is the
/// body of the phone's sheet: the sheet bounds the height, the fold flag does
/// not apply, and a close button replaces Collapse.
class LeadPinnedStack extends ConsumerStatefulWidget {
  const LeadPinnedStack({
    super.key,
    required this.state,
    this.onCloseLead,
    this.onCloseSheet,
  });

  final LeadStateModel state;

  /// Non-null when the stack is the phone's sheet; closes that sheet.
  final VoidCallback? onCloseSheet;
  final VoidCallback? onCloseLead;

  @override
  ConsumerState<LeadPinnedStack> createState() => _LeadPinnedStackState();
}

class _LeadPinnedStackState extends ConsumerState<LeadPinnedStack> {
  /// Held by id so a card arriving or leaving does not move the user.
  String? _selected;
  int _lastIndex = 0;
  List<String> _ids = const [];

  /// Each card's key by entry id, so a reveal can scroll it into view.
  final Map<String, GlobalKey> _keys = {};

  bool _sheetCloseScheduled = false;

  bool get _sheet => widget.onCloseSheet != null;

  @override
  void initState() {
    super.initState();
    // A reveal set while no stack was mounted never reaches the listener in
    // [build]: the phone opens its sheet for one, and an expanded context panel
    // unmounts the chat.
    final asked = ref.read(leadRevealApprovalProvider);
    if (asked == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reveal(leadApprovalCardId(asked));
    });
  }

  void _fold() => leadFold(ref.container, widget.state);

  void _unfold() => leadUnfold(ref.container, widget.state);

  List<_StackEntry> _entries() {
    final state = widget.state;
    LeadTaskModel? taskOf(String? id) => id == null ? null : state.taskById(id);
    final entries = <_StackEntry>[];
    // The same rules as leadPinnedCardCount, which the status bar's link uses.
    for (final a in state.approvals) {
      if (!leadApprovalPinned(state, a)) continue;
      final task = taskOf(a.taskId);
      entries.add(
        _StackEntry(
          id: leadApprovalCardId(a.id),
          at: a.createdAt,
          label: task?.title ?? kLeadNeedsYouLead,
          build: () => LeadApprovalCard(approval: a, task: task),
        ),
      );
    }
    for (final n in state.needsYou) {
      if (!leadNeedsYouPinned(n)) continue;
      entries.add(
        _StackEntry(
          id: 'needs_you:${n.id}',
          at: n.since,
          label: taskOf(n.taskId)?.title ?? kLeadNeedsYouLead,
          build: () => LeadNeedsYouCard(
            key: ValueKey(n.id),
            item: n,
            state: state,
            onCloseLead: widget.onCloseLead,
            onLeave: widget.onCloseSheet,
          ),
        ),
      );
    }
    entries.sort((a, b) => a.at.compareTo(b.at));
    return entries;
  }

  void _select(String id) => setState(() => _selected = id);

  void _chatAboutThis() {
    final close = widget.onCloseSheet;
    if (close == null) {
      // Folded first so the composer is not behind the keyboard with a tall
      // card above it.
      _fold();
      ref.read(focusAgentInputProvider)?.call();
      return;
    }
    // Read before closing: `ref` is unusable once the sheet is disposed, and
    // the route pop hands focus back to the previous route, which would
    // override a focus request made any earlier than the next frame.
    final focus = ref.read(focusAgentInputProvider);
    close();
    WidgetsBinding.instance.addPostFrameCallback((_) => focus?.call());
  }

  void _clearReveals() {
    if (ref.read(leadRevealApprovalProvider) != null) {
      ref.read(leadRevealApprovalProvider.notifier).set(null);
    }
  }

  /// Selects the named card and unfolds the stack, then scrolls it into view and
  /// gives it focus so a keyboard user lands on its buttons. A card that is not
  /// here (a cancel confirmation is a chat row) is ignored.
  void _reveal(String id) {
    if (_ids.contains(id)) {
      setState(() => _selected = id);
      if (!_sheet) _unfold();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_ids.contains(id)) {
        final target = _keys[id]?.currentContext;
        if (target != null) {
          Scrollable.ensureVisible(target);
          Focus.maybeOf(target)?.requestFocus();
        }
      }
      _clearReveals();
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(leadRevealApprovalProvider, (_, next) {
      if (next != null) _reveal(leadApprovalCardId(next));
    });

    final entries = _entries();
    _ids = [for (final e in entries) e.id];

    final sheet = _sheet;
    final folded =
        !sheet &&
        leadNeedsYouFolded(
          ref.watch(leadNeedsYouFoldedProvider),
          widget.state,
        );
    if (entries.isEmpty) {
      if (sheet && !_sheetCloseScheduled) {
        _sheetCloseScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onCloseSheet?.call();
        });
      }
    } else {
      _sheetCloseScheduled = false;
    }

    if (entries.isEmpty) return const SizedBox.shrink();

    var index = entries.indexWhere((e) => e.id == _selected);
    if (index < 0) {
      // The shown card left: the next one slides into its place.
      index = math.min(_lastIndex, entries.length - 1);
      _selected = entries[index].id;
    }
    _lastIndex = index;

    // A share of what is left above the on-screen keyboard: a hint typed into
    // a stuck card would otherwise squeeze the transcript list to nothing.
    final room =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    final shown = entries[index];
    final column = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
              if (!folded)
                _StepperHeader(
                  position: index + 1,
                  total: entries.length,
                  onPrevious: index > 0
                      ? () => _select(entries[index - 1].id)
                      : null,
                  onNext: index < entries.length - 1
                      ? () => _select(entries[index + 1].id)
                      : null,
                  trailing: sheet
                      ? CarbonButton.iconOnly(
                          icon: const CarbonIcon(CarbonIcons.close),
                          semanticLabel: kLeadStepperClose,
                          kind: CarbonButtonKind.ghost,
                          onPressed: widget.onCloseSheet,
                        )
                      : CarbonButton(
                          label: kLeadStepperCollapse,
                          kind: CarbonButtonKind.ghost,
                          onPressed: _fold,
                        ),
                ),
              Flexible(
                child: Offstage(
                  offstage: folded,
                  child: ExcludeFocus(
                    excluding: folded,
                    // Each card scrolls its own content under this height and
                    // keeps its buttons fixed; a hidden card takes no height.
                    child: LayoutBuilder(
                      builder: (context, box) => Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final e in entries)
                            KeyedSubtree(
                              key: ValueKey(e.id),
                              child: Offstage(
                                offstage: e.id != shown.id,
                                child: ExcludeFocus(
                                  excluding: e.id != shown.id,
                                  // The focus node sits above the keyed
                                  // subtree so a reveal can move focus to the
                                  // card from the key's context.
                                  child: Focus(
                                    skipTraversal: true,
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxHeight: box.maxHeight,
                                      ),
                                      child: KeyedSubtree(
                                        key: _keys.putIfAbsent(
                                          e.id,
                                          GlobalKey.new,
                                        ),
                                        child: e.build(),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // Outside the scroll so a long card never hides the way out of it.
              if (!folded)
                Padding(
                  // Lines up with the card's text.
                  padding: const EdgeInsets.symmetric(
                    horizontal: CarbonSpacing.spacing04,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: CarbonLink(
                      button: true,
                      label: kLeadChatAboutThis,
                      onPressed: _chatAboutThis,
                    ),
                  ),
                ),
          ],
        );
    return Semantics(
      container: true,
      label: kLeadNeedsYouPinnedAria,
      child: sheet
          ? column
          : ConstrainedBox(
              constraints: BoxConstraints(maxHeight: room * 0.5),
              child: column,
            ),
    );
  }
}

/// Presents the needs-you cards as the phone's bottom sheet. The sheet is its
/// own route, so it reads the live state itself, and it never opens on its own.
/// [drafts] outlives the sheet, so a half-picked or half-typed answer is still
/// there when the sheet reopens.
Future<void> showLeadNeedsYouSheet(
  BuildContext context, {
  VoidCallback? onCloseLead,
  PageStorageBucket? drafts,
}) => showCarbonModal<void>(
  context,
  presentation: const CarbonBottomSheetPresentation(),
  builder: (sheetContext) {
    final route = ModalRoute.of(sheetContext);
    // Only while the sheet is the top route: a card can empty the stack while
    // the sheet is already leaving (a swipe, a barrier tap), and a bare pop then
    // would close the chat underneath.
    void close() {
      if (route != null && route.isCurrent) route.navigator?.pop();
    }
    return _NeedsYouSheet(
      drafts: drafts,
      onClose: close,
      onCloseLead: onCloseLead == null
          ? null
          : () {
              close();
              onCloseLead();
            },
    );
  },
);

class _NeedsYouSheet extends ConsumerWidget {
  const _NeedsYouSheet({
    required this.drafts,
    required this.onClose,
    required this.onCloseLead,
  });

  final PageStorageBucket? drafts;
  final VoidCallback onClose;
  final VoidCallback? onCloseLead;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(focusedLeadStateProvider);
    final c = CarbonTheme.of(context).colors;
    // A reconnect briefly yields no state; waiting keeps the sheet from
    // closing under someone mid-answer.
    if (state == null) {
      return const Center(child: CarbonLoading(size: CarbonLoadingSize.small));
    }
    final stack = LeadPinnedStack(
      state: state,
      onCloseLead: onCloseLead,
      onCloseSheet: onClose,
    );
    final drafts = this.drafts;
    return ColoredBox(
      color: c.background,
      child: Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing03),
        child: drafts == null
            ? stack
            : PageStorage(bucket: drafts, child: stack),
      ),
    );
  }
}

/// "2 of 4", the step buttons and the [trailing] control (Collapse inline, a
/// close button in the sheet).
class _StepperHeader extends StatelessWidget {
  const _StepperHeader({
    required this.position,
    required this.total,
    required this.onPrevious,
    required this.onNext,
    required this.trailing,
  });

  final int position;
  final int total;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final ty = theme.typography;
    // One card has nowhere to step to, so it says how many instead of where.
    final stepping = total > 1;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.layer01,
        border: Border.all(color: c.borderSubtle01),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: CarbonSpacing.spacing04,
        ),
        child: Row(
          children: [
            Text(
              stepping
                  ? leadStepperPosition(position, total)
                  : leadStatusNeedYou(total),
              style: ty.label.copyWith(color: c.textPrimary),
            ),
            const Spacer(),
            if (stepping) ...[
              CarbonButton.iconOnly(
                icon: const CarbonIcon(CarbonIcons.chevronLeft),
                semanticLabel: kLeadStepperPrevious,
                onPressed: onPrevious,
              ),
              CarbonButton.iconOnly(
                icon: const CarbonIcon(CarbonIcons.chevronRight),
                semanticLabel: kLeadStepperNext,
                onPressed: onNext,
              ),
            ],
            trailing,
          ],
        ),
      ),
    );
  }
}


/// Replaces the Lead chat when the bridge could not read the lead's data.
/// Reset keeps the unreadable file aside, but the tasks in it leave the app, so
/// it is confirmed first.
class LeadStoreUnreadableCard extends ConsumerStatefulWidget {
  const LeadStoreUnreadableCard({super.key});

  @override
  ConsumerState<LeadStoreUnreadableCard> createState() =>
      _LeadStoreUnreadableCardState();
}

class _LeadStoreUnreadableCardState
    extends ConsumerState<LeadStoreUnreadableCard> {
  bool _busy = false;

  Future<void> _reset() async {
    final actions = LeadActions.of(context, ref);
    final confirmed = await showCarbonConfirm(
      context,
      title: kLeadReset,
      body: kLeadResetBody,
      confirmLabel: kLeadResetConfirm,
      danger: true,
    );
    if (!confirmed || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await actions.resetStore();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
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
                busy: _busy,
                onPressed: () => unawaited(_reset()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
