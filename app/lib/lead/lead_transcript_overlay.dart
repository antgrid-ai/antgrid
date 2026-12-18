import '../models/agent_event.dart';
import '../models/lead_state.dart';
import '../widgets/lead/lead_task_card_row.dart' show LeadTaskRowKind;
import '../widgets/transcript/transcript_rows.dart';
import 'lead_ui_api.dart';
import 'lead_user_prefix.dart';

const kLeadRowTask = 'lead.task';
const kLeadRowConfirm = 'lead.confirm';
const kLeadRowDone = 'lead.done';
const kLeadRowTriage = 'lead.triage';
const kLeadRowLeadAnswered = 'lead.answered';
const kLeadRowDecision = 'lead.decision';
const kLeadRowAnswerTo = 'lead.answer_to';
const kLeadRowPlan = 'lead.plan';
const kLeadRowTodosChanges = 'lead.todo_changes';
const kLeadRowCancelConfirm = 'lead.cancel_confirm';
const kLeadRowStoreUnreadable = 'lead.store_unreadable';
const kLeadRowReady = 'lead.ready';
const kLeadRowSwitched = 'lead.switched';

/// How the bridge's report, event and question deliveries begin; the gate test
/// reads the bridge templates and fails when one drifts.
const kLeadReportPrefix = 'Antgrid report for task "';
const kLeadEventPrefix = 'Antgrid events for this project';
const kLeadQuestionPrefix = 'Antgrid question from task "';

/// How the opening prompt of a Lead that took over from another tool begins,
/// up to the old tool's label; the same gate test watches it.
const kLeadTakeoverPrefix = "You are taking over as this project's orchestrator from ";
const _kTakeoverLabelEnd = '. Antgrid saved';

/// The old tool's label in a takeover prompt, or null for any other text.
String? leadTakeoverFrom(String text) {
  if (!text.startsWith(kLeadTakeoverPrefix)) return null;
  final end = text.indexOf(_kTakeoverLabelEnd, kLeadTakeoverPrefix.length);
  if (end < 0) return null;
  return text.substring(kLeadTakeoverPrefix.length, end);
}

// Within one insertion point: a link right after the reply it belongs to, then
// task rows, then the time-placed rows, so a later row never jumps a card. The
// caption of an answer sorts last because it sits above the bubble that follows
// the earlier turn's rows.
const int _rankTriage = 0;
const int _rankTask = 1;
const int _rankTimed = 2;
const int _rankAnswerTo = 3;

// Sorts unanchored tasks (by when they were asked) after the anchored ones that
// share the tail position, which sort by their order.
const int _unanchoredBase = 1 << 50;

class _Insertion {
  _Insertion(this.pos, this.rank, this.sortKey, this.seq, this.row);

  final int pos;
  final int rank;
  final int sortKey;
  final int seq;
  final TranscriptRow row;
}

/// Turns a Lead session's transcript rows into the Lead's chat: conversation
/// only, with each task's card, confirmation and summary placed in it.
class LeadRowMerger {
  // Keyed on the source item so a stripped user message keeps one identity
  // across merges and the transcript's row cache can reuse its widget.
  final Expando<AgentItem> _stripped = Expando();

  List<TranscriptRow>? _lastBase;
  LeadStateModel? _lastState;
  bool? _lastRaw;
  List<TranscriptRow>? _lastMerged;

  List<TranscriptRow>? _filterBase;
  bool? _filterRaw;
  List<TranscriptRow>? _filterOut;

  static bool _isConversation(TranscriptRow r) =>
      r is MessageRowData ||
      r is ErrorRowData ||
      r is CompactionRowData ||
      r is WorkingRowData ||
      r is PromptMarkerRowData;

  static bool _isDelivery(String text) =>
      text.startsWith(kLeadReportPrefix) ||
      text.startsWith(kLeadEventPrefix) ||
      text.startsWith(kLeadQuestionPrefix);

