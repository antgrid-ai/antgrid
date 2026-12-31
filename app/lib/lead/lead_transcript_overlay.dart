import 'dart:math' show max;

import 'package:collection/collection.dart';

import '../models/agent_event.dart';
import '../models/lead_state.dart';
import '../widgets/transcript/transcript_rows.dart';
import 'custom_instructions.dart';
import 'lead_primary.dart';
import 'lead_reply_actions.dart';
import 'lead_user_prefix.dart';

const kLeadRowConfirm = 'lead.confirm';
const kLeadRowLeadAnswered = 'lead.answered';
const kLeadRowDecision = 'lead.decision';
const kLeadRowAnswerTo = 'lead.answer_to';
const kLeadRowHandOver = 'lead.hand_over';
const kLeadRowPlan = 'lead.plan';
const kLeadRowTodosChanges = 'lead.todo_changes';
const kLeadRowCancelConfirm = 'lead.cancel_confirm';
const kLeadRowStoreUnreadable = 'lead.store_unreadable';
const kLeadRowReady = 'lead.ready';
const kLeadRowSwitched = 'lead.switched';
const kLeadRowStartedFresh = 'lead.started_fresh';
const kLeadRowStopped = 'lead.stopped';
const kLeadRowCompacting = 'lead.compacting';
const kLeadRowInstructions = 'lead.instructions';

const kLeadReplyMenu = 'lead.reply_menu';

/// What the message a reply answers started or changed, under that reply.
const kLeadReplyFooter = 'lead.reply_footer';

typedef LeadConfirmPayload = ({
  LeadTaskModel task,
  bool full,
  bool holdsPrimary,
});
typedef LeadPlanPayload = ({
  LeadPlanHeaderModel plan,
  LeadStateModel state,
  bool holdsPrimary,
});
typedef LeadTodosChangesPayload = ({
  LeadChangeSetModel changeSet,
  LeadStateModel state,
  bool holdsPrimary,
});
/// What a [kLeadRowInstructions] row says about the user's custom instructions:
/// read, read with a text unlike the one before it in the chat, or gone.
enum LeadInstructionsGiven { read, changed, cleared }

typedef LeadCancelConfirmPayload = ({
  LeadNeedsYouModel needsYou,
  LeadTaskModel task,
  bool holdsPrimary,
});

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

// Within one insertion point: task rows, then the time-placed rows, so a later
// row never jumps a card. The caption of an answer sorts last because it sits
// above the bubble that follows the earlier turn's rows.
const int _rankTask = 0;
const int _rankTimed = 1;
const int _rankAnswerTo = 2;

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
/// only, with each draft's confirmation placed in it.
class LeadRowMerger {
  // Keyed on the source item so a stripped user message keeps one identity
  // across merges and the transcript's row cache can reuse its widget.
  final Expando<List<AgentItem>> _stripped = Expando();

  final Expando<CustomInstructionsSplit> _split = Expando();

  List<TranscriptRow>? _lastBase;
  LeadStateModel? _lastState;
  bool? _lastRaw;
  bool? _lastPinnedShown;
  List<TranscriptRow>? _lastMerged;

  // Per state, because a streaming reply merges on every flush while the state
  // stays the same.
  Map<String, LeadTriageContent> _triage = const {};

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

  /// A user row's text without the custom instructions sent with it. Everything
  /// that looks at how such a row begins has to read this one.
  CustomInstructionsSplit _ownText(AgentItem item) =>
      _split[item] ??= splitCustomInstructions(item.text ?? '');

  /// Each reply's item id mapped to the user message it answers. Read from
  /// [base], where a delivery hidden from the chat still ends the message's
  /// turn.
  Map<String, String> _replyTargets(List<TranscriptRow> base) {
    final targets = <String, String>{};
    String? waiting;
    for (final row in base) {
      if (row is! MessageRowData) continue;
      if (row.isUser) {
        // Several queued lines can arrive as one row; the reply is under the
        // last of them. A delivery carries no message id.
        waiting = leadUserMessageIdOf(
          leadUserMessagesIn(_ownText(row.item).text).last,
        );
      } else if (row.isReply && waiting != null) {
        targets[row.item.itemId] = waiting;
        waiting = null;
      }
    }
    return targets;
  }

