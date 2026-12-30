import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// The fill of a Lead row for the state of its press, null at rest.
Color? leadRowFill(BuildContext context, CarbonInteractionState s) {
  final t = CarbonTheme.of(context);
  final level = CarbonLayer.of(context);
  return s.pressed
      ? t.layerActive(level)
      : s.hovered
      ? t.layerHover(level)
      : null;
}

/// How far a row's fill and focus ring reach past its content on each side, so
/// neither ends flush against the icon or the date.
const double kLeadRowBleed = CarbonSpacing.spacing03;

/// The fill and focus ring of a row, reaching [kLeadRowBleed] past [child] on
/// both sides. Only painted outside its bounds, so the content and its rule
/// lines stay where they are; whatever holds the row leaves that room.
class LeadRowSurface extends StatelessWidget {
  const LeadRowSurface({
    super.key,
    required this.state,
    required this.child,
  });

  final CarbonInteractionState state;
  final Widget child;

  Widget _bled(Widget child) => Positioned(
    left: -kLeadRowBleed,
    right: -kLeadRowBleed,
    top: 0,
    bottom: 0,
    child: child,
  );

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    fit: StackFit.passthrough,
    children: [
      _bled(
        ColoredBox(
          color: leadRowFill(context, state) ?? const Color(0x00000000),
        ),
      ),
      child,
      // Over the content, whose rule line would cut into the ring.
      _bled(
        CarbonFocusRing(
          visible: state.focusVisible,
          child: const SizedBox.expand(),
        ),
      ),
    ],
  );
}

/// A pressable row that holds links of its own, each in a [LeadRowLink].
///
/// A press held on a link reaches the row's own tap recognizer too, before
/// either has won, so the row would show itself pressed for a press that is the
/// link's.
class LeadLinkRow extends StatefulWidget {
  const LeadLinkRow({
    super.key,
    required this.label,
    required this.onPressed,
    required this.builder,
    required this.child,
    this.excludeChildSemantics = false,
    this.bleeds = false,
  });

  final String label;
  final VoidCallback onPressed;
  final Widget Function(BuildContext context, Color? fill, Widget child)
  builder;
  final Widget child;
  final bool excludeChildSemantics;

  /// The row has no box of its own, so its fill is a [LeadRowSurface] and
  /// [builder] is given no fill to draw.
  final bool bleeds;

  @override
  State<LeadLinkRow> createState() => _LeadLinkRowState();
}

class _LeadLinkRowState extends State<LeadLinkRow> {
  /// Read only when the interaction rebuilds, which its own press does.
  bool _onLink = false;

  @override
  Widget build(BuildContext context) => CarbonInteraction(
    label: widget.label,
    onPressed: widget.onPressed,
    excludeChildSemantics: widget.excludeChildSemantics,
    builder: (context, s, child) {
      final own = _onLink
          ? CarbonInteractionState(
              hovered: s.hovered,
              focusVisible: s.focusVisible,
              enabled: s.enabled,
            )
          : s;
      return widget.bleeds
          ? LeadRowSurface(
              state: own,
              child: widget.builder(context, null, child!),
            )
          : CarbonFocusRing(
              visible: own.focusVisible,
              child: widget.builder(context, leadRowFill(context, own), child!),
            );
    },
    child: widget.child,
  );
}

/// A link inside a [LeadLinkRow], whose press is not the row's.
class LeadRowLink extends StatelessWidget {
  const LeadRowLink({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    void set(bool down) =>
        context.findAncestorStateOfType<_LeadLinkRowState>()?._onLink = down;
    return Listener(
      onPointerDown: (_) => set(true),
      onPointerUp: (_) => set(false),
      onPointerCancel: (_) => set(false),
      child: child,
    );
  }
}
