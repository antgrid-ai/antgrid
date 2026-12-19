import 'lead_state.dart';

/// A full `lead:state` frame. Each one replaces the last; nothing merges.
class LeadStateMessage {
  const LeadStateMessage({required this.state});

  final LeadStateModel state;

  static LeadStateMessage? fromJson(Map<String, dynamic> json) {
    final state = LeadStateModel.fromJson(json);
    return state == null ? null : LeadStateMessage(state: state);
  }
}

/// The answer to one `lead:request`, matched to it by [requestId].
class LeadResultMessage {
  const LeadResultMessage({
    required this.requestId,
    required this.ok,
    this.result,
    this.errorCode,
    this.errorMessage,
    this.errorDetail,
  });

  final String requestId;
  final bool ok;
  final Map<String, Object?>? result;
  final String? errorCode;
  final String? errorMessage;

  /// A refusal's structured extra, for example the state an already-answered
  /// approval is in. Null when the bridge sent none or sent a non-object.
  final Map<String, Object?>? errorDetail;

  static LeadResultMessage? fromJson(Map<String, dynamic> json) {
    final requestId = json['requestId'];
    final ok = json['ok'];
    if (requestId is! String || ok is! bool) return null;
    final result = json['result'];
    final error = json['error'];
    final detail = error is Map ? error['detail'] : null;
    return LeadResultMessage(
      requestId: requestId,
      ok: ok,
      result: result is Map ? Map<String, Object?>.from(result) : null,
      errorCode: error is Map && error['code'] is String
          ? error['code'] as String
          : null,
      errorMessage: error is Map && error['message'] is String
          ? error['message'] as String
          : null,
      errorDetail: detail is Map ? Map<String, Object?>.from(detail) : null,
    );
  }
}

/// A one-off `lead:notice`, not part of the state.
class LeadNoticeMessage {
  const LeadNoticeMessage({required this.projectId, required this.notice});

  final String projectId;
  final LeadNotice notice;

  static LeadNoticeMessage? fromJson(Map<String, dynamic> json) {
    final projectId = json['projectId'];
    final raw = json['notice'];
    if (projectId is! String || raw is! Map<String, dynamic>) return null;
    final notice = LeadNotice.fromJson(raw);
    if (notice == null) return null;
    return LeadNoticeMessage(projectId: projectId, notice: notice);
  }
}
