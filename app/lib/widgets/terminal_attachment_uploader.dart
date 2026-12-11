import 'dart:async';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/upload_target.dart';
import '../services/upload_service.dart';
import 'attach_progress.dart';
import 'markup/image_markup_editor.dart';

/// Exactly [UploadService.upload]'s signature, so a live service's method
/// tears off straight into [TerminalAttachmentUploader.resolveUpload].
typedef UploadRunner =
    Future<String> Function({
      required String fileName,
      required Uint8List bytes,
      String? mimeType,
      void Function(int sent, int total)? onProgress,
    });

/// An image the user picked on a phone or tablet that has not been typed into
/// the terminal yet. Typing the path cannot be taken back, so the pick waits on
/// the board for Insert, Edit or Discard; nothing leaves the device meanwhile.
@immutable
class PendingTerminalImage {
  const PendingTerminalImage({
    required this.original,
    required this.originalName,
    required this.bytes,
    required this.fileName,
    required this.sourceSize,
    required this.target,
    required this.terminalId,
    this.originalMimeType,
    this.mimeType,
    this.state = const ImageEditState(),
    this.error,
  });

  /// What the picker returned. A second Edit starts from these, never from the
  /// flattened [bytes], so a crop can be widened again.
  final Uint8List original;
  final String originalName;
  final String? originalMimeType;

  /// What Insert uploads.
  final Uint8List bytes;
  final String fileName;
  final String? mimeType;

  final ImageEditState state;
  final Size sourceSize;

  /// Captured when the picker opened: focus and the checkout's services can both
  /// change before the user decides.
  final UploadTarget target;
  final String terminalId;

  /// Why the last Insert failed; shown on the card.
  final String? error;

  PendingTerminalImage withEdit(ImageEditResult result) => PendingTerminalImage(
    original: original,
    originalName: originalName,
    originalMimeType: originalMimeType,
    bytes: result.bytes,
    fileName: result.fileName,
    mimeType: result.mimeType,
    state: result.state,
    sourceSize: sourceSize,
    target: target,
    terminalId: terminalId,
  );

  PendingTerminalImage withError(String message) => PendingTerminalImage(
    original: original,
    originalName: originalName,
    originalMimeType: originalMimeType,
    bytes: bytes,
    fileName: fileName,
    mimeType: mimeType,
    state: state,
    sourceSize: sourceSize,
    target: target,
    terminalId: terminalId,
    error: message,
  );
}

/// Attach progress per terminal rather than per view of it. On a phone the
/// file picker backgrounds the app, the reconnect rebuilds the terminal view,
/// and the upload finishes in the uploader of a view that is gone — a board
/// keyed by terminal is how the view built in its place still shows it.
///
/// Reference-counted: every view showing a terminal, every attach running
/// against it and every finished state still on show holds the key, and the
/// entry goes when the last one lets go.
class TerminalAttachBoard {
  final Map<String, _Entry> _entries = {};

  /// Terminals closed for good. Terminal ids are never reused, so an Insert
  /// still uploading when its tab closed must not stage the image back.
  final Set<String> _closed = {};

  /// Null once [owner] holds the terminal; otherwise the [UploadException] code
  /// that says why not. A waiting image refuses everything but its own Insert,
  /// so a second attach cannot type a path in front of one the user has yet to
  /// decide on.
  String? _reserve(String key, Object owner, {bool allowPending = false}) {
    final entry = _entries[key];
    if (!allowPending && entry?.pending.value != null) return 'PENDING_REVIEW';
    final progress = entry?.progress.value;
    if (entry?.owner != null ||
        (progress != null && progress.phase != AttachPhase.done)) {
      return 'BUSY';
    }
    acquire(key);
    _entries[key]!.owner = owner;
    return null;
  }

  /// Parks [image] for [key]. It holds the key itself, so the card is still
  /// there when the picker has backgrounded the app and the view that opened it
  /// has been rebuilt.
  void stage(String key, PendingTerminalImage image) {
    if (_closed.contains(key)) return;
    final entry = _entries.putIfAbsent(key, _Entry.new);
    if (entry.pending.value == null) entry.holders++;
    entry.pending.value = image;
  }

  PendingTerminalImage? pendingOf(String key) => _entries[key]?.pending.value;

  /// For a view that holds [key] (see [acquire]).
  ValueListenable<PendingTerminalImage?> pendingListenable(String key) =>
      _entries[key]!.pending;

  /// Replaces the waiting image, if one still waits: an edit can finish after
  /// the user's terminal has gone.
  void updatePending(
    String key,
    PendingTerminalImage Function(PendingTerminalImage current) update,
  ) {
    final entry = _entries[key];
    final current = entry?.pending.value;
    if (entry == null || current == null) return;
    entry.pending.value = update(current);
  }

