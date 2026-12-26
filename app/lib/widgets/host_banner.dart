import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../launcher/host_controller.dart';
import '../providers/control_plane.dart' show hostControllerProvider;
import '../providers/host_status.dart';
import '../util/ab_log.dart';
import '../util/detached.dart';
import '../utils/platform_utils.dart';

/// Full-bleed notice for the LOCAL bridge host dying under us. Renders nothing
/// while the host is healthy (or intentionally stopped), so the healthy path
/// costs no layout.
///
/// Without this the desktop user has no signal at all: recovery is lazy (the
/// next `ensureHost`), so a crashed bridge looks like an app that has simply
/// stopped responding.
class HostBanner extends ConsumerStatefulWidget {
  const HostBanner({super.key});

  @override
  ConsumerState<HostBanner> createState() => _HostBannerState();
}

class _HostBannerState extends ConsumerState<HostBanner> {
  bool _retrying = false;

  Future<void> _retry() async {
    setState(() => _retrying = true);
    try {
      await ref.read(hostControllerProvider).retryNow();
    } catch (e) {
      // The failed status the controller publishes carries the reason; nothing
      // to add here.
      AbLog.warn('HostBanner', 'manual retry failed', fields: {'error': '$e'});
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Mobile never spawns a local host — the phase would sit at idle forever.
    if (isMobilePlatform) return const SizedBox.shrink();

    final status = ref.watch(hostStatusProvider).value;
    final phase = status?.phase;
    // Stay mounted while a manual retry is in flight: retryNow() moves the
    // phase to `starting` within a microtask, and unmounting on that would
    // hide the banner for the whole (up to 30s) spawn window — reading as
    // "the button did nothing".
    final visible =
        _retrying || phase == HostPhase.restarting || phase == HostPhase.failed;
    if (!visible) return const SizedBox.shrink();

    final failed = phase == HostPhase.failed && !_retrying;
    // The status detail is an exception's own text, so it stays in the log.
    final title = _retrying
        ? "Restarting Antgrid's local service…"
        : failed
        ? "Antgrid's local service stopped"
        : "Antgrid's local service stopped — restarting"
              '${(status?.attempt ?? 0) > 0 ? ' (attempt ${status!.attempt})' : ''}…';
    final kind = failed
        ? CarbonNotificationKind.error
        : CarbonNotificationKind.warning;

    return AbCarbonScope(
      child: CarbonNotification(
        // A kind change remounts the card so the failure is announced even
        // when it follows the warning; the card only announces on first build
        // or a switch from a polite kind.
        key: ValueKey(kind),
        kind: kind,
        title: title,
        subtitle: failed
            ? 'Agents on this machine stay offline until you restart it.'
            : null,
        action: (failed || _retrying)
            ? CarbonNotificationAction(
                label: _retrying ? 'Restarting…' : 'Restart',
                onPressed: _retrying
                    ? null
                    : () => detached('HostBanner', 'retry', _retry),
              )
            : null,
      ),
    );
  }
}