  /// Steps 1 and 2: the conversation filter and the prefix strip. [ids] gets
  /// each user message id mapped to its index in the result.
  List<TranscriptRow> _clean(
    List<TranscriptRow> base,
    bool raw,
    Map<String, int>? ids,
  ) {
    final out = <TranscriptRow>[];
    final seen = <String>{};
    for (final row in base) {
      if (!raw && !_isConversation(row)) continue;
      if (row is MessageRowData && row.isUser) {
        final text = row.item.text ?? '';
        final id = leadUserMessageIdOf(text);
        if (!raw && _isDelivery(text)) continue;
        // The handoff prompt is the bridge's words, not the user's: it shows
        // as the line that says who the Lead took over from.
        final from = raw ? null : leadTakeoverFrom(text);
        if (from != null) {
          out.add(
            TranscriptRow.extension(kLeadRowSwitched, (
              from: from,
              at: row.timestamp,
            ), key: row.item.itemId),
          );
          continue;
        }
        // A requeued line is injected again under the same prefix.
        if (!raw && id != null && !seen.add(id)) continue;
        if (id != null) ids?.putIfAbsent(id, () => out.length);
        if (!raw && id != null) {
          final item = row.item;
          final stripped = _stripped[item] ??= item.copyWith(
            text: stripLeadUserPrefix(text),
          );
          out.add(
            MessageRowData(
              stripped,
              turnId: row.turnId,
              isUser: true,
              timestamp: row.timestamp,
              usage: row.usage,
            ),
          );
          continue;
        }
      }
      out.add(row);
    }
    return out;
  }

  /// The conversation filter and prefix strip alone, for a closed Lead's chat.
  List<TranscriptRow> filterOnly(List<TranscriptRow> base, {required bool raw}) {
    if (identical(base, _filterBase) && raw == _filterRaw) {
      return _filterOut!;
    }
    final out = _clean(base, raw, null);
    _filterBase = base;
    _filterRaw = raw;
    return _filterOut = out;
  }

  /// Returns the same list while [base], [state] and [raw] are unchanged.
  List<TranscriptRow> merge(
    List<TranscriptRow> base,
    LeadStateModel state, {
    required bool raw,
  }) {
    if (identical(base, _lastBase) &&
        identical(state, _lastState) &&
        raw == _lastRaw) {
      return _lastMerged!;
    }
    final merged = _merge(base, state, raw);
    _lastBase = base;
    _lastState = state;
    _lastRaw = raw;
    return _lastMerged = merged;
  }

