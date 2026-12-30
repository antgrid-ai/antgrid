import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_drafts.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import 'lead_question_choices.dart';

const String kLeadAskAnswered = 'This was already answered.';

/// The orchestrator's open question with its options and Send. Draws nothing
/// for an item with no question to answer.
///
/// Every copy for one item shares a draft and a running send, so an answer
/// begun in one place is there in the other and cannot be sent from both.
class LeadAskChoices extends ConsumerWidget {
  const LeadAskChoices({
    super.key,
    required this.item,
    this.onPage = false,
    this.header = const [],
    this.extraButtons = const [],
  });

  final LeadNeedsYouModel item;

  /// On a task's page nothing else titles the question, so its own words are
  /// the heading, and the page leaves out the note a card carries.
  final bool onPage;

  /// As on [LeadQuestionChoices].
  final List<Widget> header;
  final List<Widget> extraButtons;

  Future<void> _send(
    BuildContext context,
    WidgetRef ref,
    LeadChoiceDraft draft,
    List<LeadChoiceAnswer> answers,
  ) async {
    if (draft.sending || draft.answered) return;
    final actions = LeadActions.of(context, ref);
    final container = ref.container;
    draft
      ..sending = true
      ..changed();
    final outcome = await actions.answerLeadQuestion(item.id, [
      for (final a in answers)
        (questionId: a.questionId, optionId: a.optionId, text: a.text),
    ]);
    final accepted = outcome is LeadOk;
    final answered =
        outcome is LeadRefused && outcome.code == 'ALREADY_ANSWERED';
    draft
      // Lifting the lock at the reply would let Send go out twice before the
      // state without the question arrives.
      ..sending = accepted
      ..answered = answered
      ..lockedFor = accepted || answered
          ? container
                    .read(focusedLeadStateProvider)
                    ?.needsYou
                    .firstWhereOrNull((n) => n.id == item.id) ??
                item
          : null
      ..changed();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ask = item.ask;
    if (ask == null || ask.withdrawnBy != null) return const SizedBox.shrink();
    final bucket = ref.watch(leadDraftsProvider).questions;
    final draft = LeadChoiceDraft.of(context, bucket, item.id);
    // Every state brings new models, and one sent after the bridge took an
    // answer still holds the question only if the bridge lost that answer.
    if (draft.lockedFor case final locked? when !identical(locked, item)) {
      draft.unlock();
    }
    return PageStorage(
      bucket: bucket,
      child: ListenableBuilder(
        listenable: draft,
        builder: (context, _) => LeadQuestionChoices(
          key: ObjectKey(draft),
          draftKey: item.id,
          header: header,
          extraButtons: extraButtons,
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
          onPage: onPage,
          note: draft.answered
              ? kLeadAskAnswered
              : onPage
              ? null
              : kLeadAskNote,
          busy: draft.sending,
          onSend: (answers) =>
              unawaited(_send(context, ref, draft, answers)),
        ),
      ),
    );
  }
}
