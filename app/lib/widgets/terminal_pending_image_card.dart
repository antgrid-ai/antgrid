import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import 'terminal_attachment_uploader.dart';

/// The picked image waiting for the user's say before its path is typed into the
/// terminal: a thumbnail, its name, and Insert, Edit and Discard.
///
/// The host floats it over the pane, like the upload strip, so showing or
/// clearing it never changes the terminal's size and never resizes the guest's
/// PTY. Pure presentation: the caller owns every callback. Needs a Carbon scope
/// above it.
class TerminalPendingImageCard extends StatelessWidget {
  const TerminalPendingImageCard({
    super.key,
    required this.image,
    required this.onInsert,
    required this.onEdit,
    required this.onDiscard,
  });

  final PendingTerminalImage image;
  final VoidCallback onInsert;
  final VoidCallback onEdit;
  final VoidCallback onDiscard;

  static const double _thumbnail = CarbonSpacing.spacing09;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final error = image.error;
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    return Semantics(
      container: true,
      label: 'Image waiting to be inserted: ${image.fileName}',
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(CarbonSpacing.spacing04),
        // A plain plate: it floats over terminal text.
        decoration: BoxDecoration(
          color: t.colors.background,
          border: Border.all(color: t.borderSubtle(0)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ExcludeSemantics(
                  child: SizedBox(
                    width: _thumbnail,
                    height: _thumbnail,
                    child: Image.memory(
                      image.bytes,
                      fit: BoxFit.cover,
                      cacheWidth: (_thumbnail * pixelRatio).round(),
                      gaplessPlayback: true,
                      errorBuilder: (context, error, stack) =>
                          ColoredBox(color: t.colors.layer01),
                    ),
                  ),
                ),
                const SizedBox(width: CarbonSpacing.spacing04),
                Expanded(
                  child: Text(
                    image.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.typography.code.copyWith(
                      color: t.colors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            if (error != null) ...[
              const SizedBox(height: CarbonSpacing.spacing03),
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: t.typography.body.copyWith(
                    color: t.colors.textError,
                  ),
                ),
              ),
            ],
            const SizedBox(height: CarbonSpacing.spacing03),
            // Wraps rather than shrinks: at large text sizes on a narrow phone
            // three labelled buttons do not fit a row, and each must keep its
            // full touch target.
            Wrap(
              spacing: CarbonSpacing.spacing03,
              runSpacing: CarbonSpacing.spacing03,
              children: [
                CarbonButton(
                  label: 'Discard',
                  kind: CarbonButtonKind.ghost,
                  onPressed: onDiscard,
                ),
                CarbonButton(
                  label: 'Edit',
                  kind: CarbonButtonKind.secondary,
                  onPressed: onEdit,
                ),
                CarbonButton(label: 'Insert', onPressed: onInsert),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
