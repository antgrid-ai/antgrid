import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../models/subscription_info.dart';
import '../widgets/carbon_confirm.dart';

/// Browser URL where subscription changes (cancel, resume, plan) are managed.
String subscriptionManageUrl(String licenseApiUrl) {
  final base = licenseApiUrl.replaceAll(RegExp(r'/+$'), '');
  return '$base/dashboard';
}

/// Shown when the user tries to buy or change a subscription on the wrong platform.
Future<void> showCrossPlatformBillingDialog(
  BuildContext context, {
  required String provider,
  required String licenseApiUrl,
}) {
  final manageUrl = crossPlatformManageUrl(
    provider: provider,
    licenseApiUrl: licenseApiUrl,
  );
  return showCarbonConfirmModal<void>(
    context,
    builder: (_) => _CrossPlatformBillingDialog(
      title: crossPlatformDialogTitle(provider),
      manageUrl: manageUrl,
    ),
  );
}

class _CrossPlatformBillingDialog extends StatelessWidget {
  const _CrossPlatformBillingDialog({
    required this.title,
    required this.manageUrl,
  });

  final String title;
  final String manageUrl;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final body = t.typography.body.copyWith(color: t.colors.textPrimary);
    return CarbonModal(
      size: CarbonModalSize.xs,
      title: title,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'You can\'t make changes to your subscription inside this app, '
            'because you purchased this subscription on another platform.',
            style: body,
          ),
          const SizedBox(height: CarbonSpacing.spacing05),
          Text(
            'Go to $manageUrl in a browser to change your subscription.',
            style: body,
          ),
        ],
      ),
      actions: [
        CarbonModalAction(
          label: 'Close',
          kind: CarbonButtonKind.tertiary,
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
