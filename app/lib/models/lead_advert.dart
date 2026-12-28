import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

import 'lead_state.dart' show LeadRunStatus;

// Hand-mirrors `LeadAdvertSummarySchema` in `bridge/src/lead/contracts.ts`.
// Parsing is defensive like the other advert fields: a wrong type reads as
// absent and a newer bridge's extra keys are ignored, so one odd frame cannot
// blank a sidebar.

int _count(Object? v) => v is num ? (v.toInt() < 0 ? 0 : v.toInt()) : 0;

/// One thing the Lead is waiting on the user for, as the advert carries it.
@immutable
class LeadAdvertNeedsYouItem {
  const LeadAdvertNeedsYouItem({
    required this.taskId,
    required this.title,
    required this.question,
    required this.since,
  });

  /// Null for an item that belongs to the Lead itself, not to a task.
  final String? taskId;

  /// Empty for a Lead-level item.
  final String title;
  final String question;
  final int since;

  static LeadAdvertNeedsYouItem? fromJson(Object? json) {
    if (json is! Map) return null;
    final taskId = json['taskId'];
    final title = json['title'];
    final question = json['question'];
    final since = json['since'];
    if (question is! String || since is! num) return null;
    return LeadAdvertNeedsYouItem(
      taskId: taskId is String ? taskId : null,
      title: title is String ? title : '',
      question: question,
      since: since.toInt(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LeadAdvertNeedsYouItem &&
      other.taskId == taskId &&
      other.title == title &&
      other.question == question &&
      other.since == since;

  @override
  int get hashCode => Object.hash(taskId, title, question, since);
}

/// A project's Lead at a glance. Only a warm project whose bridge has the Lead
/// turned on advertises one.
@immutable
class LeadAdvertSummary {
  const LeadAdvertSummary({
    required this.open,
    required this.status,
    this.sessionId,
    this.tool,
    required this.tasks,
    this.drafts = 0,
    this.answered = 0,
    required this.unfinished,
    required this.needsYou,
    this.needsYouItems = const [],
    this.storeUnreadable = false,
  });

  final bool open;
  final LeadRunStatus status;

  /// The current Lead's session row, which the session lists keep out.
  final String? sessionId;

  /// The tool id of the project's current or last Lead.
  final String? tool;
  final int tasks;

  /// Tasks the user has not started yet; the bridge keeps them out of [tasks].
  final int drafts;

  /// Finished tasks that ended in an answer; the bridge keeps them out of
  /// [tasks].
  final int answered;
  final int unfinished;
  final int needsYou;

  /// At most five, newest first.
  final List<LeadAdvertNeedsYouItem> needsYouItems;
  final bool storeUnreadable;

  /// Finished tasks waiting for the user to mark them done. An older bridge
  /// still counts cancelled ones in [tasks], and so here.
  int get toReview => tasks > unfinished ? tasks - unfinished : 0;

  /// Nothing is open or drafted, and some tasks wait for review.
  bool get finished => unfinished == 0 && drafts == 0 && tasks > 0;

  /// Null for anything that is not a summary object; a malformed item drops
  /// that item only.
  static LeadAdvertSummary? fromJson(Object? json) {
    if (json is! Map) return null;
    final open = json['open'];
    final tasks = json['tasks'];
    if (open is! bool || tasks is! num) return null;
    final status = json['status'];
    final sessionId = json['sessionId'];
    final tool = json['tool'];
    final items = json['needsYouItems'];
    final storeUnreadable = json['storeUnreadable'];
    return LeadAdvertSummary(
      open: open,
      status: LeadRunStatus.fromWire(status is String ? status : null),
      sessionId: sessionId is String && sessionId.isNotEmpty ? sessionId : null,
      tool: tool is String && tool.isNotEmpty ? tool : null,
      tasks: _count(tasks),
      drafts: _count(json['drafts']),
      answered: _count(json['answered']),
      unfinished: _count(json['unfinished']),
      needsYou: _count(json['needsYou']),
      needsYouItems: [
        if (items is List)
          for (final i in items)
            ?LeadAdvertNeedsYouItem.fromJson(i),
      ],
      storeUnreadable: storeUnreadable is bool && storeUnreadable,
    );
  }

  static const _items = ListEquality<LeadAdvertNeedsYouItem>();

  @override
  bool operator ==(Object other) =>
      other is LeadAdvertSummary &&
      other.open == open &&
      other.status == status &&
      other.sessionId == sessionId &&
      other.tool == tool &&
      other.tasks == tasks &&
      other.drafts == drafts &&
      other.answered == answered &&
      other.unfinished == unfinished &&
      other.needsYou == needsYou &&
      _items.equals(other.needsYouItems, needsYouItems) &&
      other.storeUnreadable == storeUnreadable;

  @override
  int get hashCode => Object.hash(
    open,
    status,
    sessionId,
    tool,
    tasks,
    drafts,
    answered,
    unfinished,
    needsYou,
    _items.hash(needsYouItems),
    storeUnreadable,
  );
}
