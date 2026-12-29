import '../models/lead_state.dart';
import 'lead_strings.dart';
import 'lead_ui_api.dart' show leadTaskActive;

/// Only a message that started or changed a task, or was passed to an agent,
/// is tagged.
String? _tag(LeadStateModel s, LeadUserMessageModel m) {
  final triage = m.triage;
  if (triage == null) return null;
  final names = [for (final id in triage.taskIds) ?s.shortNameOf(id)];
  final first = names.isEmpty ? null : names.first;
  switch (triage.outcome) {
    case LeadTriageOutcome.followUp:
      if (first == null) return null;
      return triage.forwardedAt != null
          ? leadTriageMoreForSent(first)
          : leadTriageMoreFor(first);
    case LeadTriageOutcome.newGoal:
      return first == null ? null : leadTriageNewGoalOn(first);
    case LeadTriageOutcome.newAsk:
      // Each new task records its own id as the reading, so the tasks a
      // message started are its citations, not the reading's last list.
      final cited = <String>{
        ...triage.taskIds,
        ...m.alsoTaskIds,
        if (m.binding == 'lead') ?m.taskId,
      };
      if (cited.length > 1) return leadTriageNewTasks(cited.length);
      return kLeadTriageNewTask;
    case LeadTriageOutcome.discussion:
    case LeadTriageOutcome.unclear:
    case LeadTriageOutcome.unknown:
      return null;
  }
}

typedef LeadTriageContent = ({bool retried, String? tag, String? assumed});

/// What the line under the reply to [m] says; null when there is no line.
LeadTriageContent? leadTriageContent(
  LeadStateModel s,
  LeadUserMessageModel m,
) {
  if (m.triage?.notThisAt != null) {
    return (retried: true, tag: null, assumed: null);
  }
  final tag = _tag(s, m);
  final assumed = m.triage?.assumed;
  final said = assumed != null && assumed.isNotEmpty ? assumed : null;
  if (tag == null && said == null) return null;
  return (retried: false, tag: tag, assumed: said);
}

typedef LeadReplyActions = ({
  bool makeTask,
  ({String id, String name})? addTo,
  bool tryAgain,
  // Null when the message cannot be moved to another task.
  ({bool isNewTaskDraft, List<LeadTaskModel> targets})? move,
});

/// The corrections the reply to [m] offers; null when there are none.
LeadReplyActions? leadReplyActions(LeadStateModel s, LeadUserMessageModel m) {
  final triage = m.triage;
  if (triage?.notThisAt != null) return null;
  final bound = m.taskId == null ? null : s.taskById(m.taskId!);
  final draft = bound != null && bound.state == LeadTaskState.draft;
  // The bridge refuses to move the message that started a task.
  final startedIt = bound != null && !draft && bound.firstMessageId == m.id;
  final movable = (m.binding == 'lead' || draft) && !startedIt;
  // A chat message the Lead replied to without reading it into any task.
  final untriaged =
      triage == null &&
      m.viaKind == LeadMessageVia.chat &&
      m.binding == null &&
      m.taskId == null;
  // Nothing was read and nothing is bound that the user could correct.
  if (triage == null && !movable && !untriaged) return null;

  final isDiscussion =
      triage?.outcome == LeadTriageOutcome.discussion || untriaged;
  // The bridge turns only a typed chat message into a task, and corrects only
  // a message the owner typed.
  final chat = m.viaKind == LeadMessageVia.chat;
  LeadTaskModel? discussed;
  if (isDiscussion) {
    for (final id in triage?.taskIds ?? const <String>[]) {
      final t = s.taskById(id);
      if (t != null && leadTaskActive(t)) {
        discussed = t;
        break;
      }
    }
  }
  final targets = [
    for (final t in s.tasks)
      if (leadTaskActive(t) && t.id != m.taskId) t,
  ]..sort((a, b) => a.order.compareTo(b.order));
  return (
    makeTask: isDiscussion && chat && discussed == null && m.taskId == null,
    addTo: discussed != null && discussed.id != m.taskId
        ? (id: discussed.id, name: s.shortNameOf(discussed.id)!)
        : null,
    tryAgain: chat || m.viaKind == LeadMessageVia.addToTask,
    move: movable && !(targets.isEmpty && draft)
        ? (isNewTaskDraft: draft, targets: targets)
        : null,
  );
}
