import '../models/lead_state.dart';
import 'lead_strings.dart';
import 'lead_ui_api.dart' show leadTaskActive;

/// The task or to-do a line names. [openId] is null for a to-do, which has no
/// page of its own and opens where it is listed.
typedef LeadTriageTask = ({String prefix, String name, String? openId});

/// [task] and [newTasks] are never both set; [newTasks] is above one.
typedef LeadTriageContent = ({
  bool retried,
  String? assumed,
  LeadTriageTask? task,
  int? newTasks,
});

/// The tasks and to-dos of [ids] a line can speak of. A draft is not one: its
/// confirm card is already in the chat.
List<({String name, String? openId})> _named(
  LeadStateModel s,
  Iterable<String> ids,
) => [
  for (final id in ids)
    if (s.shortNameOf(id) case final name?)
      if (s.taskById(id)?.state != LeadTaskState.draft)
        (name: name, openId: s.taskById(id)?.id),
];

/// What [m] started. An older task it only added to is bound to it the same way,
/// so the citations alone would call that one new.
Iterable<String> _startedBy(LeadStateModel s, LeadUserMessageModel m) {
  final read = m.triage!.taskIds;
  // Each new task records its own id as the reading, so the tasks a message
  // started are among its citations, not only in the reading's last list.
  final cited = {
    ...read,
    ...m.alsoTaskIds,
    if (m.binding == 'lead') ?m.taskId,
  };
  return cited.where((id) {
    final task = s.taskById(id);
    if (task != null) return task.firstMessageId == m.id || task.asked >= m.at;
    // A to-do carries no time, and a reading may name an older one the message
    // is not bound to.
    return s.todoById(id)?.firstMessageId == m.id ||
        (read.contains(id) &&
            (m.taskId == id || m.alsoTaskIds.contains(id)));
  });
}

/// What the line under the reply to [m] says; null when there is no line.
LeadTriageContent? leadTriageContent(
  LeadStateModel s,
  LeadUserMessageModel m,
) {
  final triage = m.triage;
  if (triage == null) return null;
  if (triage.notThisAt != null) {
    return (retried: true, assumed: null, task: null, newTasks: null);
  }
  final (prefix, ids) = switch (triage.outcome) {
    LeadTriageOutcome.followUp => (
      triage.forwardedAt != null ? kLeadTriageSentTo : kLeadTriageMoreFor,
      triage.taskIds,
    ),
    LeadTriageOutcome.newGoal => (kLeadTriageNewGoalOn, triage.taskIds),
    LeadTriageOutcome.newAsk => (kLeadTriageNewTask, _startedBy(s, m)),
    LeadTriageOutcome.discussion ||
    LeadTriageOutcome.unclear ||
    LeadTriageOutcome.unknown => ('', const <String>[]),
  };
  final named = _named(s, ids);
  final several =
      triage.outcome == LeadTriageOutcome.newAsk && named.length > 1;
  final task = named.isEmpty || several
      ? null
      : (prefix: prefix, name: named.first.name, openId: named.first.openId);
  final assumed = triage.assumed;
  final said = assumed != null && assumed.isNotEmpty ? assumed : null;
  if (task == null && !several && said == null) return null;
  return (
    retried: false,
    assumed: said,
    task: task,
    newTasks: several ? named.length : null,
  );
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