  /// Hands the waiting image to [owner] and reserves the terminal for it in one
  /// step, so the attach that follows is not refused by the very image it
  /// types. Null, with the image left waiting, when there is none or an upload
  /// already holds the terminal.
  PendingTerminalImage? takePending(String key, Object owner) {
    final entry = _entries[key];
    final image = entry?.pending.value;
    if (entry == null || image == null) return null;
    if (_reserve(key, owner, allowPending: true) != null) return null;
    entry.pending.value = null;
    release(key);
    return image;
  }

  /// The terminal behind [key] was closed: its waiting image goes, and nothing
  /// can stage another for it.
  void close(String key) {
    _closed.add(key);
    clearPending(key);
  }

  void clearPending(String key) {
    final entry = _entries[key];
    if (entry == null || entry.pending.value == null) return;
    entry.pending.value = null;
    release(key);
  }

  /// For sign-out: a waiting image is private pixels the account no longer owns.
  void clearAllPending() {
    _closed.clear();
    for (final key in [
      for (final e in _entries.entries)
        if (e.value.pending.value != null) e.key,
    ]) {
      clearPending(key);
    }
  }

  void _releaseReservation(String key, Object owner) {
    if (!identical(_entries[key]?.owner, owner)) return;
    _entries[key]!.owner = null;
    release(key);
  }

  ValueNotifier<AttachProgress?> acquire(String key) {
    final entry = _entries.putIfAbsent(key, _Entry.new);
    entry.holders++;
    return entry.progress;
  }

  void release(String key) {
    final entry = _entries[key];
    if (entry == null || --entry.holders > 0) return;
    _entries.remove(key);
    entry.progress.dispose();
    entry.pending.dispose();
  }

  /// Whether a view, not just this attach's own holds, is showing [key].
  bool shownElsewhere(String key, {required int ownHolds}) =>
      (_entries[key]?.holders ?? 0) > ownHolds;
}

final class _Entry {
  final ValueNotifier<AttachProgress?> progress = ValueNotifier(null);
  final ValueNotifier<PendingTerminalImage?> pending = ValueNotifier(null);
  int holders = 0;
  Object? owner;
}

final terminalAttachBoardProvider = Provider<TerminalAttachBoard>(
  (ref) => TerminalAttachBoard(),
);

/// Uploads bytes to the bridge's staging dir and types the returned host path
/// into the terminal. The single pipeline behind every attach gesture (the
/// attach button, an image paste, a file drop) so they cannot diverge on the
/// busy state, the size cap, or the inserted text.
///
/// [attach] never throws or returns a path: every outcome leaves through
/// [insert], [onError] or the [board], so a `void` callback can fire it
/// through `detached(...)` with nothing left to handle.
class TerminalAttachmentUploader {
  TerminalAttachmentUploader({
    required this.board,
    required this.boardKey,
    required this.resolveUpload,
    required this.insert,
    required this.onError,
  });

  final TerminalAttachBoard board;

  /// The [board] key of the terminal an attach starting now would type into.
  final String Function() boardKey;

  /// Resolved per call, never captured: an upload takes seconds, and the
  /// checkout's service bundle can be swept out from under one in that window.
  final UploadRunner? Function() resolveUpload;

  /// Receives the ready-to-type text, quotes and trailing space included.
  /// May wait (a terminal still re-attaching after a reconnect); the strip
  /// stays up until it settles, and a throw is reported like any failure.
  final FutureOr<void> Function(String text) insert;

  /// Receives [uploadErrorText] copy for every failure.
  final void Function(String message) onError;

  /// How long the finished state stays up before the strip clears. Long enough
  /// to be read by someone whose eyes were on the prompt line, short enough not
  /// to linger over the output it overlays.
  static const Duration kDoneHold = Duration(milliseconds: 1200);

  bool _disposed = false;
  bool _disposeRequested = false;
  int _holders = 0;
  String? _batchKey;
  bool _attaching = false;
  ({Timer timer, String key, VoidCallback clear})? _pendingClear;

  /// Reserves the terminal even while a batch is reading its next file. The
  /// board also excludes attachments started by a replacement view.
  Future<void> exclusive(Future<void> Function() operation) =>
      keepAliveDuring(() async {
        final key = boardKey();
        final refusal = _batchKey != null ? 'BUSY' : board._reserve(key, this);
        if (refusal != null) {
          onError(uploadErrorText(UploadException(refusal, ''), 'clipboard'));
          return;
        }
        _batchKey = key;
        try {
          await operation();
        } finally {
          _batchKey = null;
          board._releaseReservation(key, this);
        }
      });

