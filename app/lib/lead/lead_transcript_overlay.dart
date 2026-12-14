import '../models/agent_event.dart';
import '../models/lead_state.dart';
import '../widgets/lead/lead_task_card_row.dart' show LeadTaskRowKind;
import '../widgets/transcript/transcript_rows.dart';
import 'lead_ui_api.dart';
import 'lead_user_prefix.dart';

const kLeadRowTask = 'lead.task';
const kLeadRowConfirm = 'lead.confirm';
const kLeadRowDone = 'lead.done';
const kLeadRowWrongTask = 'lead.wrong_task';
const kLeadRowCancelConfirm = 'lead.cancel_confirm';
const kLeadRowStoreUnreadable = 'lead.store_unreadable';

/// How the bridge's report, event and question deliveries begin; the gate test
/// reads the bridge templates and fails when one drifts.
const kLeadReportPrefix = 'Antgrid report for task "';
const kLeadEventPrefix = 'Antgrid events for this project';
const kLeadQuestionPrefix = 'Antgrid question from task "';

// Within one insertion point: a link right after the reply it belongs to, then
// task rows, then the time-placed rows, so a later row never jumps a card.
const int _rankWrongTask = 0;
const int _rankTask = 1;
const int _rankTimed = 2;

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
    for (final row in base) {
      if (!raw && !_isConversation(row)) continue;
      if (row is MessageRowData && row.isUser) {
        final text = row.item.text ?? '';
        final id = leadUserMessageIdOf(text);
        if (!raw && _isDelivery(text)) continue;
        if (id != null) ids?[id] = out.length;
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

    // Wrong-task links.
    ids.forEach((messageId, userIndex) {
      final m = messageById[messageId];
      if (m == null) return;
      final bound = m.taskId == null ? null : taskById[m.taskId];
      final draft = bound != null && bound.state == LeadTaskState.draft;
      if (m.binding != 'lead' && !draft) return;
      // The bridge refuses to move the message that started a task.
      if (bound != null && !draft && bound.firstMessageId == messageId) return;
      final end = turnEnd(userIndex);
      for (var i = userIndex + 1; i < end; i++) {
        final r = out[i];
        if (r is MessageRowData && !r.isUser) {
          add(
            i + 1,
            _rankWrongTask,
            0,
            TranscriptRow.extension(kLeadRowWrongTask, (
              userMessageId: messageId,
              currentTaskId: m.taskId,
              isNewTaskDraft: draft,
              state: state,
            ), key: messageId),
          );
          break;
        }
      }
    });

    // Rows that belong to a moment rather than to a message.
    final timed = <({int at, TranscriptRow row})>[];
    for (final task in state.tasks) {
      if (task.state != LeadTaskState.done) continue;
      final at = task.finishedAt ?? task.lastActivityAt;
      if (at == null) continue;
      timed.add((
        at: at,
        row: TranscriptRow.extension(kLeadRowDone, (
          task: task,
          state: state,
        ), key: task.id),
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
    timed.sort((a, b) => a.at.compareTo(b.at));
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
