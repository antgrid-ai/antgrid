import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../providers/lead_answer.dart';
import '../transcript/markdown_body.dart';
import 'lead_selectable.dart';

/// Whether [answer], or its part for [goal], is on the page or on its way
/// there, so that a one-line summary of it would only repeat it. A goal can be
/// done without a part of its own: the bridge may fail to write it, or drop it
/// from a full file.
bool leadAnswerCovers(AsyncValue<String> answer, {String? goal}) {
  if (answer.isLoading) return true;
  final text = answer.value;
  if (text == null) return false;
  return goal == null ||
      _headings(text).any((h) => _headingNames(h.group(1)!, goal));
}

/// [text] without its heading when it has only one: the page names that goal
/// already. [goals] tell a goal's heading from one inside the report; without
/// them any second heading keeps the first.
String leadAnswerBody(String text, {List<String>? goals}) {
  final ours = _headings(text)
      .where(
        (h) =>
            goals == null || goals.any((g) => _headingNames(h.group(1)!, g)),
      )
      .toList();
  if (ours.length != 1 || ours.single.start != 0) return text;
  return text.substring(ours.single.end).replaceFirst(RegExp(r'^\n+'), '');
}

Iterable<RegExpMatch> _headings(String text) =>
    RegExp(r'^## (.+)$', multiLine: true).allMatches(text);

/// One heading holds several titles when one report answered several goals. The
/// format is the bridge's (`bridge/src/lead/answers.ts`).
bool _headingNames(String heading, String goal) {
  final title = goal.replaceAll(RegExp(r'\s+'), ' ').trim();
  return ' · $heading · '.contains(' · $title · ');
}

/// What a task's agent found, in full. It takes its whole height: the page
/// around it scrolls.
class LeadAnswerSection extends ConsumerStatefulWidget {
  const LeadAnswerSection({super.key, required this.taskId, this.goals});

  final String taskId;

  /// The titles of the task's goals, where they are known.
  final List<String>? goals;

  @override
  ConsumerState<LeadAnswerSection> createState() => _LeadAnswerSectionState();
}

class _LeadAnswerSectionState extends ConsumerState<LeadAnswerSection> {
  /// Kept while its input is the same: a new instance parses the whole answer
  /// again, and the page rebuilds with every state frame.
  TranscriptMarkdown? _markdown;

  TranscriptMarkdown _markdownFor(String text, TextStyle prose) {
    final last = _markdown;
    if (last != null && last.data == text && last.prose == prose) return last;
    return _markdown = TranscriptMarkdown(data: text, prose: prose);
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final body = t.typography.body.copyWith(color: t.colors.textPrimary);
    final answer = ref.watch(leadAnswerProvider(widget.taskId));
    final text = answer.value;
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
        if (text != null)
          LeadSelectable(
            child: _markdownFor(
              leadAnswerBody(text, goals: widget.goals),
              body,
            ),
          ),
        // A reload behind a text already shown stays quiet unless the last one
        // failed.
        if (answer.isLoading && (text == null || answer.hasError))
          const CarbonInlineLoading(status: CarbonInlineLoadingStatus.active)
        else if (answer.hasError && !answer.isLoading)
          _failure(t, answer.error),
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
      description: switch (error) {
        LeadAnswerFailure(outcome: LeadRefused(:final code)) => leadErrorText(
          code,
        ),
        _ => kLeadCouldNotReach,
      },
      retryLabel: kLeadRetry,
      onRetry: () => ref.invalidate(leadAnswerProvider(widget.taskId)),
    );
  }
}
