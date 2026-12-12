import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../design/app_toast.dart';
import '../design/widgets/pulsing_opacity.dart';
import '../launcher/host_control_client.dart';
import '../providers/auth.dart';
import '../providers/remote_access.dart';
import 'carbon_status_dot.dart';
import 'remote_access_panel.dart';

/// Machine-wide remote-access state in the desktop title bar: is THIS machine
/// reachable from your other devices at all. Not scoped to a project or to one
/// device — every account-trusted device is admitted or none is.
///
/// Reports the state; the switch lives one tap away in [RemoteAccessPanel].
/// Splitting them is the point. A header control labelled with the ACTION next
/// to an on-coloured mark contradicts itself, and a one-tap grant of the whole
/// machine — every project, to every device on the account — deserves a surface
/// that can say so before it happens.
///
/// Reads the machine-level [RemoteAccessPolicy] over the loopback control
/// plane, so it reports honestly before any device has ever connected.
class RemoteAccessControl extends ConsumerStatefulWidget {
  const RemoteAccessControl({super.key});

  @override
  ConsumerState<RemoteAccessControl> createState() =>
      _RemoteAccessControlState();
}

class _RemoteAccessControlState extends ConsumerState<RemoteAccessControl> {
  final _controller = CarbonPopupController();
  final _chipFocus = FocusNode(debugLabel: 'Remote access chip');

  /// True while the panel has a confirm modal up. The modal is a route under
  /// the same root tap region as the popup, so tapping its buttons would
  /// otherwise count as an outside tap, close the popup and unmount the row
  /// whose action the user just confirmed.
  bool _confirming = false;

  void _setConfirming(bool value) {
    if (mounted && _confirming != value) setState(() => _confirming = value);
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onOpenChanged);
  }

  void _onOpenChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onOpenChanged)
      ..dispose();
    _chipFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Surface a failed load/enable/disable as a snackbar. The provider retains
    // the last-known policy under the error (copyWithPrevious), so the chip
    // keeps showing prior state rather than vanishing; this only fires on the
    // transition INTO error to avoid re-toasting on every rebuild.
    ref.listen<AsyncValue<RemoteAccessPolicy>>(remoteAccessPolicyProvider, (
      prev,
      next,
    ) {
      if (next is AsyncError && prev is! AsyncError) {
        showAppToast(context, 'Could not update remote access. Try again.', kind: ToastKind.error);
      }
    });

    final async = ref.watch(remoteAccessPolicyProvider);
    final policy = async.value;
    // Admission is account trust, so with no account there is no other device
    // the switch could let in: "on" would claim a reach the machine does not
    // have. Only a definite sign-out counts — an unconfirmed session (cold
    // start, offline) keeps reporting the switch.
    final signedOut = ref.watch(signedInProvider) == false;
    final enabled = !signedOut && policy?.enabled == true;

    final tooltip = signedOut
        ? 'Sign in to reach this machine from your other devices'
        : policy == null
        ? 'Remote access — checking this machine…'
        : enabled
        ? 'Any device signed in to your account can drive this machine'
        : 'This machine is not reachable from your other devices';
    // No value yet — first load, or an error that never resolved to one. The
    // button stays visible and still opens the panel: with the control gone
    // the user has no affordance and no retry surface on a persistent host
    // error, and a control that looks decided while knowing nothing is worse
    // than one that admits it doesn't know yet.
    final label = signedOut
        ? 'Remote: sign in'
        : policy == null
        ? 'Remote'
        : enabled
        ? 'Remote on'
        : 'Remote off';
    // A ghost button, not a tag: it opens a panel, and Carbon gives header
    // actions buttons. The label is the state and the green dot repeats it, so
    // "on" never rests on colour alone.
    final button = Builder(
      builder: (context) => CarbonButton(
        key: const Key('remote-access-chip'),
        focusNode: _chipFocus,
        kind: CarbonButtonKind.ghost,
        size: CarbonButtonSize.small,
        neutral: true,
        label: label,
        maxLines: 1,
        expanded: _controller.isOpen,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: CarbonSpacing.spacing03,
          children: [
            const CarbonIcon(CarbonIcons.cellTower, size: 16),
            if (enabled)
              CarbonStatusDot(
                key: const Key('remote-access-on-dot'),
                color: CarbonTheme.of(context).colors.supportSuccess,
                size: 8,
              ),
          ],
        ),
        onPressed: _controller.toggle,
      ),
    );
    final chip = CarbonTooltip(
      message: tooltip,
      child: CarbonAnchoredPopup(
        controller: _controller,
        restoreFocus: _chipFocus,
        alignment: CarbonPopupAlignment.end,
        minWidth: _kPanelWidth,
        maxWidth: _kPanelWidth,
        dismissOnOutsideTap: !_confirming,
        popupBuilder: (context, available) => _PanelSurface(
          maxHeight: available.maxHeight,
          onConfirmingChanged: _setConfirming,
        ),
        // Dimming a control that reports state reads as "unavailable"; a flip
        // in flight is the opposite of unavailable, so it pulses instead. The
        // pulse wraps the button alone: swapping the widget above the popup
        // would remount the open panel on every flip.
        child: async.isLoading ? PulsingOpacity(child: button) : button,
      ),
    );

    return AbCarbonScope(child: chip);
  }
}

const double _kPanelWidth = 320;

/// The popover surface around [RemoteAccessPanel]. The popup primitive paints
/// nothing and owns no keyboard semantics, so the surface and the focus group
/// live here: the scope keeps Tab inside the panel instead of leaking to the
/// title bar behind it.
class _PanelSurface extends StatelessWidget {
  const _PanelSurface({
    required this.maxHeight,
    required this.onConfirmingChanged,
  });

  final double maxHeight;
  final ValueChanged<bool> onConfirmingChanged;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final level = CarbonLayer.of(context);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Remote access',
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.layer(level),
          border: Border.all(color: t.borderSubtle(level)),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: t.colors.shadow,
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: FocusScope(
            child: FocusTraversalGroup(
              child: SingleChildScrollView(
                child: RemoteAccessPanel(
                  onConfirmingChanged: onConfirmingChanged,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
