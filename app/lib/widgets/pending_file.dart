import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:file_selector/file_selector.dart' as fs;

import '../services/upload_service.dart';
import 'attachment_file.dart';
import 'clipboard_files.dart';
import 'clipboard_image.dart';

/// A file chosen for attaching before any session exists to receive it.
///
/// [bytes] is null for a file over the upload cap: the chip still needs its
/// name and size to say why it was refused, but holding up to a cap's worth of
/// bytes per refused file would only pin memory for a message.
class PendingFile {
  const PendingFile({
    required this.name,
    required this.size,
    required this.bytes,
    this.mimeType,
  });

  final String name;
  final int size;
  final Uint8List? bytes;
  final String? mimeType;

  bool get tooLarge => bytes == null;
}

/// Reads one file for attaching, refusing by size without ever throwing.
///
/// The declared size is checked before the stream is touched so an oversized
/// file is never opened; the running count still guards a size that was unknown
/// or grew after it was stat'd, and stops reading at the first overrun rather
/// than buffering the rest.
Future<PendingFile> readPendingFile({
  required String? reportedName,
  String? fallbackExtension,
  String? mimeType,
  required int? declaredSize,
  required Stream<List<int>> Function() stream,
  int limit = UploadService.kMaxUploadBytes,
}) async {
  final name = attachmentFileName(reportedName, fallbackExtension);
  if (declaredSize != null && declaredSize > limit) {
    return PendingFile(
      name: name,
      size: declaredSize,
      bytes: null,
      mimeType: mimeType,
    );
  }
  final builder = BytesBuilder(copy: false);
  var seen = 0;
  await for (final chunk in stream()) {
    seen += chunk.length;
    if (seen > limit) {
      return PendingFile(
        name: name,
        size: seen,
        bytes: null,
        mimeType: mimeType,
      );
    }
    builder.add(chunk);
  }
  return PendingFile(
    name: name,
    size: seen,
    bytes: builder.takeBytes(),
    mimeType: mimeType,
  );
}

/// Opens the platform picker (multi-select) and reads the selection.
///
/// [openFiles] is the test seam for the native dialog. Empty when the user
/// cancels. [maxFiles] bounds how many of the selection are read into memory.
Future<List<PendingFile>> pickPendingFiles({
  Future<List<XFile>> Function()? openFiles,
  int limit = UploadService.kMaxUploadBytes,
  int? maxFiles,
}) async {
  var files = await (openFiles ?? fs.openFiles)();
  if (maxFiles != null && files.length > maxFiles) {
    files = files.take(maxFiles).toList();
  }
  final out = <PendingFile>[];
  for (final file in files) {
    int? length;
    try {
      length = await file.length();
    } catch (_) {
      // length() is unsupported on some platforms; the running count in
      // readPendingFile still enforces the cap.
    }
    out.add(
      await readPendingFile(
        reportedName: file.name,
        declaredSize: length,
        stream: file.openRead,
        limit: limit,
      ),
    );
  }
  return out;
}

/// Files on the system clipboard, or failing that an image on it.
///
/// Folders are refused as the terminal paste is, through [onError]. Reading
/// stops once [maxFiles] files are held, so later URIs are never touched.
Future<List<PendingFile>> readClipboardPendingFiles({
  Future<List<Uri>> Function()? readFiles,
  Future<ClipboardImage?> Function()? readImage,
  void Function(String message)? onError,
  int limit = UploadService.kMaxUploadBytes,
  int? maxFiles,
}) async {
  final uris = await (readFiles ?? readClipboardFiles)();
  if (uris.isNotEmpty) {
    final out = <PendingFile>[];
    for (final uri in uris) {
      if (maxFiles != null && out.length >= maxFiles) break;
      final name = attachmentFileName(
        uri.pathSegments.where((part) => part.isNotEmpty).lastOrNull,
        null,
      );
      try {
        final file = File.fromUri(uri);
        final stat = await file.stat();
        if (stat.type == FileSystemEntityType.directory) {
          onError?.call('Cannot paste folder "$name" — copy files instead');
          continue;
        }
        if (stat.type != FileSystemEntityType.file) {
          onError?.call('Could not read "$name" from the clipboard');
          continue;
        }
        out.add(
          await readPendingFile(
            reportedName: name,
            declaredSize: stat.size,
            stream: file.openRead,
            limit: limit,
          ),
        );
      } catch (_) {
        onError?.call('Could not read "$name" from the clipboard');
      }
    }
    return out;
  }
  final image = await (readImage ?? readClipboardImage)();
  if (image == null) return const [];
  final extension = image.fileName.contains('.')
      ? image.fileName.split('.').last
      : 'png';
  final bytes = image.bytes;
  return [
    PendingFile(
      name: 'Pasted image.$extension',
      size: bytes.length,
      bytes: bytes.length > limit ? null : bytes,
      mimeType: image.mimeType,
    ),
  ];
}
