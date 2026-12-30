import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show TextCapitalization;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_report_view.dart';
import '../../lead/lead_strings.dart';
import '../../models/lead_state.dart';
import '../../providers/lead_answer.dart';
import '../composer/composer_summary.dart' show measureTextWidth;
import '../transcript/markdown_body.dart';
import 'lead_answer_section.dart';
import 'lead_evidence_rows.dart';
import 'lead_glyph.dart';
import 'lead_row_press.dart';
import 'lead_selectable.dart';

/// Why the Lead itself changed [g], or null. A swapped goal has none of its
/// own: its successor says why, and what it still carries is an earlier reason.
String? leadGoalChange(LeadGoalModel g) {
  final why = g.changedBecause;
  if (why == null || why.isEmpty) return null;
  if (g.state == LeadGoalState.dropped) {
    return g.replacedBy == null ? leadGoalDropped(why) : null;
  }
  return g.replaces == null ? leadGoalAdded(why) : leadGoalChanged(why);
}

/// How a goal of a finished task was read and why it was changed.
List<Widget> leadGoalNotes(BuildContext context, LeadGoalModel g) {
  final t = CarbonTheme.of(context);
  final style = t.typography.helper.copyWith(color: t.colors.textHelper);
  final assumed = g.assumed;
  return [
    if (assumed != null && assumed.isNotEmpty)
      Text(leadAssumed(assumed), style: style),
    if (leadGoalChange(g) case final change?) Text(change, style: style),
  ];
}

/// The goals of a finished task that had several: one row each, which opens
/// that goal's own report in place.
class LeadReviewGoals extends ConsumerStatefulWidget {
  const LeadReviewGoals({
    super.key,
    required this.taskId,
    required this.hasReport,
    required this.goals,
    required this.allGoals,
    required this.rowKey,
    required this.onReveal,
  });

  final String taskId;
  final bool hasReport;

  /// The goals to list, dropped ones the page still shows included.
  final List<LeadGoalModel> goals;
  final List<LeadGoalModel> allGoals;
  final Key Function(String goalId) rowKey;
  final void Function(String goalId) onReveal;

  @override
  ConsumerState<LeadReviewGoals> createState() => _LeadReviewGoalsState();
}

class _LeadReviewGoalsState extends ConsumerState<LeadReviewGoals> {
  final _open = <String>{};
  final _markdown = <(String, int), TranscriptMarkdownCache>{};

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final quiet = t.typography.body.copyWith(color: c.textSecondary);
    final answer = widget.hasReport
        ? ref.watch(leadAnswerProvider(widget.taskId))
        : null;
    final kept = answer?.value;
    final byId = {for (final g in widget.allGoals) g.id: g};

