import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../carbon_confirm.dart';

/// Asks whether to close [task] although [asks] are still open on it. Backing
/// out any way other than the confirming button answers no.
Future<bool> showLeadMarkDoneDialog(
  BuildContext context, {
  required LeadStateModel state,
  required LeadTaskModel task,
  required List<LeadCloseAsk> asks,
  required LeadClosePreviewView? preview,
}) async {
  final action = leadCloseLabel(task, preview);
  final confirmed = await showCarbonConfirmModal<bool>(
    context,
    builder: (modalContext) => CarbonModal.confirmation(
      title: leadCloseAskTitle(action),
      body: _Body(
        groups: leadCloseAskGroups(task.title, asks),
        branchLine: leadCloseAskBranchLine(state, task, preview),
      ),
      secondary: CarbonModalAction(
        label: kLeadCancel,
        onPressed: () => Navigator.of(modalContext).pop(false),
      ),
      primary: CarbonModalAction(
        label: action,
        onPressed: () => Navigator.of(modalContext).pop(true),
      ),
    ),
  );
  return confirmed ?? false;
}

class _Body extends StatelessWidget {
  const _Body({required this.groups, required this.branchLine});

  final List<({String intro, List<String> quotes})> groups;
  final String? branchLine;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final quiet = t.typography.body.copyWith(color: t.colors.textSecondary);
    final quote = t.typography.body.copyWith(color: t.colors.textPrimary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: CarbonSpacing.spacing04,
      children: [
        for (final g in groups) ...[
          Text(g.intro, style: quiet),
          for (final q in g.quotes) Text(q, style: quote),
        ],
        if (branchLine != null) Text(branchLine!, style: quiet),
      ],
    );
  }
}
