import 'package:flutter/widgets.dart';

import '../design/app_toast.dart';
import '../models/lead_messages.dart';
import '../services/pending_reply.dart' show SessionDownException;
import '../services/lead_service.dart';
import 'lead_strings.dart';

/// Runs a `lead:request` and turns every failure into the one toast it
/// deserves. Returns the result when ok, null otherwise (after a toast, except
/// for an answer that was already given: the next `lead:state` drops that item).
Future<LeadResultMessage?> leadRequestOrToast(
  BuildContext context,
  LeadService service,
  String kind, [
  Map<String, Object?> fields = const {},
]) async {
  final LeadResultMessage result;
  try {
    result = await service.request(kind, fields);
  } on LeadRequestTimeout {
    return context.mounted ? _toast(context, kLeadCouldNotReach) : null;
  } on SessionDownException {
    return context.mounted ? _toast(context, kLeadCouldNotReach) : null;
  } catch (_) {
    return context.mounted ? _toast(context, kLeadCouldNotReach) : null;
  }
  if (result.ok) return result;
  if (result.errorCode == 'ALREADY_ANSWERED') return null;
  return context.mounted ? _toast(context, leadErrorText(result.errorCode)) : null;
}

LeadResultMessage? _toast(BuildContext context, String text) {
  showAppToast(context, text, kind: ToastKind.error);
  return null;
}
