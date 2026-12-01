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
/// offers [onRetry] is an error notification; a state with nothing pending
/// ([inFlight] false) is one quiet line; anything else is in flight and gets
/// the strip with a measure under it. Needs a Carbon scope above it.
class TerminalHydrationStrip extends StatelessWidget {
  const TerminalHydrationStrip({
    super.key,
    required this.label,
    required this.tone,
    required this.inFlight,
    this.startedAtMs,
    this.onRetry,
  });

  final String label;

  /// A warning leads with the warning glyph, because it says keystrokes are not
  /// being delivered. Whether a measure is drawn is [inFlight]'s call alone,
  /// because routine progress is neutral and still shows one. The kind of a
  /// failure follows [onRetry].
  final AbStatusTone tone;

  /// Whether something is still pending: draws the progress bar. False for a
  /// lifecycle fact (the run ended, the terminal is gone) that has nothing to
  /// measure.
  final bool inFlight;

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
                    if (tone == AbStatusTone.warning) ...[
                      const CarbonStatusIcon(CarbonStatusKind.warning),
                      const SizedBox(width: CarbonSpacing.spacing03),
                    ],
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
