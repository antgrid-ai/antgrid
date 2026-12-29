import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_reply_actions.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';

/// What the menu under a reply in the current Lead chat offers besides Copy:
/// ways to correct how the Lead read the message [messageId] it answers. That
/// id is empty when the reply answers no message of the user's.
List<CarbonMenuEntry> leadReplyMenuEntries(
  BuildContext context,
  WidgetRef ref,
  String messageId,
) {
  final state = ref.watch(focusedLeadStateProvider);
  final message = state?.userMessageById(messageId);
  if (state == null || message == null) return const [];
  final actions = leadReplyActions(state, message);
  if (actions == null) return const [];

  CarbonMenuItem item(
    String label,
    Future<LeadOutcome> Function(LeadActions actions) send,
  ) => CarbonMenuItem(
    label: label,
    onPressed: () {
      if (context.mounted) unawaited(send(LeadActions.of(context, ref)));
    },
  );

  final (:makeTask, :addTo, :tryAgain, :move) = actions;
  return [
    if (makeTask) item(kLeadMakeThisATask, (a) => a.makeTaskFrom(messageId)),
    if (addTo != null)
      item(
        leadAddThisTo(addTo.name),
        (a) => a.rebindMessage(messageId, addTo.id),
      ),
    if (tryAgain) item(kLeadTryAgain, (a) => a.notThis(messageId)),
    if (move != null)
      CarbonMenuSubmenu(
        label: move.isNewTaskDraft ? kLeadMakePartOfAnother : kLeadChangeTask,
        entries: [
          // The bridge drops a draft this message alone made, in the same
          // write.
          for (final t in move.targets)
            item(
              leadPickerRow(t.title, leadTaskStateWord(t)),
              (a) => a.rebindMessage(messageId, t.id),
            ),
          if (!move.isNewTaskDraft)
            item(kLeadMakeSeparateTask, (a) => a.rebindMessage(messageId, null)),
        ],
      ),
  ];
}
