import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_primary.dart';
import '../../lead/lead_reply_actions.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../lead/open_lead.dart' show openLeadChat;
import '../../models/lead_state.dart';
import '../../providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import '../../providers/sessions.dart' show activeSessionProvider;
import '../../util/relative_time.dart' show clockTime;
import '../carbon_disclosure_button.dart';

/// What sits under an owner message: what it started, changed or was passed on
/// to, and what the Lead took for granted.
class LeadTriageLine extends StatelessWidget {
  const LeadTriageLine({super.key, required this.content});

  final LeadTriageContent content;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final quiet = theme.typography.body.copyWith(
      color: theme.colors.textSecondary,
    );
    if (content.retried) return Text(kLeadTryAgainDone, style: quiet);
    final (retried: _, :tag, :assumed) = content;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tag != null) CarbonTag(label: tag, size: CarbonTagSize.small),
        if (assumed != null)
          Padding(
            padding: EdgeInsets.only(
              top: tag == null ? 0 : CarbonSpacing.spacing02,
            ),
            child: Text(leadAssumed(assumed), style: quiet),
          ),
      ],
    );
  }
}

/// The quiet line that says the Lead answered an agent's question itself.
class LeadAnsweredLine extends StatefulWidget {
  const LeadAnsweredLine({super.key, required this.answer, required this.task});

  final LeadAnswerSummary answer;
  final LeadTaskModel task;

  @override
  State<LeadAnsweredLine> createState() => _LeadAnsweredLineState();
}

class _LeadAnsweredLineState extends State<LeadAnsweredLine> {
  bool _open = false;

  String _line() {
    final name = widget.task.short.isEmpty
        ? widget.task.title
        : widget.task.short;
    final basis = widget.answer.basis;
    final at = leadTime(basis.at ?? widget.answer.at);
    switch (basis.kind) {
      case LeadAnswerBasisKind.userWords:
        return leadAnsweredLine(
          name,
          widget.answer.summary,
          leadBasisYourWords(clockTime(at)),
        );
      case LeadAnswerBasisKind.goal:
        return leadAnsweredLine(
          name,
          widget.answer.summary,
          leadBasisGoal(basis.goalTitle ?? widget.task.title),
        );
      case LeadAnswerBasisKind.decision:
        return leadAnsweredLine(
          name,
          widget.answer.summary,
          leadBasisDecision(clockTime(at)),
        );
      case LeadAnswerBasisKind.yourCall:
      case LeadAnswerBasisKind.unknown:
        return leadAnsweredItsCall(name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final quiet = t.typography.body.copyWith(color: t.colors.textSecondary);
    final question = widget.answer.agentQuestion;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(_line(), style: quiet),
        if (question.isNotEmpty)
          CarbonDisclosureButton(
            size: CarbonButtonSize.small,
            label: _open ? kLeadHideAgentsQuestion : kLeadSeeQuestion,
            open: _open,
            onPressed: () => setState(() => _open = !_open),
          ),
        if (_open) ...[
          const SizedBox(height: CarbonSpacing.spacing02),
          Text(
            question,
            style: t.typography.code.copyWith(color: t.colors.textSecondary),
          ),
          if (widget.answer.reason.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing02),
            Text(widget.answer.reason, style: quiet),
          ],
        ],
      ],
    );
  }
}

/// The caption above an owner message that answers an agent's question.
class LeadAnswerCaption extends StatelessWidget {
  const LeadAnswerCaption({super.key, required this.question});

  final String question;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Text(
      leadAnswerTo(question),
      style: t.typography.body.copyWith(color: t.colors.textSecondary),
    );
  }
}

/// Opens a chat that took over from another tool's Lead. The earlier chat is
/// the session this one was forked from; it is offered only while the app
/// knows that session.
class LeadSwitchedCaption extends StatelessWidget {
  const LeadSwitchedCaption({super.key, required this.from, this.at});

  final String from;
  final DateTime? at;

  @override
  Widget build(BuildContext context) {
    final at = this.at;
    return _LeadForkCaption(
      text: [leadSwitchedFrom(from), if (at != null) clockTime(at)].join(' · '),
      linkLabel: kLeadEarlierConversation,
    );
  }
}