  List<TranscriptRow> _merge(
    List<TranscriptRow> base,
    LeadStateModel state,
    bool raw,
  ) {
    if (state.storeUnreadable) {
      return [
        TranscriptRow.extension(kLeadRowStoreUnreadable, state, key: 'store'),
      ];
    }
    final ids = <String, int>{};
    final out = _clean(base, raw, ids);

    var tail = out.length;
    while (tail > 0 &&
        (out[tail - 1] is PromptMarkerRowData ||
            out[tail - 1] is WorkingRowData)) {
      tail--;
    }

    // Where a user row's turn ends: just before the next user message, else
    // before the tail.
    int turnEnd(int userIndex) {
      for (var i = userIndex + 1; i < tail; i++) {
        final r = out[i];
        if (r is MessageRowData && r.isUser) return i;
      }
      return tail;
    }

    final insertions = <_Insertion>[];
    void add(int pos, int rank, int sortKey, TranscriptRow row) => insertions
        .add(_Insertion(pos, rank, sortKey, insertions.length, row));

    final messageById = {for (final m in state.userMessages) m.id: m};
    final taskById = {for (final t in state.tasks) t.id: t};

    // Task rows.
    for (final task in state.tasks) {
      final anchorId = _anchorId(task, state);
      final anchorIndex = anchorId == null ? null : ids[anchorId];
      final TranscriptRow row;
      if (task.state == LeadTaskState.draft) {
        row = TranscriptRow.extension(kLeadRowConfirm, (
          task: task,
          full: state.tasks.length == 1,
        ), key: task.id);
      } else {
        row = TranscriptRow.extension(kLeadRowTask, (
          task: task,
          kind: leadTaskFinished(task)
              ? LeadTaskRowKind.folded
              : LeadTaskRowKind.card,
          state: state,
        ), key: task.id);
      }
      if (anchorIndex != null) {
        add(turnEnd(anchorIndex), _rankTask, task.order, row);
      } else {
        // A task asked on another device, or older than the loaded
        // transcript, still shows: placed, not dropped.
        add(tail, _rankTask, _unanchoredBase + task.asked, row);
      }
    }

    // Triage rows, after the Lead's first reply to the owner's message.
    ids.forEach((messageId, userIndex) {
      final m = messageById[messageId];
      if (m == null) return;
      final bound = m.taskId == null ? null : taskById[m.taskId];
      final draft = bound != null && bound.state == LeadTaskState.draft;
      // The bridge refuses to move the message that started a task.
      final startedIt =
          bound != null && !draft && bound.firstMessageId == messageId;
      final wrongTaskMenu = (m.binding == 'lead' || draft) && !startedIt;
      final discussion =
          m.triage == null &&
          m.viaKind == LeadMessageVia.chat &&
          m.binding == null &&
          m.taskId == null;
      final answerTo = m.answerTo;
      if (answerTo != null) {
        add(
          userIndex,
          _rankAnswerTo,
          0,
          TranscriptRow.extension(kLeadRowAnswerTo, (
            question: answerTo.question,
          ), key: messageId),
        );
      }
      if (m.triage == null && !wrongTaskMenu && !discussion) return;
      final end = turnEnd(userIndex);
      for (var i = userIndex + 1; i < end; i++) {
        final r = out[i];
        if (r is MessageRowData && !r.isUser) {
          add(
            i + 1,
            _rankTriage,
            0,
            TranscriptRow.extension(kLeadRowTriage, (
              userMessageId: messageId,
              currentTaskId: m.taskId,
              isNewTaskDraft: draft,
              wrongTaskMenu: wrongTaskMenu,
              state: state,
            ), key: messageId),
          );
          break;
        }
      }
    });

    // Plan cards hang from the message that asked for the plan.
    final timedPlans = <LeadPlanHeaderModel>[];
    for (final plan in state.todos.plans) {
      final askedBy = plan.askedBy;
      final anchorIndex = askedBy == null ? null : ids[askedBy];
      if (anchorIndex == null) {
        timedPlans.add(plan);
        continue;
      }
      final end = turnEnd(anchorIndex);
      // A plan that replaces an earlier one keeps naming the message that
      // first asked; hanging it there would put it above everything the user
      // said since, so one made after the next user message goes by time.
      if (end < tail && _sentAtOrBefore(out[end], plan.at)) {
        timedPlans.add(plan);
        continue;
      }
      add(
        end,
        _rankTask,
        plan.at,
        TranscriptRow.extension(kLeadRowPlan, (
          plan: plan,
          state: state,
        ), key: plan.id),
      );
    }

    // Rows that belong to a moment rather than to a message.
    final timed = <({int at, TranscriptRow row})>[];
    for (final plan in timedPlans) {
      timed.add((
        at: plan.at,
        row: TranscriptRow.extension(kLeadRowPlan, (
          plan: plan,
          state: state,
        ), key: plan.id),
      ));
    }
    final done = <({int at, LeadTaskModel task})>[];
    for (final task in state.tasks) {
      if (task.state != LeadTaskState.done) continue;
      final at = task.finishedAt ?? task.lastActivityAt;
      if (at == null) continue;
      done.add((at: at, task: task));
    }
    // The fallback offer rides only the newest Done row: older rows would all
    // repeat the same item, and a change set that names the task already
    // made its offer.
    ({int at, LeadTaskModel task})? newest;
    for (final d in done) {
      if (newest == null || d.at >= newest.at) newest = d;
    }
    final newestId = newest?.task.id;
    final fallbackFor =
        state.todos.changeSets.any((c) => c.finishedTaskId == newestId)
        ? null
        : newestId;
    for (final d in done) {
      timed.add((
        at: d.at,
        row: TranscriptRow.extension(kLeadRowDone, (
          task: d.task,
          state: state,
          nextReadyId: d.task.id == fallbackFor
              ? state.todos.nextReadyId
              : null,
        ), key: d.task.id),
      ));
    }
    for (final answer in state.leadAnswers) {
      final task = taskById[answer.taskId];
      if (task == null) continue;
      timed.add((
        at: answer.at,
        row: TranscriptRow.extension(kLeadRowLeadAnswered, (
          answer: answer,
          task: task,
        ), key: answer.id),
      ));
    }
    for (final decision in state.decisions) {
      timed.add((
        at: decision.at,
        row: TranscriptRow.extension(kLeadRowDecision, (
          decision: decision,
          state: state,
        ), key: decision.id),
      ));
    }
    for (final changeSet in state.todos.changeSets) {
      timed.add((
        at: changeSet.at,
        row: TranscriptRow.extension(kLeadRowTodosChanges, (
          changeSet: changeSet,
          state: state,
        ), key: changeSet.id),
      ));
    }
    for (final n in state.needsYou) {
      if (n.kind != LeadNeedsYouKind.cancelConfirm) continue;
      final task = taskById[n.taskId];
      if (task == null) continue;
      timed.add((
        at: n.since,
        row: TranscriptRow.extension(kLeadRowCancelConfirm, (
          needsYou: n,
          task: task,
        ), key: n.id),
      ));
    }
    final order = {for (var i = 0; i < timed.length; i++) timed[i].row: i};
    timed.sort((a, b) {
      final byAt = a.at.compareTo(b.at);
      return byAt != 0 ? byAt : order[a.row]!.compareTo(order[b.row]!);
    });
    for (final t in timed) {
      add(_timePosition(out, t.at, tail), _rankTimed, 0, t.row);
    }

    insertions.sort((a, b) {
      final byPos = a.pos.compareTo(b.pos);
      if (byPos != 0) return byPos;
      final byRank = a.rank.compareTo(b.rank);
      if (byRank != 0) return byRank;
      final byKey = a.sortKey.compareTo(b.sortKey);
      return byKey != 0 ? byKey : a.seq.compareTo(b.seq);
    });

    final result = <TranscriptRow>[];
    var next = 0;
    for (var i = 0; i <= out.length; i++) {
      while (next < insertions.length && insertions[next].pos == i) {
        result.add(insertions[next++].row);
      }
      if (i < out.length) result.add(out[i]);
    }
    return result;
  }

