import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The ids of sessions created by a start that is still copying attachments.
///
/// Auto-start paths must treat a held id like a queued start (see
/// `sessionStartQueued`): the session exists and reports `running: false`
/// while its files copy, so a bare start from a row tap, the kebab or the
/// workspace bootstrap would replace the one that carries the prompt.
final sessionStartHoldProvider =
    NotifierProvider<SessionStartHold, Set<String>>(SessionStartHold.new);

class SessionStartHold extends Notifier<Set<String>> {
  @override
  Set<String> build() => const <String>{};

  void hold(String id) {
    if (state.contains(id)) return;
    state = {...state, id};
  }

  void release(String id) {
    if (!state.contains(id)) return;
    state = {...state}..remove(id);
  }

  bool isHeld(String id) => state.contains(id);
}