/// The first line of a Lead chat the user started fresh, linking the chat it
/// replaced; the same fork link a switched Lead shows.
class LeadStartedFreshCaption extends StatelessWidget {
  const LeadStartedFreshCaption({super.key});

  @override
  Widget build(BuildContext context) =>
      const _LeadForkCaption(text: kLeadStartedFresh, linkLabel: kLeadPreviousChat);
}

class _LeadForkCaption extends ConsumerWidget {
  const _LeadForkCaption({required this.text, required this.linkLabel});

  final String text;
  final String linkLabel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final active = ref.watch(
      activeSessionProvider.select(
        (s) => s == null ? null : (id: s.id, from: s.forkedFromSessionId),
      ),
    );
    final earlier =
        active?.from ??
        (active == null ? null : ref.watch(leadFreshFromProvider(active.id)));
    final entryId = ref.watch(selectedRegistrationIdProvider);
    final style = t.typography.body.copyWith(color: t.colors.textSecondary);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(text, style: style),
        if (earlier != null && entryId != null) ...[
          Text(' · ', style: style),
          CarbonLink(
            label: linkLabel,
            button: true,
            onPressed: () => unawaited(
              openLeadChat(
                context,
                ref.container,
                entryId: entryId,
                sessionId: earlier,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// The in-chat decision for a cancel the lead raised: cancelling a task with
/// unmerged commits always asks the user first.
class LeadCancelConfirmCard extends ConsumerStatefulWidget {
  const LeadCancelConfirmCard({
    super.key,
    required this.needsYou,
    required this.task,
    this.holdsPrimary = true,
  });

  final LeadNeedsYouModel needsYou;
  final LeadTaskModel task;

  /// False draws the buttons a step quieter, because something else on screen
  /// holds the chat's one primary button.
  final bool holdsPrimary;

  @override
  ConsumerState<LeadCancelConfirmCard> createState() =>
      _LeadCancelConfirmCardState();
}

class _LeadCancelConfirmCardState extends ConsumerState<LeadCancelConfirmCard> {
  /// The choice whose request is running.
  String? _pending;

  Future<void> _choose(String choice) async {
    if (_pending != null) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _pending = choice);
    try {
      await actions.answerNeedsYou(widget.needsYou.id, choice);
    } finally {
      if (mounted) setState(() => _pending = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final needsYou = widget.needsYou;
    final task = widget.task;
    final holdsPrimary = widget.holdsPrimary;
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final detail = needsYou.detail;
    final commits = detail['commits'];
    final branches = detail['branches'];
    final base = detail['base'];
    final body = leadCancelConfirmBody(
      commits is num ? commits.toInt() : 0,
      [
        if (branches is String)
          for (final b in branches.split(','))
            if (b.trim().isNotEmpty) b.trim(),
      ],
      base: base is String && base.isNotEmpty ? base : null,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.layer01,
        border: Border.all(color: colors.borderSubtle01),
      ),
      child: Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing05),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              leadCancelConfirmTitle(task.short),
              style: theme.typography.heading.copyWith(
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: CarbonSpacing.spacing03),
            Text(
              body,
              style: theme.typography.body.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: CarbonSpacing.spacing05),
            Wrap(
              spacing: CarbonSpacing.spacing03,
              runSpacing: CarbonSpacing.spacing03,
              children: [
                CarbonButton(
                  kind: leadButtonKind(
                    CarbonButtonKind.danger,
                    holdsPrimary: holdsPrimary,
                  ),
                  label: kLeadCancelTask,
                  busy: _pending == 'cancel_task',
                  onPressed: _pending == null || _pending == 'cancel_task'
                      ? () => unawaited(_choose('cancel_task'))
                      : null,
                ),
                CarbonButton(
                  kind: leadButtonKind(
                    CarbonButtonKind.secondary,
                    holdsPrimary: holdsPrimary,
                  ),
                  label: kLeadKeepWorking,
                  busy: _pending == 'keep_working',
                  onPressed: _pending == null || _pending == 'keep_working'
                      ? () => unawaited(_choose('keep_working'))
                      : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
