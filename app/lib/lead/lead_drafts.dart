import 'package:flutter/widgets.dart' show PageStorageBucket;
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the user has typed or picked in Lead surfaces and not sent.
///
/// Held outside the widgets because a phone disposes the chat while the
/// workspace shows, and the workspace while the chat shows.
class LeadDrafts {
  final Map<String, PageStorageBucket> _answers = {};
  final Map<({String sessionId, String taskId}), String> _messages = {};

  /// Half-made answers to the cards pinned in the chat [sessionId].
  PageStorageBucket answersFor(String sessionId) =>
      _answers.putIfAbsent(sessionId, PageStorageBucket.new);

  String messageFor(String sessionId, String taskId) =>
      _messages[(sessionId: sessionId, taskId: taskId)] ?? '';

  void setMessage(String sessionId, String taskId, String text) {
    final key = (sessionId: sessionId, taskId: taskId);
    if (text.isEmpty) {
      _messages.remove(key);
    } else {
      _messages[key] = text;
    }
  }

  void clear() {
    _answers.clear();
    _messages.clear();
  }
}

final leadDraftsProvider = Provider<LeadDrafts>((_) => LeadDrafts());
