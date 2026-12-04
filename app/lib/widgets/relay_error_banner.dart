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
  const RelayErrorBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final b = ref.watch(relayErrorBannerProvider);
    if (b == null) return const SizedBox.shrink();

    String? title;
    String subtitle;
    if (b.code == 'SESSIONS') {
      // The producer prefixes its detail with the sentence used as the title;
      // repeating it would read twice.
      title = _sessionsTitle;
      subtitle = b.message.startsWith(_sessionsTitle)
          ? b.message.substring(_sessionsTitle.length)
          : b.message;
      subtitle = subtitle.replaceFirst(RegExp(r'^[:\s]+'), '');
      if (subtitle.isEmpty) {
        subtitle = title;
        title = null;
      }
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
        closeLabel: 'Dismiss',
        onClose: () => ref.read(relayErrorBannerProvider.notifier).set(null),
      ),
    );
  }
}
