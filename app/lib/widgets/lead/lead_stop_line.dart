import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../lead/lead_strings.dart';
import '../../models/lead_state.dart';

/// The divider between two goals where the agent stops until it may go on.
class LeadStopLine extends StatelessWidget {
  const LeadStopLine({super.key, required this.stop, this.removed = false});

  final LeadStopKind stop;

  /// A proposed change takes this stop away.
  final bool removed;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final label = switch (stop) {
      LeadStopKind.check => kLeadStopCheck,
      LeadStopKind.user => kLeadStopUser,
    };
    final rule = Expanded(
      child: SizedBox(
        height: CarbonBorders.hairline,
        child: ColoredBox(color: t.borderSubtle(CarbonLayer.of(context))),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing02),
      // Bounds the label so large text wraps while the rules take the rest,
      // which a flexible label would not leave them.
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            rule,
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * 0.9),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: CarbonSpacing.spacing03,
                ),
                child: Text(
                  label,
                  semanticsLabel: removed ? leadStopRemovedAria(label) : null,
                  textAlign: TextAlign.center,
                  style: t.typography.helper.copyWith(
                    color: t.colors.textHelper,
                    decoration: removed ? TextDecoration.lineThrough : null,
                  ),
                ),
              ),
            ),
            rule,
          ],
        ),
      ),
    );
  }
}
