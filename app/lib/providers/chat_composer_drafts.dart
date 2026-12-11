import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/transcript/composer/composer_attachments.dart';
import '../widgets/transcript/composer/composer_controller.dart';

/// In-memory chat drafts keyed by session. Navigation can remount a transcript,
/// but a session mutation must release the controller once that session is gone.
///
/// Held image attachments live beside the draft: an image waiting to be sent is
/// part of what the user wrote, and a remount (session switch, chat/terminal
/// flip, a reconnect after the picker backgrounded the app) must not lose it.
class ChatComposerDrafts {
  final _controllers = <String, ComposerController>{};

  final _attachments = <String, List<ComposerAttachment>>{};

  /// The live list for [sessionId], shared by every composer mounted on it, so
  /// the incoming State of a keyed remount sees what the outgoing one holds.
  List<ComposerAttachment> attachmentsFor(String sessionId) =>
      _attachments.putIfAbsent(sessionId, () => []);

  final _attachmentSignals = <String, ValueNotifier<int>>{};

  /// Ticks when an attachment for [sessionId] changes. An upload outlives the
  /// composer that started it, and a keyed remount mounts the next composer
  /// before the old one goes, so whichever is on screen must hear the result.
  ValueListenable<int> attachmentsSignal(String sessionId) =>
      _attachmentSignals.putIfAbsent(sessionId, () => ValueNotifier(0));

  void attachmentsChanged(String sessionId) =>
      _attachmentSignals[sessionId]?.value++;

  /// Sessions whose transcript is on screen right now, counted because a keyed
  /// remount builds the incoming State before the outgoing one is disposed.
  final _holders = <String, int>{};

  /// Retired while still on screen — see [remove].
  final _retired = <String, ComposerController>{};

  ComposerController forSession(String sessionId) {
    _holders.update(sessionId, (n) => n + 1, ifAbsent: () => 1);
    return _controllers.putIfAbsent(sessionId, ComposerController.new);
  }

  /// The transcript for [sessionId] has unmounted and no longer reads the
  /// controller. Paired with [forSession]; call it from `dispose`, never
  /// instead of it, because a draft must survive an ordinary remount.
  void release(String sessionId) {
    final holders = (_holders[sessionId] ?? 1) - 1;
    if (holders > 0) {
      _holders[sessionId] = holders;
      return;
    }
    _holders.remove(sessionId);
    _retired.remove(sessionId)?.dispose();
    _settleAttachments(sessionId);
  }

  /// With no composer left to finish them, only what can be resumed survives:
  /// an image still on the device, and an upload cut off mid-send goes back to
  /// waiting rather than being dropped. Everything else belonged to a State
  /// that is gone and would otherwise read as busy forever.
  void _settleAttachments(String sessionId) {
    final list = _attachments[sessionId];
    if (list == null) return;
    list.removeWhere((a) {
      if (a.original == null || a.bytes == null) return true;
      switch (a.status) {
        case AttachmentStatus.held:
        case AttachmentStatus.error:
          return false;
        case AttachmentStatus.uploading:
          a.uploadGeneration++;
          a.status = AttachmentStatus.held;
          return false;
        case AttachmentStatus.probing:
        case AttachmentStatus.done:
          return true;
      }
    });
    if (list.isEmpty) _attachments.remove(sessionId);
  }

  void remove(String sessionId) {
    _attachments.remove(sessionId);
    _attachmentSignals.remove(sessionId);
    final controller = _controllers.remove(sessionId);
    if (controller == null) return;
    // The delete/archive RPC returns before the state push that unmounts the
    // transcript, so the editor for the session being retired is routinely
    // still on screen and still listening. Disposing the controller under it
    // throws "used after being disposed" out of the editor's own teardown —
    // hand it to [release] instead.
    if (_holders.containsKey(sessionId)) {
      _retired[sessionId] = controller;
      return;
    }
    controller.dispose();
  }

  void clear() {
    for (final sessionId in _controllers.keys.toList()) {
      remove(sessionId);
    }
    _attachments.clear();
    _attachmentSignals.clear();
  }
}

final chatComposerDraftsProvider = Provider<ChatComposerDrafts>((ref) {
  final drafts = ChatComposerDrafts();
  ref.onDispose(drafts.clear);
  return drafts;
});

/// Call after a session is archived or deleted; an id must never retain an
/// editor controller once it can no longer be reopened.
void clearChatComposerDraft(ProviderContainer ref, String sessionId) =>
    ref.read(chatComposerDraftsProvider).remove(sessionId);