  /// A native picker can outlive the terminal view during reconnection.
  Future<void> keepAliveDuring(Future<void> Function() operation) async {
    if (_disposed) return;
    _holders++;
    try {
      await operation();
    } finally {
      _holders--;
      if (_disposeRequested && _holders == 0) dispose();
    }
  }

  Future<void> attach({
    required Uint8List bytes,
    required String fileName,
    String? mimeType,
  }) async {
    final failure = await _attach(
      bytes: bytes,
      fileName: fileName,
      mimeType: mimeType,
    );
    if (failure != null) onError(uploadErrorText(failure, fileName));
  }

  /// Insert on the waiting image: takes it off the board, reserving the
  /// terminal in the same step, and types its path like any other attach.
  ///
  /// A failure puts the image back, edits and all, with the reason on it for the
  /// card to show — the user picked it and cropped it, and should not have to
  /// start over because the connection blipped. [onError] speaks only when the
  /// image cannot come back: a NOT_TYPED failure has already staged the file,
  /// and a second Insert would stage it again.
  Future<void> insertPending() async {
    if (_disposed) return;
    final key = boardKey();
    if (board.pendingOf(key) == null) return;
    final image = _batchKey != null || _attaching
        ? null
        : board.takePending(key, this);
    if (image == null) {
      onError(
        uploadErrorText(
          const UploadException('BUSY', ''),
          board.pendingOf(key)?.fileName ?? '',
        ),
      );
      return;
    }
    _batchKey = key;
    Object? failure;
    try {
      failure = await _attach(
        bytes: image.bytes,
        fileName: image.fileName,
        mimeType: image.mimeType,
      );
    } finally {
      _batchKey = null;
      board._releaseReservation(key, this);
    }
    if (failure == null) return;
    final message = uploadErrorText(failure, image.fileName);
    if (failure is UploadException && failure.code == 'NOT_TYPED') {
      onError(message);
    } else {
      board.stage(key, image.withError(message));
    }
  }

  /// The failure, or null when the path was typed (or this uploader is gone).
  Future<Object?> _attach({
    required Uint8List bytes,
    required String fileName,
    String? mimeType,
  }) async {
    if (_disposed) return null;
    // Checked here rather than left to the bridge: the bytes are already in app
    // memory, and the wire round trip only ends in the same TOO_LARGE.
    if (bytes.length > UploadService.kMaxUploadBytes) {
      return const UploadException('TOO_LARGE', '');
    }
    final key = boardKey();
    final inBatch = _batchKey == key;
    if (_attaching) return const UploadException('BUSY', '');
    if (!inBatch) {
      final refusal = board._reserve(key, this);
      if (refusal != null) return UploadException(refusal, '');
    }
    _attaching = true;
    final progress = board.acquire(key);
    Object? failure;
    try {
      final run = resolveUpload();
      if (run == null) return const UploadException('OFFLINE', '');

      _settlePendingClear();
      progress.value = AttachProgress.staging(fileName);
      try {
        final path = await run(
          fileName: fileName,
          bytes: bytes,
          mimeType: mimeType,
          onProgress: (sent, total) => progress.value = AttachProgress.tick(
            fileName: fileName,
            sent: sent,
            total: total,
          ),
        );
        await insert('"$path" ');
        final done = AttachProgress(
          fileName: fileName,
          phase: AttachPhase.done,
        );
        progress.value = done;
        // Its own hold, so the finished state outlives this attach's.
        board.acquire(key);
        _pendingClear = (
          timer: Timer(kDoneHold, _settlePendingClear),
          key: key,
          clear: () {
            if (identical(progress.value, done)) progress.value = null;
            board.release(key);
          },
        );
      } catch (error) {
        // The strip has no room for a failure state that a snackbar states
        // better, and leaving a dead bar over the output would outlive the
        // read.
        progress.value = null;
        failure = error;
      }
    } finally {
      board.release(key);
      _attaching = false;
      if (!inBatch) board._releaseReservation(key, this);
    }
    return failure;
  }

  void _settlePendingClear() {
    final pending = _pendingClear;
    _pendingClear = null;
    pending?.timer.cancel();
    pending?.clear();
  }

  void dispose() {
    _disposeRequested = true;
    if (_holders > 0) return;
    if (_disposed) return;
    _disposed = true;
    // A view still showing the terminal keeps the finished state up for the
    // whole hold; with nobody watching there is nothing left to hold for.
    final key = _pendingClear?.key;
    if (key == null || !board.shownElsewhere(key, ownHolds: 1)) {
      _settlePendingClear();
    }
  }
}
