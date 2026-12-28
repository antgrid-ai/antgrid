import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart' show openLeadTasks;
import '../../lead/lead_primary.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import '../../util/relative_time.dart';
import 'lead_decision_list.dart';
import 'lead_issue_link.dart';
import 'lead_question_choices.dart';
import 'lead_stop_line.dart';

/// A to-do list the lead proposes, in full, with the one OK that confirms it.
///
/// The header in the state frame carries only titles; the goals the OK
/// covers are read with `get_plan`, so the button stays off until the
/// owner can see everything it approves.
class LeadPlanCard extends ConsumerStatefulWidget {
  const LeadPlanCard({
    super.key,
    required this.plan,
    required this.state,
    this.holdsPrimary = true,
  });

  final LeadPlanHeaderModel plan;
  final LeadStateModel state;

  /// False draws the buttons a step quieter, because something else on screen
  /// holds the chat's one primary button.
  final bool holdsPrimary;

  @override
  ConsumerState<LeadPlanCard> createState() => _LeadPlanCardState();
}

class _LeadPlanCardState extends ConsumerState<LeadPlanCard> {
  List<LeadChoiceAnswer>? _answers;
  bool _busy = false;

  String? get _file => leadPlanSourceName(widget.plan);

  Future<void> _confirm() async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    final answers = _answers;
    setState(() => _busy = true);
    await actions.confirmPlan(widget.plan.id, [
      for (final a in answers ?? const <LeadChoiceAnswer>[])
        (
          questionId: _splitKey(a.questionId).questionId,
          optionId: a.optionId,
          text: a.text,
          needsYouId: _splitKey(a.questionId).rowId,
        ),
    ]);
    if (mounted) setState(() => _busy = false);
  }

  // Every row numbers its questions from q1, so a question is told apart from
  // another row's by the row it belongs to.
  static String _key(String rowId, String questionId) => '$rowId/$questionId';

  static ({String rowId, String questionId}) _splitKey(String key) {
    final at = key.lastIndexOf('/');
    return (rowId: key.substring(0, at), questionId: key.substring(at + 1));
  }

  /// The open questions the lead asked while drafting this plan.
  List<LeadNeedsYouModel> _questionRows() => [
    for (final n in widget.state.needsYou)
      if (widget.plan.questionIds.contains(n.id) &&
          n.kind == LeadNeedsYouKind.leadQuestion &&
          n.resolvedAt == null &&
          n.ask != null)
        n,
  ];

  BoxDecoration _frame(CarbonThemeData t) => BoxDecoration(
    color: t.colors.layer01,
    border: Border.all(color: t.colors.borderSubtle01),
  );

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final plan = widget.plan;
    if (leadPlanWaits(plan)) {
      return DecoratedBox(
        decoration: _frame(t),
        child: Padding(
          padding: const EdgeInsets.all(CarbonSpacing.spacing04),
          child: _waiting(context, t),
        ),
      );
    }
    if (plan.status == LeadPlanStatus.replaced) {
      return Text(
        leadPlanConfirmedHeading(_file, plan.itemCount),
        style: t.typography.body.copyWith(color: t.colors.textSecondary),
      );
    }
    return _confirmed(context, t);
  }

  Widget _confirmed(BuildContext context, CarbonThemeData t) {
    final plan = widget.plan;
    final sessionId = widget.state.lead?.sessionId;
    return DecoratedBox(
      decoration: _frame(t),
      child: Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing04),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              leadPlanConfirmedHeading(_file, plan.itemCount),
              style: t.typography.heading.copyWith(color: t.colors.textPrimary),
            ),
            const SizedBox(height: CarbonSpacing.spacing02),
            Text(
              leadPlanConfirmed(
                clockTime(leadTime(plan.confirmedAt ?? plan.at)),
                plan.answered,
              ),
              style: t.typography.body.copyWith(color: t.colors.textSecondary),
            ),
            if (sessionId != null) ...[
              const SizedBox(height: CarbonSpacing.spacing02),
              CarbonLink(
                label: kLeadOpenTasks,
                icon: const CarbonIcon(CarbonIcons.arrowRight),
                button: true,
                onPressed: () => openLeadTasks(
                  context,
                  ref,
                  sessionId,
                  group: LeadTaskGroup.upNext,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _waiting(BuildContext context, CarbonThemeData t) {
    final c = t.colors;
    final plan = widget.plan;
    final phone = leadIsPhone(context);
    final loaded = ref.watch(leadPlanProvider(plan.id));
    final model = loaded.value;
    final rows = _questionRows();
    final questions = [
      for (final r in rows)
        for (final q in r.ask!.questions)
          LeadChoiceQuestion(
            id: _key(r.id, q.id),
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
    ];
    final itemIndex = [
      for (final r in rows)
        if (r.ask!.itemIndex != null) r.ask!.itemIndex!,
    ].firstOrNull;
    final itemTitle = model != null &&
            itemIndex != null &&
            itemIndex >= 0 &&
            itemIndex < model.items.length
        ? model.items[itemIndex].title
        : leadPlanHeading(_file);

    final canConfirm =
        model != null && !_busy && (questions.isEmpty || _answers != null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Flexible(
              child: Semantics(
                header: true,
                child: Text(
                  leadPlanHeading(_file),
                  style: t.typography.heading.copyWith(color: c.textPrimary),
                ),
              ),
            ),
            if (plan.sourceKind == LeadPlanSourceKind.tracker) ...[
              const SizedBox(width: CarbonSpacing.spacing03),
              const CarbonTag(
                label: kLeadFromTracker,
                size: CarbonTagSize.small,
                color: CarbonTagColor.gray,
              ),
            ],
          ],
        ),
        if (model != null && model.intro.isNotEmpty) ...[
          const SizedBox(height: CarbonSpacing.spacing02),
          Text(
            model.intro,
            style: t.typography.body.copyWith(color: c.textSecondary),
          ),
        ],
        const SizedBox(height: CarbonSpacing.spacing04),
        if (model == null)
          for (var i = 0; i < plan.itemTitles.length; i++)
            _itemHeader(t, i, plan.itemTitles[i], null)
        else
          ..._items(t, model),
        if (model == null && loaded.isLoading)
          const Padding(
            padding: EdgeInsets.only(top: CarbonSpacing.spacing03),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: CarbonLoading(size: CarbonLoadingSize.small),
            ),
          ),
        if (model == null && !loaded.isLoading)
          Padding(
            padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    kLeadCouldNotReach,
                    style: t.typography.helper.copyWith(color: c.textHelper),
                  ),
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
                CarbonLink(
                  label: kLeadRetry,
                  size: CarbonLinkSize.small,
                  button: true,
                  onPressed: () => ref.invalidate(leadPlanProvider(plan.id)),
                ),
              ],
            ),
          ),
        if (model != null && model.leftOut.isNotEmpty) ...[
          const SizedBox(height: CarbonSpacing.spacing03),
          Text(
            leadLeftOut(model.leftOut.length),
            style: t.typography.label.copyWith(color: c.textSecondary),
          ),
          for (final l in model.leftOut)
            Text(
              leadLeftOutRow(l.text, l.why),
              style: t.typography.body.copyWith(color: c.textSecondary),
            ),
        ],
        if (questions.isNotEmpty) ...[
          const SizedBox(height: CarbonSpacing.spacing04),
          Text(
            leadPlanQuestions(questions.length, itemTitle),
            style: t.typography.label.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: CarbonSpacing.spacing02),
          LeadQuestionChoices(
            questions: questions,
            sendLabel: kLeadStartTask,
            onChanged: (answers) {
              if (mounted) setState(() => _answers = answers);
            },
          ),
        ],
        const SizedBox(height: CarbonSpacing.spacing04),
        Text(
          kLeadPlanOkNote,
          style: t.typography.helper.copyWith(color: c.textHelper),
        ),
        const SizedBox(height: CarbonSpacing.spacing03),
        Align(
          alignment: phone
              ? AlignmentDirectional.center
              : AlignmentDirectional.centerStart,
          child: CarbonButton(
            label: kLeadStartTask,
            kind: leadButtonKind(
              CarbonButtonKind.primary,
              holdsPrimary: widget.holdsPrimary,
            ),
            expand: phone,
            busy: _busy,
            onPressed: _busy || canConfirm
                ? () => unawaited(_confirm())
                : null,
          ),
        ),
        const SizedBox(height: CarbonSpacing.spacing03),
        Text(
          kLeadPlanChangeHint,
          style: t.typography.helper.copyWith(color: c.textHelper),
        ),
      ],
    );
  }

  Widget _itemHeader(
    CarbonThemeData t,
    int i,
    String title,
    String? orderNote,
  ) {
    final c = t.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing02),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: CarbonSpacing.spacing06,
            child: Text(
              '${i + 1}',
              style: t.typography.code.copyWith(color: c.textSecondary),
            ),
          ),
          Expanded(
            child: Text.rich(
              TextSpan(
                style: t.typography.body.copyWith(color: c.textPrimary),
                children: [
                  TextSpan(text: title),
                  if (orderNote != null && orderNote.isNotEmpty)
                    TextSpan(
                      text: ' · $orderNote',
                      style: TextStyle(
                        color: i == 0 ? c.supportSuccess : c.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _items(CarbonThemeData t, LeadPlanModel model) {
    final c = t.colors;
    final body = t.typography.body.copyWith(color: c.textSecondary);
    final out = <Widget>[];
    for (var i = 0; i < model.items.length; i++) {
      final item = model.items[i];
      final live = [
        for (final id in item.decisionIds)
          if (widget.state.decisionById(id)?.isLive ?? false)
            widget.state.decisionById(id)!,
      ];
      out.add(_itemHeader(t, i, item.title, item.orderNote));
      out.add(
        Padding(
          padding: const EdgeInsets.only(
            left: CarbonSpacing.spacing06,
            bottom: CarbonSpacing.spacing03,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (item.why != null && item.why!.isNotEmpty)
                Text(item.why!, style: body),
              for (final g in item.goals) ...[
                Text(leadPlanGoal(g.quote), style: body),
                if (g.stop case final stop? when g != item.goals.last)
                  LeadStopLine(stop: stop),
              ],
              if (item.link != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: LeadIssueLink(link: item.link!, showTag: false),
                ),
              if (item.landsOn != null && !item.landsOn!.isNewBranch)
                Text.rich(
                  TextSpan(
                    style: body,
                    children: [
                      const TextSpan(text: kLeadLandsOnPrefix),
                      TextSpan(
                        text: item.landsOn!.branch,
                        style: t.typography.code.copyWith(
                          color: c.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              if (live.isNotEmpty) ...[
                const SizedBox(height: CarbonSpacing.spacing02),
                Text(
                  kLeadDecisionsOnDraft,
                  style: t.typography.label.copyWith(color: c.textSecondary),
                ),
                LeadDecisionList(
                  live: live,
                  mode: LeadDecisionListMode.readOnly,
                ),
              ],
            ],
          ),
        ),
      );
    }
    out.addAll(_newBranchNotes(t, model));
    return out;
  }

  /// One note per item worked on a new branch.
  Iterable<Widget> _newBranchNotes(CarbonThemeData t, LeadPlanModel model) {
    return [
      for (var i = 0; i < model.items.length; i++)
        if (model.items[i].landsOn case final lands? when lands.isNewBranch)
          Padding(
            padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
            child: Text.rich(
              TextSpan(
                style: t.typography.body.copyWith(
                  color: t.colors.textSecondary,
                ),
                children: _noteSpans(t, lands.branch, lands.from ?? '', i + 1),
              ),
            ),
          ),
    ];
  }

  /// The note with its branch names in the code face.
  List<InlineSpan> _noteSpans(
    CarbonThemeData t,
    String name,
    String from,
    int item,
  ) {
    final note = leadPlanNewBranchNote(item, name, from);
    final mono = t.typography.code.copyWith(color: t.colors.textPrimary);
    final spans = <InlineSpan>[];
    var rest = note;
    for (final word in [name, from]) {
      if (word.isEmpty) continue;
      final at = rest.indexOf(word);
      if (at < 0) continue;
      spans.add(TextSpan(text: rest.substring(0, at)));
      spans.add(TextSpan(text: word, style: mono));
      rest = rest.substring(at + word.length);
    }
    spans.add(TextSpan(text: rest));
    return spans;
  }
}
