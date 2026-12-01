import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../design/ab_status_tone.dart';
import 'terminal_elapsed.dart';

/// Names what a terminal pane is doing while it cannot yet show a trustworthy
/// screen: attaching, refreshing, input paused, ended, or failed with a way to
/// retry.
///
/// Pure presentation that owns no gestures — the caller derives [label] and
/// [tone] from `TerminalAttachStage`/`inputPaused` and owns every callback. The
/// host floats it over the top of the pane, so showing or clearing it never
/// changes the terminal's size and must not send a resize to the guest's grid.
///
/// Three shapes, by what the user can do about the state: a failure that
/// offers [onRetry] is an error notification; a neutral [tone] (the run is
/// over, nothing is pending) is one quiet line; anything else is in flight and
/// gets the strip with a measure under it. Needs a Carbon scope above it.
class TerminalHydrationStrip extends StatelessWidget {
  const TerminalHydrationStrip({
    super.key,
    required this.label,
    required this.tone,
    this.startedAtMs,
    this.onRetry,
  });

  final String label;

  /// Only [AbStatusTone.neutral] changes the rendering, and it means the run is
  /// over with nothing pending (no progress bar); every other tone is in flight
  /// and shows one. The kind of a failure follows [onRetry].
  final AbStatusTone tone;

  /// Drives a [TerminalElapsed] readout when set; omitted (no counter) when
  /// null, e.g. a failure with no in-flight pull left to time.
  final int? startedAtMs;

  /// Renders the failure notification with a Retry action when set.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final retry = onRetry;
    // The notification announces itself, so it must not also sit in a live
    // region of ours.
    if (retry != null) {
      return CarbonNotification(
        kind: CarbonNotificationKind.error,
        subtitle: label,
        action: CarbonNotificationAction(label: 'Retry', onPressed: retry),
      );
    }
    final t = CarbonTheme.of(context);
    final inFlight = tone != AbStatusTone.neutral;
    return Semantics(
      label: label,
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.colors.layer01,
          border: Border(
            bottom: BorderSide(
              color: t.borderSubtle(CarbonLayer.of(context)),
            ),
          ),
        ),
        child: SizedBox(
          width: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: CarbonSpacing.spacing05,
                  vertical: CarbonSpacing.spacing03,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.typography.body.copyWith(
                          color: inFlight
                              ? t.colors.textPrimary
                              : t.colors.textSecondary,
                        ),
                      ),
                    ),
                    if (startedAtMs != null) ...[
                      const SizedBox(width: CarbonSpacing.spacing03),
                      TerminalElapsed(
                        startedAtMs: startedAtMs!,
                        style: t.typography.code.copyWith(
                          color: t.colors.textHelper,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (inFlight)
                ExcludeSemantics(
                  child: CarbonProgressBar(
                    size: CarbonProgressBarSize.small,
                    animateIndeterminate: false,
                    label: label,
                    hideLabel: true,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