  /// Steps 1 and 2: the conversation filter and the strip of what the bridge
  /// added to a user row, custom instructions becoming a line of their own.
  /// [ids] gets each user message id mapped to its index in the result.
  List<TranscriptRow> _clean(
    List<TranscriptRow> base,
    bool raw,
    Map<String, int>? ids,
  ) {
    final out = <TranscriptRow>[];
    final seen = <String>{};
    String? lastGiven;
    void addGiven(AgentItem item, String given) {
      out.add(
        TranscriptRow.extension(
          kLeadRowInstructions,
          given.isEmpty
              ? LeadInstructionsGiven.cleared
              : (lastGiven ?? '').isEmpty || lastGiven == given
              ? LeadInstructionsGiven.read
              : LeadInstructionsGiven.changed,
          key: item.itemId,
        ),
      );
      lastGiven = given;
    }

    for (final row in base) {
      if (!raw && !_isConversation(row)) continue;
      if (row is MessageRowData && row.isUser) {
        final (:text, :given) = _ownText(row.item);
        final id = leadUserMessageIdOf(text);
        if (!raw && _isDelivery(text)) {
          if (given != null) addGiven(row.item, given);
          continue;
        }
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
        if (!raw && (id != null || given != null)) {
          final item = row.item;
          final messages = leadUserMessagesIn(text);
          // A message whose turn failed is sent again with the same copy.
          if (given != null &&
              !(given == lastGiven &&
                  messages.every(
                    (m) => seen.contains(leadUserMessageIdOf(m)),
                  ))) {
            addGiven(item, given);
          }
          final stripped = _stripped[item] ??= [
            for (final (i, m) in messages.indexed)
              item.copyWith(
                itemId: i == 0 ? item.itemId : '${item.itemId}:$i',
                text: stripLeadUserPrefix(m),
              ),
          ];
          for (final (i, m) in messages.indexed) {
            final messageId = leadUserMessageIdOf(m);
            if (messageId != null) {
              // A requeued line is injected again under the same prefix.
              if (!seen.add(messageId)) continue;
              ids?.putIfAbsent(messageId, () => out.length);
            }
            out.add(
              MessageRowData(
                stripped[i],
                turnId: row.turnId,
                isUser: true,
                timestamp: row.timestamp,
                usage: row.usage,
              ),
            );
          }
          continue;
        }
        if (id != null) ids?.putIfAbsent(id, () => out.length);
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

  /// Returns the same list while the arguments are unchanged. [pinnedShown]
  /// says the needs-you stack is on screen and holds the primary button.
  List<TranscriptRow> merge(
    List<TranscriptRow> base,
    LeadStateModel state, {
    required bool raw,
    bool pinnedShown = false,
  }) {
    if (identical(base, _lastBase) &&
        identical(state, _lastState) &&
        raw == _lastRaw &&
        pinnedShown == _lastPinnedShown) {
      return _lastMerged!;
    }
    final merged = _placePrimary(
      _merge(base, state, raw),
      leadPrimaryHolder(state, pinnedShown: pinnedShown),
    );
    _lastBase = base;
    _lastState = state;
    _lastRaw = raw;
    _lastPinnedShown = pinnedShown;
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
    final freshAt = state.lead?.freshAt;
    // From before the user started fresh. Nothing is deleted; a card that
    // still needs the user is kept by its own caller.
    bool isOld(int at) => freshAt != null && at < freshAt;

    var tail = out.length;
    while (tail > 0 &&
        (out[tail - 1] is PromptMarkerRowData ||
            out[tail - 1] is WorkingRowData)) {
      tail--;
    }

    // The next user message after a user row, else the tail.
    int nextUser(int userIndex) {
      for (var i = userIndex + 1; i < tail; i++) {
        final r = out[i];
        if (r is MessageRowData && r.isUser) return i;
      }
      return tail;
    }

    // Where a user row's turn ends: just before the next user message and the
    // line that belongs to it, else before the tail.
    int turnEnd(int userIndex) {
      final next = nextUser(userIndex);
      if (next == tail) return tail;
      final (before, message) = (out[next - 1], out[next]);
      return before is ExtensionRowData &&
              before.kind == kLeadRowInstructions &&
              message is MessageRowData &&
              before.key == message.item.itemId
          ? next - 1
          : next;
    }

    final insertions = <_Insertion>[];
    void add(int pos, int rank, int sortKey, TranscriptRow row) => insertions
        .add(_Insertion(pos, rank, sortKey, insertions.length, row));

    final messageById = {for (final m in state.userMessages) m.id: m};
    final taskById = {for (final t in state.tasks) t.id: t};

    // Draft confirmations. Only a draft is in the chat: every other task is a
    // row in the Tasks tab, so the chat stays the conversation.
    for (final task in state.tasks) {
      if (task.state != LeadTaskState.draft) continue;
      final anchorId = _anchorId(task, state);
      final anchorIndex = anchorId == null ? null : ids[anchorId];
      final row = TranscriptRow.extension(kLeadRowConfirm, (
        task: task,
        full: state.tasks.length == 1,
        holdsPrimary: false,
      ), key: task.id);
      if (anchorIndex != null) {
        add(turnEnd(anchorIndex), _rankTask, task.order, row);
      } else {
        // A task asked on another device, or older than the loaded
        // transcript, still shows: placed, not dropped.
        add(tail, _rankTask, _unanchoredBase + task.asked, row);
      }
    }

    if (!identical(state, _lastState)) {
      _triage = {
        for (final m in state.userMessages) m.id: ?leadTriageContent(state, m),
      };
    }
    final targets = _replyTargets(base);
    final closing = <String, MessageRowData>{};
    for (final row in out) {
      if (row is! MessageRowData) continue;
      final messageId = targets[row.item.itemId];
      if (messageId != null) closing.putIfAbsent(messageId, () => row);
    }
    final footers = <String, LeadTriageContent>{};
    ids.forEach((messageId, userIndex) {
      final m = messageById[messageId];
      if (m == null) return;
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
      final handOver = m.handOver;
      if (handOver != null) {
        add(
          userIndex,
          _rankAnswerTo,
          0,
          TranscriptRow.extension(kLeadRowHandOver, (
            name: handOver.name,
          ), key: messageId),
        );
      }
      final end = turnEnd(userIndex);
      final replies = out
          .getRange(userIndex + 1, end)
          .whereType<MessageRowData>()
          .where((r) => !targets.containsKey(r.item.itemId));
      // A hidden delivery can end the message's turn before its closing reply.
      // Only a later message shows that no closing reply will come, so until
      // then nothing is placed that would have to move.
      final reply =
          closing[messageId] ??
          replies.firstWhereOrNull((r) => r.isReply) ??
          (end < tail ? replies.lastOrNull : null);
      if (reply == null) return;
      targets[reply.item.itemId] = messageId;
      final triage = _triage[messageId];
      if (triage != null) footers[reply.item.itemId] = triage;
    });
    for (final (i, row) in out.indexed) {
      if (row is! MessageRowData) continue;
      if (!row.isReply && !targets.containsKey(row.item.itemId)) continue;
      final footer = footers[row.item.itemId];
      out[i] = row.withReplyChrome(
        menu: (kind: kLeadReplyMenu, target: targets[row.item.itemId] ?? ''),
        footer: footer == null
            ? null
            : (kind: kLeadReplyFooter, payload: footer),
      );
    }

    // Plan cards hang from the message that asked for the plan.
    final timedPlans = <LeadPlanHeaderModel>[];
    for (final plan in state.todos.plans) {
      if (isOld(max(plan.at, plan.confirmedAt ?? plan.at)) &&
          !leadPlanWaits(plan)) {
        continue;
      }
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
      final next = nextUser(anchorIndex);
      if (next < tail && _sentAtOrBefore(out[next], plan.at)) {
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
          holdsPrimary: false,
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
          holdsPrimary: false,
        ), key: plan.id),
      ));
    }
    for (final answer in state.leadAnswers) {
      final task = taskById[answer.taskId];
      if (task == null || isOld(answer.at)) continue;
      timed.add((
        at: answer.at,
        row: TranscriptRow.extension(kLeadRowLeadAnswered, (
          answer: answer,
          task: task,
        ), key: answer.id),
      ));
    }
    for (final decision in state.decisions) {
      if (isOld(decision.at)) continue;
      timed.add((
        at: decision.at,
        row: TranscriptRow.extension(kLeadRowDecision, (
          decision: decision,
          state: state,
        ), key: decision.id),
      ));
    }
    for (final changeSet in state.todos.changeSets) {
      final card = leadChangeCard(state, changeSet);
      if (card == null) continue;
      if (isOld(changeSet.at) && !leadChangeCardNeedsUser(state, card)) {
        continue;
      }
      timed.add((
        at: changeSet.at,
        row: TranscriptRow.extension(kLeadRowTodosChanges, (
          changeSet: changeSet,
          state: state,
          holdsPrimary: false,
        ), key: changeSet.id),
      ));
    }
    for (final n in state.needsYou) {
      final task = leadCancelConfirmTask(state, n);
      if (task == null) continue;
      timed.add((
        at: n.since,
        row: TranscriptRow.extension(kLeadRowCancelConfirm, (
          needsYou: n,
          task: task,
          holdsPrimary: false,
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

  /// Gives the primary button to the last waiting card, in place. The flag is
  /// part of the row's payload, so the view's row memo sees it change.
  static List<TranscriptRow> _placePrimary(
    List<TranscriptRow> rows,
    LeadPrimaryHolder holder,
  ) {
    if (holder != LeadPrimaryHolder.chatCard) return rows;
    for (var i = rows.length - 1; i >= 0; i--) {
      final row = rows[i];
      if (row is! ExtensionRowData) continue;
      final Object? held = switch (row.payload) {
        LeadConfirmPayload p when leadDraftWaits(p.task) => (
          task: p.task,
          full: p.full,
          holdsPrimary: true,
        ),
        LeadPlanPayload p when leadPlanWaits(p.plan) => (
          plan: p.plan,
          state: p.state,
          holdsPrimary: true,
        ),
        LeadTodosChangesPayload p
            when leadNextUpOffer(p.state, p.changeSet) != null =>
          (changeSet: p.changeSet, state: p.state, holdsPrimary: true),
        LeadCancelConfirmPayload p => (
          needsYou: p.needsYou,
          task: p.task,
          holdsPrimary: true,
        ),
        _ => null,
      };
      if (held == null) continue;
      rows[i] = TranscriptRow.extension(row.kind, held, key: row.key);
      break;
    }
    return rows;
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
