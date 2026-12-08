import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import 'attach_progress.dart';

/// The in-flight attach readout, shaped as a twin of `CarbonSendToAgentButton`
/// so the terminal's floating overlays read as one family.
///
/// [IgnorePointer] by construction: it floats over live terminal text, and a
/// tap target there would compete with drag-selection for the same pixels.
///
/// Reads the Carbon theme, so it must sit under an `AbCarbonScope`.
class TerminalUploadStrip extends StatelessWidget {
  const TerminalUploadStrip({super.key, required this.progress});

  final AttachProgress progress;

  /// Wide enough for a typical file name without letting a long one push the
  /// strip across the terminal it overlays.
  static const double _width = 176;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final done = progress.phase == AttachPhase.done;
    return IgnorePointer(
      child: Container(
        width: _width,
        padding: const EdgeInsets.symmetric(
          horizontal: CarbonSpacing.spacing04,
          vertical: CarbonSpacing.spacing03,
        ),
        // A plain plate rather than a tinted one: it floats over code, and the
        // phase is carried by the bar and its status glyph.
        decoration: BoxDecoration(
          color: colors.background,
          border: Border.all(color: theme.borderSubtle(0)),
        ),
        // The unknown-length steps rest as a static band: a sweep on a readout
        // that floats over the terminal would be a constant distraction for as
        // long as the bridge takes to confirm.
        child: CarbonProgressBar(
          size: CarbonProgressBarSize.small,
          label: progress.statusFirstLabel,
          value: progress.fraction,
          animateIndeterminate: false,
          status: done
              ? CarbonProgressBarStatus.finished
              : CarbonProgressBarStatus.active,
        ),
      ),
    );
  }
}
