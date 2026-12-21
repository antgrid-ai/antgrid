import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';
import '../../util/detached.dart';
import 'composer_override.dart';
import 'context_meter.dart';

const double _menuMinWidth = CarbonSpacing.spacing13 + CarbonSpacing.spacing11 + CarbonSpacing.spacing08;

/// The desktop context meter for a session that offers commands beside its
/// reading: the gauge opens a menu headed by the token count.
class ContextMeterMenu extends StatefulWidget {
  const ContextMeterMenu({
    super.key,
    required this.usage,
    required this.actions,
  });

  final AgentUsage usage;
  final List<ComposerContextAction> actions;

  @override
  State<ContextMeterMenu> createState() => _ContextMeterMenuState();
}

class _ContextMeterMenuState extends State<ContextMeterMenu> {
  final CarbonPopupController _menu = CarbonPopupController();

  @override
  void initState() {
    super.initState();
    _menu.addListener(_changed);
  }

  @override
  void dispose() {
    _menu.removeListener(_changed);
    _menu.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final reading = ContextMeter.readingLine(widget.usage);
    return CarbonMenu(
      controller: _menu,
      preferAbove: true,
      minWidth: _menuMinWidth,
      entries: [
        CarbonMenuGroup(
          label: reading,
          children: [
            for (final a in widget.actions)
              CarbonMenuItem(
                label: a.label,
                disabledReason: a.disabledReason,
                onPressed: a.enabled
                    ? () => detached(
                        'ContextMeterMenu',
                        a.label,
                        () async {
                          await a.onPressed(context);
                        },
                      )
                    : null,
              ),
          ],
        ),
      ],
      child: CarbonInteraction(
        onPressed: _menu.toggle,
        label: 'Context ${ContextMeter.describe(widget.usage) ?? ''}'.trim(),
        expanded: _menu.isOpen,
        excludeChildSemantics: true,
        builder: (context, state, child) => CarbonFocusRing(
          visible: state.focusVisible,
          child: ColoredBox(
            color: _menu.isOpen || state.pressed
                ? t.colors.backgroundActive
                : state.hovered
                ? t.colors.backgroundHover
                : const Color(0x00000000),
            child: SizedBox(
              height: t.minTarget,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: CarbonSpacing.spacing02,
                ),
                child: Center(child: child),
              ),
            ),
          ),
        ),
        child: ContextMeter(usage: widget.usage, bare: true),
      ),
    );
  }
}
