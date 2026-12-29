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
  });

  final String label;
  final VoidCallback onPressed;
  final Widget Function(BuildContext context, Color? fill, Widget child)
  builder;
  final Widget child;
  final bool excludeChildSemantics;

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
    builder: (context, s, child) => CarbonFocusRing(
      visible: s.focusVisible,
      child: widget.builder(
        context,
        leadRowFill(
          context,
          _onLink
              ? CarbonInteractionState(hovered: s.hovered, enabled: s.enabled)
              : s,
        ),
        child!,
      ),
    ),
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
