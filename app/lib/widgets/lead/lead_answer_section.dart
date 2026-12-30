import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_report_view.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../providers/lead_answer.dart';
import '../../providers/lead_kept_read.dart';
import '../carbon_disclosure_button.dart';
import '../transcript/markdown_body.dart';
import 'lead_selectable.dart';

/// Whether the part of [answer] for the goal [goalId] is on the page or on its
/// way there, so that a one-line summary of it would only repeat it. A goal can
/// be done without a part of its own: the bridge may fail to write it, or drop
/// it from a full file.
bool leadAnswerCovers(
  AsyncValue<LeadAnswers> answer, {
  required String goalId,
}) {
  if (answer.isLoading) return true;
  final kept = answer.value;
  if (kept == null) return false;
  return kept.answers.any((a) => a.goals.any((g) => g.id == goalId));
}

/// What a task's agent found, in full. It takes its whole height: the page
/// around it scrolls.
class LeadAnswerSection extends ConsumerWidget {
  const LeadAnswerSection({super.key, required this.taskId});

  final String taskId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final answer = ref.watch(leadAnswerProvider(taskId));
    final kept = answer.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: CarbonSpacing.spacing03,
      children: [
        const LeadSectionHeading(kLeadAnswerHeading),
        if (kept != null)
          LeadSelectable(child: _answers(CarbonTheme.of(context), kept)),
        ?leadReportStatus(taskId, answer),
      ],
    );
  }

  Widget _answers(CarbonThemeData t, LeadAnswers kept) {
    // The page names the goal of a lone answer already.
    final named = kept.answers.length > 1 || kept.olderDropped;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: CarbonSpacing.spacing05,
      children: [
        if (kept.olderDropped)
          Text(
            kLeadAnswersDropped,
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
          ),
        for (final a in kept.answers)
          LeadReportText(answer: a, text: a.text, titled: named),
      ],
    );
  }
}

/// One kept report as [text] shows it, under the goals it is about when
/// [titled].
class LeadReportText extends StatefulWidget {
  const LeadReportText({
    super.key,
    required this.answer,
    required this.text,
    this.titled = false,
  });

  final LeadAnswer answer;
  final String text;
  final bool titled;

  @override
  State<LeadReportText> createState() => _LeadReportTextState();
}

class _LeadReportTextState extends State<LeadReportText> {
  final _markdown = TranscriptMarkdownCache();

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final body = t.typography.body.copyWith(color: t.colors.textPrimary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: CarbonSpacing.spacing03,
      children: [
        if (widget.titled)
          for (final g in widget.answer.goals) LeadSectionHeading(g.title),
        _markdown.of(widget.text, prose: body),
        if (widget.answer.endCut)
          Text(
            kLeadAnswerEndCut,
            style: body.copyWith(color: t.colors.textSecondary),
          ),
      ],
    );
  }
}

/// That a report is loading or why it did not load; null when there is neither
/// to say, or no report is kept.
Widget? leadReportStatus(String taskId, AsyncValue<LeadAnswers>? answer) {
  if (answer == null) return null;
  if (leadReadShowsLoading(answer)) {
    return const CarbonInlineLoading(status: CarbonInlineLoadingStatus.active);
  }
  return answer.hasError
      ? LeadReportFailure(taskId: taskId, error: answer.error)
      : null;
}

/// Why a report did not load, with a retry where asking again can help.
class LeadReportFailure extends ConsumerWidget {
  const LeadReportFailure({
    super.key,
    required this.taskId,
    required this.error,
  });

  final String taskId;
  final Object? error;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final error = this.error;
    final failure = error is LeadReadFailure ? error : null;
    // Asking again would not help.
    if (failure?.code == 'ANSWER_NOT_FOUND') {
      return Text(
        kLeadAnswerNotFound,
        style: t.typography.body.copyWith(color: t.colors.textSecondary),
      );
    }
    return CarbonInlineLoading(
      status: CarbonInlineLoadingStatus.error,
      description: leadOutcomeErrorText(failure?.outcome),
      retryLabel: kLeadRetry,
      onRetry: () => ref.invalidate(leadAnswerProvider(taskId)),
    );
  }
}

/// The heading of a section of a finished task's page.
class LeadSectionHeading extends StatelessWidget {
  const LeadSectionHeading(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Semantics(
      header: true,
      child: Text(
        text,
        style: t.typography.heading.copyWith(color: t.colors.textPrimary),
      ),
    );
  }
}

/// What came of a finished task: the opening of its report, the rest on
/// request, and [summary] wherever there is no report to show.
class LeadResultSection extends ConsumerStatefulWidget {
  const LeadResultSection({
    super.key,
    required this.taskId,
    required this.heading,
    required this.hasReport,
    this.openPointsApart = true,
    this.summary,
    this.waivedLine,
    this.details = const [],
    this.links = const [],
  });

  final String taskId;
  final String heading;

  /// False for a task the bridge keeps no report for, so none is asked for.
  final bool hasReport;

  /// What the newest report left open shows in a [LeadLeftOpen] under the
  /// section instead of in the full report.
  final bool openPointsApart;

  /// The result in one line.
  final String? summary;

  /// What the user took as proof; no report says that.
  final String? waivedLine;

  /// What the goal carries besides its report.
  final List<Widget> details;

  /// Where else to look, beside the control that opens the report.
  final List<Widget> links;

