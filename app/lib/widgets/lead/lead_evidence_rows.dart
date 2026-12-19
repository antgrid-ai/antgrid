import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart' show Material, MaterialType;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_evidence.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../carbon_bottom_sheet.dart';
import '../file_download.dart';
import '../file_viewer_router.dart';
import '../viewer_header.dart';

/// The files kept as evidence under a goal, one "name · size" row each. A tap
/// opens the file in the shared viewer; nothing is read until then.
class LeadEvidenceRows extends StatelessWidget {
  const LeadEvidenceRows({
    super.key,
    required this.taskId,
    required this.goal,
  });

  final String taskId;
  final LeadGoalModel goal;

  @override
  Widget build(BuildContext context) {
    final files = goal.evidence;
    if (files.isEmpty) return const SizedBox.shrink();
    return Semantics(
      container: true,
      label: kLeadEvidenceHeading,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final e in files)
            Align(
              alignment: Alignment.centerLeft,
              child: CarbonLink(
                label: leadEvidenceRow(e),
                size: CarbonLinkSize.small,
                button: true,
                onPressed: () => unawaited(
                  showLeadEvidenceViewer(
                    context,
                    taskId: taskId,
                    goalId: goal.id,
                    evidence: e,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Opens one kept file: a dialog on desktop, a sheet on the phone. The viewer's
/// own header carries Download (and Share where the platform has one).
Future<void> showLeadEvidenceViewer(
  BuildContext context, {
  required String taskId,
  required String goalId,
  required LeadEvidenceModel evidence,
}) => showCarbonModal<void>(
  context,
  presentation: leadIsPhone(context)
      ? const CarbonBottomSheetPresentation()
      : const CarbonModalPresentation.centered(),
  builder: (_) => _EvidenceViewer(
    keyed: (taskId: taskId, goalId: goalId, evidenceId: evidence.id),
    name: evidence.name,
  ),
);

class _EvidenceViewer extends ConsumerWidget {
  const _EvidenceViewer({required this.keyed, required this.name});

  final LeadEvidenceKey keyed;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final fetch = ref.watch(leadEvidenceProvider(keyed));
    final height = (MediaQuery.sizeOf(context).height * 0.6).clamp(
      240.0,
      640.0,
    );
    final Widget body = fetch.when(
      loading: () => Row(
        children: [
          const CarbonLoading(size: CarbonLoadingSize.small),
          const SizedBox(width: CarbonSpacing.spacing03),
          Text(
            kLeadEvidenceLoading,
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
          ),
        ],
      ),
      error: (_, _) => Text(
        kLeadCouldNotReach,
        style: t.typography.body.copyWith(color: t.colors.textError),
      ),
      data: (f) => f.content == null
          ? Text(
              leadEvidenceErrorText(f),
              style: t.typography.body.copyWith(color: t.colors.textError),
            )
          // Material above the viewers: the media viewers still expect one,
          // and a modal route supplies none. The kept name is not a path in
          // the project, so the viewers' own path header (which can build one)
          // is turned off and only the download stays.
          : Material(
              type: MaterialType.transparency,
              child: SizedBox(
                height: height,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ViewerToolbar(
                      children: [
                        const Spacer(),
                        FileDownloadButton(content: f.content!),
                      ],
                    ),
                    Expanded(
                      child: ViewerChrome(
                        child: FileViewerRouter(
                          fileContent: f.content,
                          onClose: () => Navigator.of(context).pop(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
    return CarbonModal.informational(
      title: name,
      size: CarbonModalSize.lg,
      body: body,
    );
  }
}
