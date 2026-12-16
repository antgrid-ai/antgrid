import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/file_tree_models.dart';
import '../services/lead_service.dart' show LeadActionKind;
import 'lead_strings.dart';
import 'lead_ui_api.dart';

/// The file, or why there is none. A refused or unreachable fetch carries the
/// outcome so the widget can word it with [leadEvidenceErrorText].
class LeadEvidenceFetch {
  const LeadEvidenceFetch.loaded(FileContent this.content) : failure = null;
  const LeadEvidenceFetch.failed(LeadOutcome this.failure) : content = null;

  final FileContent? content;
  final LeadOutcome? failure;

  bool get ok => content != null;
}

/// What to tell the user when [fetch] has no file.
String leadEvidenceErrorText(LeadEvidenceFetch fetch) => switch (fetch.failure) {
  LeadRefused(:final code) => leadErrorText(code),
  _ => kLeadCouldNotReach,
};

/// Reads one kept file in bridge-sized pieces and joins them. The bridge
/// answers by evidence id, never by path, and never names the chunk size, so
/// the loop follows each chunk's own `eof` and the bytes it actually carried.
Future<LeadEvidenceFetch> fetchLeadEvidence(
  LeadRequestFn request, {
  required String taskId,
  required String goalId,
  required String evidenceId,
  bool Function() isCancelled = _never,
}) async {
  final bytes = BytesBuilder(copy: false);
  var offset = 0;
  String name = '';
  String mediaType = '';
  while (true) {
    // The viewer that asked is gone: the rest of the file would only cost
    // peer-link traffic for nobody.
    if (isCancelled()) return const LeadEvidenceFetch.failed(LeadUnreachable());
    final outcome = await request({
      'kind': LeadActionKind.getEvidence,
      'taskId': taskId,
      'goalId': goalId,
      'evidenceId': evidenceId,
      if (offset > 0) 'offset': offset,
    });
    if (outcome is! LeadOk) return LeadEvidenceFetch.failed(outcome);
    final r = outcome.result;
    final data = r['data'];
    if (data is! String || r['eof'] is! bool) {
      return const LeadEvidenceFetch.failed(LeadRefused('INTERNAL'));
    }
    final Uint8List chunk;
    try {
      chunk = base64Decode(data);
    } on FormatException {
      return const LeadEvidenceFetch.failed(LeadRefused('INTERNAL'));
    }
    if (offset == 0) {
      name = r['name'] is String ? r['name'] as String : '';
      mediaType = r['mediaType'] is String ? r['mediaType'] as String : '';
    }
    bytes.add(chunk);
    offset += chunk.length;
    if (r['eof'] == true) break;
    // A chunk that carries nothing and is not the last would repeat forever.
    if (chunk.isEmpty) {
      return const LeadEvidenceFetch.failed(LeadRefused('INTERNAL'));
    }
  }
  return LeadEvidenceFetch.loaded(
    leadEvidenceFileContent(
      name: name,
      mediaType: mediaType,
      bytes: bytes.takeBytes(),
    ),
  );
}

bool _never() => false;

/// The [FileContent] the shared viewer router renders: images and PDFs as
/// base64 with their media type, everything else as text when the bytes are
/// valid UTF-8, and as base64 (download only) when they are not.
FileContent leadEvidenceFileContent({
  required String name,
  required String mediaType,
  required Uint8List bytes,
}) {
  final binaryViewable =
      (mediaType.startsWith('image/') && mediaType != 'image/svg+xml') ||
      mediaType == 'application/pdf';
  if (!binaryViewable) {
    try {
      final text = utf8.decode(bytes);
      return FileContent(
        path: name,
        content: text,
        size: bytes.length,
        utf8Valid: true,
        mimeType: mediaType.isEmpty ? null : mediaType,
      );
    } on FormatException {
      // Falls through to the byte path below.
    }
  }
  return FileContent(
    path: name,
    content: base64Encode(bytes),
    size: bytes.length,
    encoding: 'base64',
    mimeType: mediaType.isEmpty ? 'application/octet-stream' : mediaType,
  );
}

typedef LeadEvidenceKey = ({String taskId, String goalId, String evidenceId});

/// A kept file, fetched on first read and dropped with the viewer that asked.
/// A failure is returned as a value so the viewer can word it; it never toasts.
final leadEvidenceProvider = FutureProvider.autoDispose
    .family<LeadEvidenceFetch, LeadEvidenceKey>((ref, key) async {
      final request = ref.watch(leadRequestFnProvider);
      if (request == null) {
        return const LeadEvidenceFetch.failed(LeadUnreachable());
      }
      var disposed = false;
      ref.onDispose(() => disposed = true);
      try {
        return await fetchLeadEvidence(
          request,
          taskId: key.taskId,
          goalId: key.goalId,
          evidenceId: key.evidenceId,
          isCancelled: () => disposed,
        );
      } catch (_) {
        return const LeadEvidenceFetch.failed(LeadUnreachable());
      }
    });