  /// The message a task's card hangs from: its own `firstMessageId`, and only
  /// when the bridge frame lacks one the earliest message bound to the task.
  String? _anchorId(LeadTaskModel task, LeadStateModel state) {
    if (task.firstMessageId.isNotEmpty) return task.firstMessageId;
    LeadUserMessageModel? earliest;
    for (final m in state.userMessages) {
      if (m.taskId != task.id) continue;
      if (earliest == null || m.at < earliest.at) earliest = m;
    }
    return earliest?.id;
  }

  bool _sentAtOrBefore(TranscriptRow row, int at) {
    if (row is! MessageRowData) return false;
    final ts = row.item.timestamp?.millisecondsSinceEpoch;
    return ts != null && ts <= at;
  }

  /// After the last message sent at or before [at]; the start when none was;
  /// before the tail when no message follows it.
  int _timePosition(List<TranscriptRow> out, int at, int tail) {
    var found = -1;
    var anyAfter = false;
    for (var i = 0; i < out.length; i++) {
      final r = out[i];
      if (r is! MessageRowData) continue;
      final ts = r.item.timestamp?.millisecondsSinceEpoch;
      if (ts != null && ts <= at) {
        found = i;
        anyAfter = false;
      } else if (found >= 0) {
        anyAfter = true;
      }
    }
    if (found < 0) return 0;
    return anyAfter ? found + 1 : tail;
  }
}
