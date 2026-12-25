import 'dart:async';
import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// The app's bundled mono family, which carries the prompt marker's glyph.
const String _promptMarkerFallback = 'JetBrains Mono NL';

/// The shell-prompt marker before the editable: the terminal-native "type
/// here" affordance, lit while the prompt has focus.
class CarbonPromptMarker extends StatelessWidget {
  const CarbonPromptMarker({
    super.key,
    required this.focused,
    required this.enabled,
  });

  final bool focused;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final code = t.typography.code;
    double lineHeight(TextStyle s) => (s.fontSize ?? 0) * (s.height ?? 1);
    // Seats the marker on the first line of the prompt, whose text is body
    // sized, however the density sizes the two.
    final top = math.max(
      0.0,
      (lineHeight(t.typography.body) - lineHeight(code)) / 2,
    );
    return Padding(
      padding: EdgeInsetsDirectional.only(
        top: top,
        end: CarbonSpacing.spacing03,
      ),
      child: Text(
        '❯',
        // IBM Plex Mono has no U+276F; without a named fallback the platform
        // substitutes whatever font has it, or draws a missing-glyph box.
        // Carbon's styles carry package: 'carbon_flutter', which TextStyle
        // prefixes onto every fallback, and the app bundles this family, not
        // the package. So a fresh style rather than code.copyWith, and
        // inherit: false, because merging into an ambient Carbon text style
        // adopts its package and prefixes the fallback all over again.
        style: TextStyle(
          inherit: false,
          fontFamily: code.fontFamily,
          fontFamilyFallback: const [_promptMarkerFallback],
          fontSize: code.fontSize,
          fontWeight: code.fontWeight,
          height: code.height,
          letterSpacing: code.letterSpacing,
          color: !enabled
              ? c.iconDisabled
              : focused
              ? c.interactive
              : c.iconSecondary,
        ),
      ),
    );
  }
}

/// The composer's send key.
///
/// Icon-only by default; a non-null [label] gives the labelled form, which
/// reserves the width of a button labelled [reserveLabel] so the slot does not
/// change width when a send turns into a stop.
class CarbonComposerSendKey extends StatelessWidget {
  const CarbonComposerSendKey({
    super.key,
    this.buttonKey,
    required this.semanticLabel,
    required this.onPressed,
    this.busy = false,
    this.primary = true,
    this.label,
    this.reserveLabel = 'Stop',
  });

  /// Key of the [CarbonButton] itself, for callers whose own [key] sits on a
  /// wrapper.
  final Key? buttonKey;

  final String semanticLabel;

  /// Null disables the key. A busy key stays live (non-null) so it keeps its
  /// fill; `busy` swallows the press.
  final VoidCallback? onPressed;

  final bool busy;

  /// False draws the key as a tertiary button, for a screen whose primary is
  /// elsewhere.
  final bool primary;

  /// Text beside the icon; null renders icon-only.
  final String? label;

  /// Label of the stop key this one trades places with; only read when [label]
  /// is set.
  final String reserveLabel;

  @override
  Widget build(BuildContext context) {
    final label = this.label;
    final kind = primary
        ? CarbonButtonKind.primary
        : CarbonButtonKind.tertiary;
    return _DismissTapGuard(
      onPressed: onPressed,
      builder: (context, press) => label == null
          ? CarbonButton.iconOnly(
              key: buttonKey,
              kind: kind,
              icon: const CarbonIcon(CarbonIcons.send),
              semanticLabel: semanticLabel,
              busy: busy,
              onPressed: press,
            )
          : _reservingWidthOf(
              CarbonButton(
                key: buttonKey,
                label: label,
                kind: kind,
                icon: const CarbonIcon(CarbonIcons.send),
                semanticLabel: semanticLabel,
                busy: busy,
                maxLines: 1,
                onPressed: press,
              ),
              label: reserveLabel,
              stop: true,
            ),
    );
  }
}

