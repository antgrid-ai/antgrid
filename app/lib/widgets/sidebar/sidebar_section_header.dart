import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// How a [SidebarSectionHeader] is coloured. Neutral (null) is the quiet
/// section label; a tone is for the one section that asks for the user.
enum SidebarSectionTone { warning }

/// The label above a sidebar section ("SESSIONS", "NEEDS YOU · 2"), with an
/// optional control at its end.
///
/// Sits at the side nav's own inset, so its text starts where the rows' leading
/// slots do and its control ends on the same rail as the rows' trailing marks.
///
/// It carries no space of its own above the band, so the label sits as far
/// from the divider above as from the content below; a section that ends
/// above another leaves that gap itself.
class SidebarSectionHeader extends StatelessWidget {
  const SidebarSectionHeader({
    super.key,
    required this.label,
    this.count,
    this.tone,
    this.trailing,
  });

  final String label;

  /// Shown after the label, in the same style.
  final int? count;
  final SidebarSectionTone? tone;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final scope = CarbonSideNavScope.of(context);
    final color = switch (tone) {
      SidebarSectionTone.warning => t.colors.supportWarning,
      null => t.colors.textSecondary,
    };
    final text = count == null
        ? label.toUpperCase()
        : '${label.toUpperCase()} · $count';
    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: scope.inset,
        end: scope.endInset,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: t.isTouch ? t.minTarget : CarbonSizes.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.typography.label.copyWith(color: color),
                ),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}