    return Semantics(
      container: true,
      // Else an open report is read as part of the heading.
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const LeadSectionHeading(kLeadGoalsHeading),
          const SizedBox(height: CarbonSpacing.spacing02),
          if (kept?.olderDropped ?? false)
            Text(kLeadAnswersDropped, style: quiet),
          for (final g in widget.goals)
            KeyedSubtree(
              key: widget.rowKey(g.id),
              child: _row(
                context,
                g,
                reports: [
                  for (final a in kept?.answers ?? const <LeadAnswer>[])
                    if (a.goals.any((goal) => goal.id == g.id)) a,
                ],
                replacedBy: g.state == LeadGoalState.dropped
                    ? byId[g.replacedBy]
                    : null,
              ),
            ),
          if (answer != null &&
              answer.isLoading &&
              (kept == null || answer.hasError))
            const CarbonInlineLoading(status: CarbonInlineLoadingStatus.active)
          else if (answer != null && answer.hasError)
            LeadReportFailure(taskId: widget.taskId, error: answer.error),
        ],
      ),
    );
  }

  Widget _row(
    BuildContext context,
    LeadGoalModel g, {
    required List<LeadAnswer> reports,
    required LeadGoalModel? replacedBy,
  }) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final body = t.typography.body.copyWith(color: c.textPrimary);
    final quiet = body.copyWith(color: c.textSecondary);
    final struck = g.state == LeadGoalState.dropped;
    final line = g.state == LeadGoalState.done ? g.proofLine : null;
    final open = reports.isNotEmpty && _open.contains(g.id);
    // The width of the icons beside the page's headings, so all text on the
    // page starts at one edge.
    final glyphWidth = t.iconSize;
    final indent = glyphWidth + CarbonSpacing.spacing03;

    final head = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: glyphWidth,
          child: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: CarbonSpacing.spacing01),
              child: LeadGlyph(
                state: switch (g.state) {
                  LeadGoalState.done => LeadTaskState.done,
                  LeadGoalState.active => LeadTaskState.working,
                  _ => LeadTaskState.queued,
                },
                semanticLabel: leadGoalStateWord(g.state),
              ),
            ),
          ),
        ),
        const SizedBox(width: CarbonSpacing.spacing03),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                g.title,
                style: struck
                    ? quiet.copyWith(decoration: TextDecoration.lineThrough)
                    : body,
              ),
              if (line != null && line.isNotEmpty) Text(line, style: quiet),
            ],
          ),
        ),
        if (reports.isNotEmpty) ...[
          const SizedBox(width: CarbonSpacing.spacing03),
          CarbonIcon(open ? CarbonIcons.chevronUp : CarbonIcons.chevronDown),
        ],
      ],
    );
    final padded = Padding(
      padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing03),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: reports.isEmpty
              ? 0
              : t.controlHeight - 2 * CarbonSpacing.spacing03,
        ),
        child: head,
      ),
    );

    final extras = [
      if (replacedBy != null)
        CarbonLink(
          label: leadReplacedBy(replacedBy.title),
          size: CarbonLinkSize.small,
          button: true,
          onPressed: () => widget.onReveal(replacedBy.id),
        ),
      ...leadGoalNotes(context, g),
      if (g.state == LeadGoalState.done)
        LeadEvidenceRows(taskId: widget.taskId, goal: g),
      if (open)
        Padding(
          padding: const EdgeInsets.symmetric(
            vertical: CarbonSpacing.spacing02,
          ),
          child: LeadSelectable(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              spacing: CarbonSpacing.spacing05,
              children: [
                for (final (i, a) in reports.indexed)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    spacing: CarbonSpacing.spacing03,
                    children: [
                      _markdown
                          .putIfAbsent((g.id, i), TranscriptMarkdownCache.new)
                          .of(leadReportView(a.text).full, prose: body),
                      if (a.endCut) Text(kLeadAnswerEndCut, style: quiet),
                    ],
                  ),
              ],
            ),
          ),
        ),
    ];

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: t.borderSubtle(CarbonLayer.of(context))),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (reports.isEmpty)
            padded
          else
            CarbonInteraction(
              onPressed: () => setState(
                () => open ? _open.remove(g.id) : _open.add(g.id),
              ),
              expanded: open,
              builder: (context, interaction, child) => LeadRowSurface(
                fill: leadRowFill(context, interaction),
                focusVisible: interaction.focusVisible,
                child: child!,
              ),
              child: padded,
            ),
          if (extras.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(left: indent),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: extras,
              ),
            ),
        ],
      ),
    );
  }
}

/// What ends a finished task: Mark done, a follow-up, and under them what
/// closing deletes and when it closes by itself.
class LeadTaskFooter extends StatelessWidget {
  const LeadTaskFooter({
    super.key,
    required this.closeLabel,
    required this.onClose,
    required this.helper,
    required this.phone,
    this.quiet = false,
    this.followButtonFocus,
    this.onOpenFollowUp,
    this.following = false,
    this.controller,
    this.fieldFocus,
    this.placeholder,
    this.sending = false,
    this.onSend,
    this.onCancelFollowUp,
  });

  final String closeLabel;
  final VoidCallback? onClose;

  /// The sentences on what closing deletes and the date it happens by itself,
  /// as far as each is known.
  final List<String> helper;
  final bool phone;

  /// Something above holds the page's primary button, so none here is one.
  final bool quiet;

  final FocusNode? followButtonFocus;

  /// Null leaves the follow-up out.
  final VoidCallback? onOpenFollowUp;

