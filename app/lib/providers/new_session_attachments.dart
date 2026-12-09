import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../project/project_session.dart';
import '../services/upload_service.dart';
import '../widgets/attach_progress.dart';
import 'new_session_start.dart';

/// Most files one start may carry.
const int kMaxNewSessionAttachments = 10;

const String kAttachmentCapMessage = 'You can attach up to 10 files.';

/// A file held for the next start. Nothing uploads before Start, because the
/// session that owns the destination checkout does not exist yet.
@immutable
class NewSessionAttachment {
  const NewSessionAttachment({
    required this.id,
    required this.fileName,
    required this.sizeBytes,
    required this.bytes,
    this.mimeType,
  });

  final String id;
  final String fileName;
  final int sizeBytes;

  /// Held in memory from the gesture onward: drop data dies when the drop
  /// handler returns. Null exactly when the file is over the upload cap, so a
  /// refused file never pins its bytes.
  final Uint8List? bytes;
  final String? mimeType;

  bool get tooLarge => bytes == null;
}

/// The files attached to the draft. Their lifetime is the prompt draft's:
/// cleared where it is cleared, kept where it is kept.
final newSessionAttachmentsProvider =
    NotifierProvider<NewSessionAttachments, List<NewSessionAttachment>>(
      NewSessionAttachments.new,
    );

class NewSessionAttachments extends Notifier<List<NewSessionAttachment>> {
  int _seq = 0;

  @override
  List<NewSessionAttachment> build() => const [];

  /// Returns false when nothing was added: the [kMaxNewSessionAttachments] cap
  /// is hit, or a start is running and owns the list.
  bool add(String fileName, int sizeBytes, Uint8List? bytes, String? mimeType) {
    if (ref.read(newSessionStartInFlightProvider)) return false;
    if (state.length >= kMaxNewSessionAttachments) return false;
    final tooLarge = sizeBytes > UploadService.kMaxUploadBytes;
    state = [
      ...state,
      NewSessionAttachment(
        id: 'att-${_seq++}',
        fileName: fileName,
        sizeBytes: sizeBytes,
        bytes: tooLarge ? null : bytes,
        mimeType: mimeType,
      ),
    ];
    return true;
  }

  void remove(String id) {
    if (ref.read(newSessionStartInFlightProvider)) return;
    if (!state.any((a) => a.id == id)) return;
    state = [
      for (final a in state)
        if (a.id != id) a,
    ];
  }

  void clear() {
    if (state.isEmpty) return;
    state = const [];
  }
}

/// The first attachment that cannot be uploaded, or null. Start is blocked
/// while one exists, so the user removes it rather than starting without it.
final newSessionAttachmentTooLargeProvider = Provider<NewSessionAttachment?>((
  ref,
) {
  for (final a in ref.watch(newSessionAttachmentsProvider)) {
    if (a.tooLarge) return a;
  }
  return null;
});

/// Per-file copy progress by attachment id, for the chips.
final newSessionCopyProgressProvider =
    NotifierProvider<NewSessionCopyProgress, Map<String, AttachProgress>>(
      NewSessionCopyProgress.new,
    );

class NewSessionCopyProgress extends Notifier<Map<String, AttachProgress>> {
  @override
  Map<String, AttachProgress> build() => const {};

  void set(String id, AttachProgress progress) {
    state = {...state, id: progress};
  }

  void clear() {
    if (state.isEmpty) return;
    state = const {};
  }
}

typedef NewSessionUploader =
    UploadService Function(ProjectSession session, String checkoutId);

/// Builds the start-owned uploader. A provider so tests can substitute the
/// transport-level upload without a real bridge.
final newSessionUploaderProvider = Provider<NewSessionUploader>(
  (ref) =>
      (session, checkoutId) =>
          UploadService.fromSession(session, checkoutId: checkoutId),
);

/// Binary units, whole numbers: the 20 MiB cap reads "20 MB". Rounds up past
/// the cap so an over-cap file never reads as equal to it, on the chip and in
/// the message alike.
String attachmentSizeLabel(int bytes) {
  const kb = 1024;
  const mb = 1024 * kb;
  final overCap = bytes > UploadService.kMaxUploadBytes;
  if (bytes >= mb) {
    final n = bytes / mb;
    return '${overCap ? n.ceil() : n.round()} MB';
  }
  if (bytes >= kb) return '${(bytes / kb).round()} KB';
  return '$bytes B';
}

String attachmentTooLargeMessage(NewSessionAttachment a) {
  final size = attachmentSizeLabel(a.sizeBytes);
  return '${a.fileName} is $size. Files can be up to '
      '${attachmentSizeLabel(UploadService.kMaxUploadBytes)}; remove it to start.';
}
