import 'dart:typed_data';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../util/detached.dart';
import '../../util/image_thumbnail.dart';

const double _kThumbnailExtent = CarbonSpacing.spacing07;
const double _kCompactItemHeight = CarbonSpacing.spacing08;
const double _kDesktopItemWidth = CarbonSpacing.spacing13 + CarbonSpacing.spacing11;

/// Key of the progress rule, present only while a chip reports progress.
const Key kAttachmentProgressRuleKey = ValueKey('attachment-chip-progress');

/// One attachment as the chips draw it. Plain data so the owner maps whatever
/// its provider holds onto it and the widget reads no state of its own.
class AttachmentChipData {
  const AttachmentChipData({
    required this.id,
    required this.name,
    required this.sizeLabel,
    this.thumbnailBytes,
    this.error = false,
    this.progress,
  });

  final String id;
  final String name;
  final String sizeLabel;

  /// The image's own bytes; the chip downscales them once for its thumbnail.
  final Uint8List? thumbnailBytes;

  final bool error;

  /// 0..1 while the file is being copied, null otherwise.
  final double? progress;
}

class AttachmentChips extends StatelessWidget {
  const AttachmentChips({
    super.key,
    required this.items,
    required this.onRemove,
    this.removable = true,
  });

  final List<AttachmentChipData> items;
  final ValueChanged<String> onRemove;
  final bool removable;

  @override
  Widget build(BuildContext context) {
    final touch = CarbonTheme.of(context).isTouch;
    final chips = [
      for (final item in items)
        _AttachmentChip(
          key: ValueKey('attachment-chip-${item.id}'),
          data: item,
          removable: removable,
          onRemove: () => onRemove(item.id),
        ),
    ];
    if (touch) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < chips.length; i++) ...[
            if (i > 0) const SizedBox(height: CarbonSpacing.spacing02),
            chips[i],
          ],
        ],
      );
    }
    return Wrap(
      spacing: CarbonSpacing.spacing03,
      runSpacing: CarbonSpacing.spacing02,
      children: [
        for (final chip in chips) SizedBox(width: _kDesktopItemWidth, child: chip),
      ],
    );
  }
}

class _AttachmentChip extends StatefulWidget {
  const _AttachmentChip({
    super.key,
    required this.data,
    required this.removable,
    required this.onRemove,
  });

  final AttachmentChipData data;
  final bool removable;
  final VoidCallback onRemove;

  @override
  State<_AttachmentChip> createState() => _AttachmentChipState();
}

class _AttachmentChipState extends State<_AttachmentChip> {
  /// Decoded once per chip: the chip is keyed by id, so a rebuild with the same
  /// bytes must not decode again.
  Uint8List? _thumbnail;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(_AttachmentChip old) {
    super.didUpdateWidget(old);
    if (!identical(old.data.thumbnailBytes, widget.data.thumbnailBytes)) {
      _thumbnail = null;
      _decode();
    }
  }

  void _decode() {
    final source = widget.data.thumbnailBytes;
    if (source == null) return;
    detached('AttachmentChips', 'thumbnail decode failed', () async {
      final decoded = await decodeThumbnail(source);
      if (!mounted || !identical(source, widget.data.thumbnailBytes)) return;
      setState(() => _thumbnail = decoded);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final data = widget.data;
    final level = (CarbonLayer.of(context) + 1).clamp(1, 3);
    final thumbnail = _thumbnail;
    final progress = data.progress;

    final row = Padding(
      padding: const EdgeInsets.only(left: CarbonSpacing.spacing03),
      child: Row(
        children: [
          SizedBox.square(
            dimension: _kThumbnailExtent,
            child: thumbnail != null
                ? Image.memory(
                    thumbnail,
                    width: _kThumbnailExtent,
                    height: _kThumbnailExtent,
                    fit: BoxFit.cover,
                    filterQuality: FilterQuality.medium,
                  )
                : Center(
                    child: CarbonIcon(
                      CarbonIcons.document,
                      color: colors.iconSecondary,
                    ),
                  ),
          ),
          const SizedBox(width: CarbonSpacing.spacing03),
          if (data.error) ...[
            CarbonIcon(CarbonIcons.warningAltFilled, color: colors.supportError),
            const SizedBox(width: CarbonSpacing.spacing02),
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  data.name,
                  style: theme.typography.code.copyWith(
                    color: colors.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  data.sizeLabel,
                  style: theme.typography.helper.copyWith(
                    color: data.error
                        ? colors.textError
                        : colors.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );

    final strokeInset =
        data.error || progress != null ? CarbonBorders.focus : 0.0;

    return Stack(
        children: [
          Positioned.fill(child: ColoredBox(color: theme.layer(level))),
          // Inset by the stroke width so the remove button's focus ring is
          // drawn clear of the error outline and progress rule painted above.
          Padding(
            padding: EdgeInsets.all(strokeInset),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight:
                    (theme.isTouch ? theme.minTarget : _kCompactItemHeight) -
                    2 * strokeInset,
              ),
              child: Row(
                children: [
                  Expanded(child: row),
                  if (widget.removable)
                    CarbonButton.iconOnly(
                      icon: const CarbonIcon(CarbonIcons.close),
                      semanticLabel: 'Remove ${data.name}',
                      onPressed: widget.onRemove,
                    ),
                ],
              ),
            ),
          ),
          if (progress != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: CarbonBorders.indicator,
              child: ColoredBox(
                key: kAttachmentProgressRuleKey,
                color: colors.borderSubtle01,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FractionallySizedBox(
                    widthFactor: progress.clamp(0.0, 1.0),
                    child: ColoredBox(
                      color: colors.interactive,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
          if (data.error)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  key: kAttachmentErrorOutlineKey,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: colors.supportError,
                      width: CarbonBorders.focus,
                    ),
                  ),
                ),
              ),
            ),
        ],
    );
  }
}

/// Key of the error outline, present only on an errored chip.
const Key kAttachmentErrorOutlineKey = ValueKey('attachment-chip-error');
