import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../agent_error_presentation.dart';
import '../transcript_rows.dart';

/// Inline notification for a turn-level [ErrorRowData], with a dismiss
/// affordance.
class ErrorBanner extends StatelessWidget {
  final ErrorRowData data;
  final VoidCallback onDismiss;
  const ErrorBanner({super.key, required this.data, required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    final error = data.error;
    final provider = error.provider;
    final category = agentErrorCategoryLabel(error.category);
    final subtitle = [
      if (error.message.trim().isNotEmpty) error.message.trim(),
      ?agentErrorRetryCopy(error),
    ].join('\n');
    return Padding(
      // Matches the disclosure rows' inset so the card lines up with them.
      padding: const EdgeInsets.symmetric(
        horizontal: CarbonSpacing.spacing03,
        vertical: CarbonSpacing.spacing02,
      ),
      child: CarbonNotification(
        kind: CarbonNotificationKind.error,
        title: provider == null ? category : '$category · $provider',
        subtitle: subtitle.isEmpty ? null : subtitle,
        // Rows rebuild whenever they scroll back into view; an assertive
        // announcement per mount would replay historical errors.
        announce: false,
        onClose: onDismiss,
      ),
    );
  }
}