/// The danger counterpart of [CarbonComposerSendKey], for a run that can be
/// cancelled. Icon-only unless [label] is set.
class CarbonComposerStopKey extends StatelessWidget {
  const CarbonComposerStopKey({
    super.key,
    this.buttonKey,
    required this.semanticLabel,
    required this.onPressed,
    this.label,
    this.reserveLabel = 'Start',
  });

  /// Key of the [CarbonButton] itself, for callers whose own [key] sits on a
  /// wrapper.
  final Key? buttonKey;

  final String semanticLabel;
  final VoidCallback? onPressed;

  /// Text beside the icon; null renders icon-only.
  final String? label;

  /// Label of the send key this one trades places with; only read when [label]
  /// is set.
  final String reserveLabel;

  @override
  Widget build(BuildContext context) {
    final label = this.label;
    return _DismissTapGuard(
      onPressed: onPressed,
      builder: (context, press) => label == null
          ? CarbonButton.iconOnly(
              key: buttonKey,
              kind: CarbonButtonKind.danger,
              icon: const CarbonIcon(CarbonIcons.stopFilled),
              semanticLabel: semanticLabel,
              onPressed: press,
            )
          : _reservingWidthOf(
              CarbonButton(
                key: buttonKey,
                label: label,
                kind: CarbonButtonKind.danger,
                icon: const CarbonIcon(CarbonIcons.stopFilled),
                semanticLabel: semanticLabel,
                maxLines: 1,
                onPressed: press,
              ),
              label: reserveLabel,
              stop: false,
            ),
    );
  }
}

/// A popup closes on the press of a tap outside it and passes the tap on, so
/// the tap that only meant to dismiss a picker would otherwise also send or
/// stop, with whatever the user was about to change unchanged. The press is
/// swallowed when the popup itself says it dismissed that pointer; asked of the
/// popup rather than inferred from the route, because the app shell holds the
/// route's pop for its own back handling.
class _DismissTapGuard extends StatefulWidget {
  const _DismissTapGuard({required this.onPressed, required this.builder});

  final VoidCallback? onPressed;

  /// Receives the guarded press, null when [onPressed] is.
  final Widget Function(BuildContext context, VoidCallback? press) builder;

  @override
  State<_DismissTapGuard> createState() => _DismissTapGuardState();
}

class _DismissTapGuardState extends State<_DismissTapGuard> {
  /// The pointer now pressing the key, if any.
  int? _pointer;

  /// Cleared after the release has been delivered: the tap that reads it fires
  /// later in the same dispatch.
  void _forgetPress() => scheduleMicrotask(() => _pointer = null);

  void _pressed() {
    final pointer = _pointer;
    _pointer = null;
    if (pointer != null && CarbonAnchoredPopup.dismissedByPointer(pointer)) {
      return;
    }
    widget.onPressed!();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (event) => _pointer = event.pointer,
      onPointerUp: (_) => _forgetPress(),
      onPointerCancel: (_) => _forgetPress(),
      child: widget.builder(
        context,
        widget.onPressed == null ? null : _pressed,
      ),
    );
  }
}

/// Lays a labelled key over an invisible, inert copy of the other one
/// ([stop] picks which, [label] what it reads), so the slot is as wide as the
/// wider of the pair at whatever font and scale is in use, and the key keeps
/// one width when a start begins and again when it passes the cancel boundary.
Widget _reservingWidthOf(
  CarbonButton button, {
  required String label,
  required bool stop,
}) => Stack(
  alignment: AlignmentDirectional.centerEnd,
  children: [
    Visibility(
      visible: false,
      maintainSize: true,
      maintainAnimation: true,
      maintainState: true,
      child: CarbonButton(
        label: label,
        kind: stop ? CarbonButtonKind.danger : CarbonButtonKind.primary,
        icon: CarbonIcon(stop ? CarbonIcons.stopFilled : CarbonIcons.send),
        maxLines: 1,
      ),
    ),
    button,
  ],
);