  @override
  ConsumerState<LeadResultSection> createState() => _LeadResultSectionState();
}

class _LeadResultSectionState extends ConsumerState<LeadResultSection> {
  final _opening = TranscriptMarkdownCache();
  bool _full = false;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final body = t.typography.body.copyWith(color: t.colors.textPrimary);
    final quiet = body.copyWith(color: t.colors.textSecondary);
    final answer = widget.hasReport
        ? ref.watch(leadAnswerProvider(widget.taskId))
        : null;
    final kept = answer?.value;
    final reports = kept?.answers ?? const <LeadAnswer>[];
    final newest = reports.isEmpty ? null : kept!.newest;
    final view = newest == null ? null : leadAnswerView(newest);
    final more = view != null && (view.hasMore || reports.length > 1);
    final waiting = answer != null && answer.isLoading && kept == null;
    final summary = widget.summary;
    final line = summary == null || summary.isEmpty
        ? null
        : LeadSelectable(child: Text(summary, style: body));

    String full(LeadAnswer a) {
      final view = leadAnswerView(a);
      return widget.openPointsApart && identical(a, newest)
          ? view.body
          : view.full;
    }

    Widget? report;
    // A Markdown block brings its own margin.
    var flush = false;
    if (view != null) {
      final opened = _full && more;
      final titled = reports.length > 1;
      flush =
          !kept!.olderDropped &&
          (opened ? !titled : view.opening.isNotEmpty);
      report = LeadSelectable(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          spacing: CarbonSpacing.spacing05,
          children: [
            if (kept.olderDropped) Text(kLeadAnswersDropped, style: quiet),
            if (opened)
              for (final a in reports)
                LeadReportText(answer: a, text: full(a), titled: titled)
            else ...[
              if (view.opening.isNotEmpty)
                _opening.of(view.opening, prose: body)
              else
                ?line,
              if (newest!.endCut) Text(kLeadAnswerEndCut, style: quiet),
            ],
          ],
        ),
      );
    }

    final waived = widget.waivedLine;
    final links = [
      if (more)
        CarbonDisclosureButton(
          label: _full ? kLeadShowLess : kLeadShowFullReport,
          open: _full,
          onPressed: () => setState(() => _full = !_full),
        ),
      ...widget.links,
    ];
    final section = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: CarbonSpacing.spacing03,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          spacing: flush ? 0 : CarbonSpacing.spacing03,
          children: [
            LeadSectionHeading(widget.heading),
            if (report != null) report else if (!waiting) ?line,
          ],
        ),
        ?leadReportStatus(widget.taskId, answer),
        if (report != null && waived != null && waived.isNotEmpty)
          Text(waived, style: quiet),
        ...widget.details,
        if (links.isNotEmpty)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: CarbonSpacing.spacing06,
            runSpacing: CarbonSpacing.spacing02,
            children: links,
          ),
      ],
    );
    if (!widget.openPointsApart || !widget.hasReport) return section;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [section, LeadLeftOpen(taskId: widget.taskId)],
    );
  }
}

/// What the agent's newest report says it did not check or did not do. Only for a
/// task the bridge keeps a report for.
class LeadLeftOpen extends ConsumerStatefulWidget {
  const LeadLeftOpen({super.key, required this.taskId});

  final String taskId;

  @override
  ConsumerState<LeadLeftOpen> createState() => _LeadLeftOpenState();
}

class _LeadLeftOpenState extends ConsumerState<LeadLeftOpen> {
  final _markdown = <String, TranscriptMarkdownCache>{};

  @override
  Widget build(BuildContext context) {
    final kept = ref.watch(leadAnswerProvider(widget.taskId)).value;
    if (kept == null || kept.answers.isEmpty) return const SizedBox.shrink();
    final view = leadAnswerView(kept.newest);
    final rows = [
      if (view.notVerified case final value?) (kLeadNotVerified, value),
      if (view.notDone case final value?) (kLeadNotDone, value),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    final t = CarbonTheme.of(context);
    final body = t.typography.body.copyWith(color: t.colors.textPrimary);
    final phone = leadIsPhone(context);
    final label = (phone ? t.typography.helper : t.typography.body).copyWith(
      color: t.colors.textSecondary,
    );
    Widget value(String name, String text) => LeadSelectable(
      child: _markdown
          .putIfAbsent(name, TranscriptMarkdownCache.new)
          .of(text, prose: body, flush: true),
    );
    return Padding(
      padding: const EdgeInsets.only(top: CarbonSpacing.spacing06),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: CarbonSpacing.spacing03,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The heading says what the icon marks.
              ExcludeSemantics(
                child: CarbonStatusIcon(
                  CarbonStatusKind.warning,
                  size: t.iconSize,
                ),
              ),
              const SizedBox(width: CarbonSpacing.spacing03),
              const Expanded(child: LeadSectionHeading(kLeadLeftOpenHeading)),
            ],
          ),
          if (phone)
            for (final (name, text) in rows)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(name, style: label),
                  value(name, text),
                ],
              )
          else
            Table(
              columnWidths: const {
                0: IntrinsicColumnWidth(),
                1: FlexColumnWidth(),
              },
              children: [
                for (final (name, text) in rows)
                  TableRow(
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(
                          right: CarbonSpacing.spacing07,
                        ),
                        child: Text(name, style: label),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(
                          bottom: CarbonSpacing.spacing02,
                        ),
                        child: value(name, text),
                      ),
                    ],
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