  /// The follow-up field is up, in place of the buttons.
  final bool following;
  final TextEditingController? controller;
  final FocusNode? fieldFocus;
  final String? placeholder;
  final bool sending;
  final VoidCallback? onSend;
  final VoidCallback? onCancelFollowUp;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: t.borderSubtle(CarbonLayer.of(context))),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing05),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: following
              ? _followUp()
              : [
                  _buttons(context, t),
                  if (helper.isNotEmpty)
                    const SizedBox(height: CarbonSpacing.spacing04),
                  if (helper.isNotEmpty)
                    Text(
                      helper.join(' '),
                      style: t.typography.helper.copyWith(
                        color: t.colors.textSecondary,
                      ),
                    ),
                ],
        ),
      ),
    );
  }

  List<Widget> _followUp() {
    final size = phone ? CarbonButtonSize.large : CarbonButtonSize.medium;
    Widget button({required bool enabled}) => CarbonButton(
      label: kLeadQuestionSend,
      kind: quiet ? CarbonButtonKind.tertiary : CarbonButtonKind.primary,
      size: size,
      expand: phone,
      busy: sending,
      onPressed: enabled ? onSend : null,
    );
    final field = controller;
    final send = field == null
        ? button(enabled: false)
        : ListenableBuilder(
            listenable: field,
            builder: (context, _) =>
                button(enabled: sending || field.text.trim().isNotEmpty),
          );
    final cancel = CarbonButton(
      label: kLeadCancel,
      kind: CarbonButtonKind.ghost,
      size: size,
      onPressed: onCancelFollowUp,
    );
    return [
      CarbonTextInput(
        controller: controller,
        focusNode: fieldFocus,
        label: kLeadFollowUpField,
        placeholder: placeholder,
        variant: CarbonTextInputVariant.multiline,
        minLines: 2,
        maxLines: 6,
        textCapitalization: TextCapitalization.sentences,
      ),
      const SizedBox(height: CarbonSpacing.spacing04),
      if (phone)
        Row(
          children: [
            Expanded(child: send),
            const SizedBox(width: CarbonSpacing.spacing03),
            cancel,
          ],
        )
      else
        Wrap(
          spacing: CarbonSpacing.spacing03,
          runSpacing: CarbonSpacing.spacing03,
          children: [send, cancel],
        ),
    ];
  }

  Widget _buttons(BuildContext context, CarbonThemeData t) {
    final size = phone ? CarbonButtonSize.large : CarbonButtonSize.medium;
    final close = CarbonButton(
      label: closeLabel,
      kind: quiet ? CarbonButtonKind.tertiary : CarbonButtonKind.primary,
      size: size,
      expand: phone,
      onPressed: onClose,
    );
    final follow = onOpenFollowUp == null
        ? null
        : CarbonButton(
            label: kLeadFollowUp,
            kind: CarbonButtonKind.tertiary,
            size: size,
            expand: phone,
            focusNode: followButtonFocus,
            onPressed: onOpenFollowUp,
          );
    if (!phone) {
      return Wrap(
        spacing: CarbonSpacing.spacing03,
        runSpacing: CarbonSpacing.spacing03,
        children: [close, ?follow],
      );
    }
    if (follow == null) return close;
    return LayoutBuilder(
      builder: (context, constraints) =>
          leadButtonsFitBeside(
            context,
            [closeLabel, kLeadFollowUp],
            width: constraints.maxWidth,
            gap: CarbonBorders.hairline,
          )
          ? CarbonButtonSet(
              alignment: CarbonButtonSetAlignment.fill,
              children: [close, follow],
            )
          // Not left to the set, which stacks its last button on top.
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              spacing: CarbonBorders.hairline,
              children: [close, follow],
            ),
    );
  }
}

/// Whether buttons with [labels] can share [width] equally with every label on
/// one line.
bool leadButtonsFitBeside(
  BuildContext context,
  List<String> labels, {
  required double width,
  required double gap,
}) {
  final room =
      (width - gap * (labels.length - 1)) / labels.length -
      2 * CarbonSpacing.spacing05;
  final style = DefaultTextStyle.of(
    context,
  ).style.merge(CarbonTheme.of(context).typography.control);
  return labels.every((text) => measureTextWidth(context, text, style) <= room);
}

/// How much of the page a footer may cover before it scrolls with it instead.
const double _kPinnedFooterShare = 0.4;

/// [body] scrolling over [footer], which stays in view while it is small beside
/// the room there is: at large text, over a keyboard or in a short window it
/// would cover what it is about.
class LeadPinnedFooter extends StatefulWidget {
  const LeadPinnedFooter({super.key, required this.body, this.footer});

  final Widget body;
  final Widget? footer;

  @override
  State<LeadPinnedFooter> createState() => _LeadPinnedFooterState();
}

class _LeadPinnedFooterState extends State<LeadPinnedFooter> {
  /// Keeps the footer's field, and its focus, when it moves between the two
  /// places.
  final GlobalKey _footerKey = GlobalKey();
  double? _height;

  void _measured(double height) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && height != _height) setState(() => _height = height);
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final footer = widget.footer == null
          ? null
          : KeyedSubtree(
              key: _footerKey,
              child: _Measured(onHeight: _measured, child: widget.footer),
            );
      final height = _height;
      final pinned =
          height == null ||
          height <= constraints.maxHeight * _kPinnedFooterShare;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [widget.body, if (!pinned) ?footer],
              ),
            ),
          ),
          // Scrollable only for the frame before a footer larger than its room
          // is measured.
          if (pinned && footer != null)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: constraints.maxHeight),
              child: SingleChildScrollView(child: footer),
            ),
        ],
      );
    },
  );
}

class _Measured extends SingleChildRenderObjectWidget {
  const _Measured({required this.onHeight, super.child});

  final void Function(double height) onHeight;

  @override
  _RenderMeasured createRenderObject(BuildContext context) =>
      _RenderMeasured(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasured renderObject) =>
      renderObject.onHeight = onHeight;
}

class _RenderMeasured extends RenderProxyBox {
  _RenderMeasured(this.onHeight);

  void Function(double height) onHeight;
  double? _reported;

  @override
  void performLayout() {
    super.performLayout();
    if (size.height == _reported) return;
    _reported = size.height;
    onHeight(size.height);
  }
}
