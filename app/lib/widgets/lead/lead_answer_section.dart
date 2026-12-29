import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_report_view.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../providers/lead_answer.dart';
import '../carbon_disclosure_button.dart';
import '../transcript/markdown_body.dart';
import 'lead_selectable.dart';

/// Whether [answer], or its part for the goal [goalId], is on the page or on
/// its way there, so that a one-line summary of it would only repeat it. A goal
/// can be done without a part of its own: the bridge may fail to write it, or
/// drop it from a full file.
bool leadAnswerCovers(AsyncValue<LeadAnswers> answer, {String? goalId}) {
  if (answer.isLoading) return true;
  final kept = answer.value;
  if (kept == null) return false;
  return goalId == null ||
      kept.answers.any((a) => a.goals.any((g) => g.id == goalId));
}

/// What a task's agent found, in full. It takes its whole height: the page
/// around it scrolls.
class LeadAnswerSection extends ConsumerStatefulWidget {
  const LeadAnswerSection({super.key, required this.taskId});

  final String taskId;

  @override
  ConsumerState<LeadAnswerSection> createState() => _LeadAnswerSectionState();
}

class _LeadAnswerSectionState extends ConsumerState<LeadAnswerSection> {
  final _markdown = <int, TranscriptMarkdownCache>{};

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final answer = ref.watch(leadAnswerProvider(widget.taskId));
    final kept = answer.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: CarbonSpacing.spacing03,
      children: [
        Semantics(
          header: true,
          child: Text(
            kLeadAnswerHeading,
            style: t.typography.heading.copyWith(color: t.colors.textPrimary),
          ),
        ),
        if (kept != null) LeadSelectable(child: _answers(t, kept)),
        // A reload behind an answer already shown stays quiet unless the last
        // one failed.
        if (answer.isLoading && (kept == null || answer.hasError))
          const CarbonInlineLoading(status: CarbonInlineLoadingStatus.active)
        else if (answer.hasError)
          LeadReportFailure(taskId: widget.taskId, error: answer.error),
      ],
    );
  }

  Widget _answers(CarbonThemeData t, LeadAnswers kept) {
    final body = t.typography.body.copyWith(color: t.colors.textPrimary);
    final quiet = body.copyWith(color: t.colors.textSecondary);
    // The page names the goal of a lone answer already.
    final named = kept.answers.length > 1 || kept.olderDropped;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: CarbonSpacing.spacing05,
      children: [
        if (kept.olderDropped) Text(kLeadAnswersDropped, style: quiet),
        for (final (i, a) in kept.answers.indexed)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            spacing: CarbonSpacing.spacing03,
            children: [
              if (named)
                for (final g in a.goals)
                  Semantics(
                    header: true,
                    child: Text(
                      g.title,
                      style: t.typography.heading.copyWith(
                        color: t.colors.textPrimary,
                      ),
                    ),
                  ),
              _markdown
                  .putIfAbsent(i, TranscriptMarkdownCache.new)
                  .of(a.text, prose: body),
              if (a.endCut) Text(kLeadAnswerEndCut, style: quiet),
            ],
          ),
      ],
    );
  }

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
    if (error is LeadAnswerFailure && error.notFound) {
      return Text(
        kLeadAnswerNotFound,
        style: t.typography.body.copyWith(color: t.colors.textSecondary),
      );
    }
    return CarbonInlineLoading(
      status: CarbonInlineLoadingStatus.error,
      description: leadOutcomeErrorText(
        error is LeadAnswerFailure ? error.outcome : null,
      ),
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

  /// The page shows what the newest report left open in a [LeadLeftOpen], so
  /// the full report leaves it out.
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
  final _markdown = <int, TranscriptMarkdownCache>{};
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
    final view = newest == null ? null : leadReportView(newest.text);
    final more = view != null && (view.hasMore || reports.length > 1);
    final waiting = answer != null && answer.isLoading && kept == null;
    final summary = widget.summary;
    final line = summary == null || summary.isEmpty
        ? null
        : LeadSelectable(child: Text(summary, style: body));

    Widget markdown(int slot, String data) => _markdown
        .putIfAbsent(slot, TranscriptMarkdownCache.new)
        .of(data, prose: body);

    String full(LeadAnswer a) {
      final view = leadReportView(a.text);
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
              for (final (i, a) in reports.indexed)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  spacing: CarbonSpacing.spacing03,
                  children: [
                    if (titled)
                      for (final g in a.goals) LeadSectionHeading(g.title),
                    markdown(i + 1, full(a)),
                    if (a.endCut) Text(kLeadAnswerEndCut, style: quiet),
                  ],
                )
            else ...[
              if (view.opening.isNotEmpty)
                markdown(0, view.opening)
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
    return Column(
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
        // A reload behind a report already shown stays quiet unless the last
        // one failed.
        if (answer != null &&
            answer.isLoading &&
            (kept == null || answer.hasError))
          const CarbonInlineLoading(status: CarbonInlineLoadingStatus.active)
        else if (answer != null && answer.hasError)
          LeadReportFailure(taskId: widget.taskId, error: answer.error),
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
    final view = leadReportView(kept.newest.text);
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
