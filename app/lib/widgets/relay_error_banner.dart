import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../providers/relay_error_banner.dart' show relayErrorBannerProvider;
import 'ab_status_helpers.dart' show friendlyErrorCopy;

const _sessionsTitle = 'Couldn\'t load this project\'s sessions';

/// Full-bleed relay-error notification. Renders nothing when there is no
/// active relay error — sized to zero so it has no layout impact.
class RelayErrorBanner extends ConsumerWidget {
  const RelayErrorBanner({super.key, this.onRetrySessions});

  /// Loads the session list again; offered only on the notice saying it failed.
  final VoidCallback? onRetrySessions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final b = ref.watch(relayErrorBannerProvider);
    if (b == null) return const SizedBox.shrink();

    String? title;
    String subtitle;
    if (b.code == 'SESSIONS') {
      title = _sessionsTitle;
      subtitle = b.message;
    } else {
      // Known codes get human copy; an unmapped code's own message is the
      // line, never the raw code beside it.
      subtitle = friendlyErrorCopy(b.code) ?? b.message;
    }

    return AbCarbonScope(
      child: CarbonNotification(
        kind: CarbonNotificationKind.error,
        title: title,
        subtitle: subtitle,
        action: b.code == 'SESSIONS' && onRetrySessions != null
            ? CarbonNotificationAction(
                label: 'Retry',
                onPressed: onRetrySessions,
              )
            : null,
        closeLabel: 'Dismiss',
        onClose: () => ref.read(relayErrorBannerProvider.notifier).set(null),
      ),
    );
  }
}
