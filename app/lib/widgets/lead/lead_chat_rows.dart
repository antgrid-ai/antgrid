import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart';
import '../../lead/lead_primary.dart';
import '../../lead/lead_reply_actions.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../lead/open_lead.dart' show openLeadChat;
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart' show LeadTaskGroup;
import '../../providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import '../../providers/sessions.dart' show activeSessionProvider;
import '../../util/relative_time.dart' show clockTime;
import '../carbon_disclosure_button.dart';
import '../transcript/rows/message_row.dart' show MessageFooter;
import '../transcript/transcript_carbon_kit.dart'
    show transcriptFooterLineHeight;

/// What sits under the reply to an owner message: what the message started,
/// changed or was passed on to, and what the Lead took for granted.
MessageFooter leadTriageFooter(String sessionId, LeadTriageContent content) {
  final (:retried, :assumed, :task, :newTasks) = content;
  final said = retried
      ? kLeadTryAgainDone
      : assumed == null
      ? null
      : leadAssumed(assumed);
  if (said != null && task == null && newTasks == null) {
    return (note: null, line: _TriageText(said, last: true));
  }
  return (
    note: said == null ? null : _TriageText(said),
    line: _TriageLink(sessionId: sessionId, content: content),
  );
}

TextStyle _quiet(CarbonThemeData theme) =>
    theme.typography.body.copyWith(color: theme.colors.textSecondary);

class _TriageText extends StatelessWidget {
  const _TriageText(this.text, {this.last = false});

  final String text;

  /// Nothing follows, so the row's actions sit beside its last line.
  final bool last;

  @override
  Widget build(BuildContext context) {
    final style = _quiet(CarbonTheme.of(context));
    final textLine =
        MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!;
    final inset = (transcriptFooterLineHeight(context) - textLine) / 2;
    return Padding(
      padding: EdgeInsets.only(top: inset, bottom: last ? inset : 0),
      child: Text(text, style: style),
    );
  }
}

class _TriageLink extends ConsumerWidget {
  const _TriageLink({required this.sessionId, required this.content});

  final String sessionId;
  final LeadTriageContent content;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final link = switch ((content.task, content.newTasks)) {
      (final task?, _) => _TaskPhrase(
        task: task,
        style: _quiet(CarbonTheme.of(context)),
        onOpen: () => switch (task.openId) {
          final taskId? => openLeadTask(
            context,
            ref,
            sessionId: sessionId,
            taskId: taskId,
          ),
          null => openLeadTasks(
            context,
            ref,
            sessionId,
            group: LeadTaskGroup.upNext,
          ),
        },
      ),
      (_, final count?) => CarbonLink(
        label: leadTriageNewTasks(count),
        onPressed: () => openLeadTasks(context, ref, sessionId),
      ),
      _ => const SizedBox.shrink(),
    };
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: transcriptFooterLineHeight(context),
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: 1,
        heightFactor: 1,
        child: link,
      ),
    );
  }
}

/// A few quiet words, then the task's name, which opens it.
class _TaskPhrase extends StatelessWidget {
  const _TaskPhrase({
    required this.task,
    required this.style,
    required this.onOpen,
  });

  final LeadTriageTask task;
  final TextStyle style;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final prefix = task.prefix;
    final name = task.name;
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          // Capped so that large text cannot push the name off the line.
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.6),
            child: ExcludeSemantics(
              child: Text(
                prefix,
                style: style,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          // Stands for a space, so it grows with the text.
          SizedBox(
            width: MediaQuery.textScalerOf(
              context,
            ).scale(CarbonSpacing.spacing02),
          ),
          Flexible(
            child: CarbonLink(
              label: name,
              semanticLabel: '$prefix $name',
              onPressed: onOpen,
            ),
          ),
        ],
      ),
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

/// Above a sent message that handed a session over.
class LeadHandOverCaption extends StatelessWidget {
  const LeadHandOverCaption({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Text(
      leadHandOverNote(name),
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
    final active = ref.watch(
      activeSessionProvider.select(
        (s) => s == null ? null : (id: s.id, from: s.forkedFromSessionId),
      ),
    );
    final earlier =
        active?.from ??
        (active == null ? null : ref.watch(leadFreshFromProvider(active.id)));
    final entryId = ref.watch(selectedRegistrationIdProvider);
    return LeadLinkCaption(
      text: text,
      linkLabel: linkLabel,
      onPressed: earlier == null || entryId == null
          ? null
          : () => unawaited(
              openLeadChat(
                context,
                ref.container,
                entryId: entryId,
                sessionId: earlier,
              ),
            ),
    );
  }
}

/// A quiet line of the chat, ending in a link while [onPressed] is set.
class LeadLinkCaption extends StatelessWidget {
  const LeadLinkCaption({
    super.key,
    required this.text,
    required this.linkLabel,
    this.linkSemanticLabel,
    required this.onPressed,
  });

  final String text;
  final String linkLabel;
  final String? linkSemanticLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final style = t.typography.body.copyWith(color: t.colors.textSecondary);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(text, style: style),
        if (onPressed != null) ...[
          Text(' · ', style: style),
          CarbonLink(
            label: linkLabel,
            semanticLabel: linkSemanticLabel,
            button: true,
            onPressed: onPressed,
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
