import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../providers/lead_answer.dart';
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
          _failure(t, answer.error),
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

  Widget _failure(CarbonThemeData t, Object? error) {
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
      onRetry: () => ref.invalidate(leadAnswerProvider(widget.taskId)),
    );
  }
}
