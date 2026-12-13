import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/app_toast.dart';
import '../../lead/lead_request_ui.dart';
import '../../lead/lead_strings.dart';
import '../../models/lead_state.dart';
import '../../providers/lead_sidebar.dart';
import '../../providers/providers.dart' show warmServiceFor;
import '../../services/lead_service.dart';
import '../carbon_confirm.dart';

const Duration _kClosedNoticeWait = Duration(seconds: 10);

/// Confirms, closes the project's Lead, and tells the user which unmerged work
/// was kept. Nothing is sent unless the user confirms.
Future<void> showLeadCloseFlow(
  BuildContext context,
  ProviderContainer container,
  LeadSidebarRow row,
) async {
  final ok = await showCarbonConfirm(
    context,
    title: leadCloseTitle(row.projectName),
    body: kLeadCloseBody,
    confirmLabel: kLeadCloseConfirm,
    cancelLabel: kLeadCloseKeep,
    danger: true,
  );
  if (!ok || !context.mounted) return;

  final service = await warmServiceFor(
    container,
    row.entryId,
    (s) => s.leadService,
  );
  if (!context.mounted) return;
  if (service == null) {
    showAppToast(context, kLeadCouldNotReach, kind: ToastKind.error);
    return;
  }

  // Listening before the request goes out: the notice can land before the
  // result does, and a broadcast stream replays nothing.
  final closed = Completer<LeadClosedNotice?>();
  final sub = service.noticeStream.listen((n) {
    if (n is LeadClosedNotice && !closed.isCompleted) closed.complete(n);
  });
  final timer = Timer(_kClosedNoticeWait, () {
    if (!closed.isCompleted) closed.complete(null);
  });
  try {
    final result = await leadRequestOrToast(
      context,
      service,
      LeadActionKind.close,
    );
    if (result == null) return;
    final notice = await closed.future;
    // No notice in time: the row drops out with the next advert instead.
    if (notice == null || !context.mounted) return;
    final text = notice.kept.isEmpty
        ? kLeadKeptNothing
        : notice.kept.map((k) => leadKept(k.title, k.branches)).join('\n');
    showAppToast(context, text, kind: ToastKind.info);
  } finally {
    timer.cancel();
    unawaited(sub.cancel());
  }
}
