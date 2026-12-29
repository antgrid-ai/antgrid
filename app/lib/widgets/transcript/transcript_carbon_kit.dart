import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../design/ab_tokens.dart';

/// Height of the line a reply's footer shares with its actions: a small
/// control's, or a line of body text's where large text makes that taller. Both
/// sides centre in it, so they stay level at any text size.
double transcriptFooterLineHeight(BuildContext context) {
  final theme = CarbonTheme.of(context);
  final body = theme.typography.body;
  return math.max(
    theme.smallControlHeight,
    MediaQuery.textScalerOf(context).scale(body.fontSize!) * body.height!,
  );
}

/// Where an expandable [TranscriptDisclosureRow] draws its chevron.
enum TranscriptChevronPlacement {
  /// Before the title, for fold and reasoning rows.
  leading,

  /// After the title and before the status, for tool and subtask rows.
  trailing,
}

/// One-line disclosure row shared by every transcript row kind: tool calls,
/// subtasks, fold rows, reasoning headers and prompt markers.
///
/// Height is the theme's minimum target (32 compact, the touch target under
/// touch density) so a row never changes size between densities mid-list.
/// Only valid inside an `AbCarbonScope`.
class TranscriptDisclosureRow extends StatelessWidget {
  const TranscriptDisclosureRow({
    super.key,
    required this.title,
    this.leading,
    this.trailing = const <Widget>[],
    this.expanded,
    this.onTap,
    this.chevron = TranscriptChevronPlacement.trailing,
    this.semanticLabel,
    this.focusNode,
  });

  /// Flexes and ellipsizes; the caller supplies its text style.
  final Widget title;

  /// Sits in a 16px slot before the title (after a leading chevron).
  final Widget? leading;

  /// Status marks and meta pinned at the end, after a trailing chevron.
  final List<Widget> trailing;

  /// Null means the row is not expandable and draws no chevron.
  final bool? expanded;

  /// Null makes the row inert: no hover, focus or button semantics.
  final VoidCallback? onTap;

  final TranscriptChevronPlacement chevron;

  /// The accessible name; without it the title's own semantics name the row.
  final String? semanticLabel;

  final FocusNode? focusNode;

  /// Side of the leading icon slot and of the chevron.
  static const double iconSlot = 16;

  static const _gap = SizedBox(width: CarbonSpacing.spacing03);

  Widget _slot(Widget child, Color color) => SizedBox.square(
    dimension: iconSlot,
    child: IconTheme(
      data: IconThemeData(color: color, size: iconSlot),
      child: Center(child: child),
    ),
  );

  Widget _chevron(BuildContext context, Color color) => ExcludeSemantics(
    child: _slot(
      // Same glyph and rotation CarbonAccordion uses: expanded points up.
      AnimatedRotation(
        turns: expanded! ? 0.5 : 0,
        duration: CarbonMotion.reduced(context)
            ? Duration.zero
            : const Duration(milliseconds: 110),
        child: const CarbonIcon(CarbonIcons.chevronDown, size: iconSlot),
      ),
      color,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final level = CarbonLayer.of(context);
    final expandable = expanded != null;

    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: CarbonSpacing.spacing03),
      child: Row(
        children: <Widget>[
          if (expandable && chevron == TranscriptChevronPlacement.leading) ...[
            _chevron(context, colors.iconSecondary),
            _gap,
          ],
          if (leading != null) ...[_slot(leading!, colors.iconSecondary), _gap],
          Expanded(child: title),
          if (expandable && chevron == TranscriptChevronPlacement.trailing) ...[
            _gap,
            _chevron(context, colors.iconSecondary),
          ],
          for (final t in trailing) ...[_gap, t],
        ],
      ),
    );

    final box = SizedBox(
      height: theme.minTarget,
      child: Align(alignment: AlignmentDirectional.centerStart, child: content),
    );

    if (onTap == null) {
      return Semantics(
        label: semanticLabel,
        container: semanticLabel != null,
        child: box,
      );
    }
    return CarbonInteraction(
      onPressed: onTap,
      focusNode: focusNode,
      expanded: expanded,
      label: semanticLabel,
      excludeChildSemantics: semanticLabel != null,
      builder: (context, state, _) => CarbonFocusRing(
        visible: state.focusVisible,
        child: ColoredBox(
          color: state.pressed
              ? theme.layerActive(level)
              : state.hovered
              ? theme.layerHover(level)
              : const Color(0x00000000),
          child: box,
        ),
      ),
    );
  }
}

/// Per-item status glyph for tool calls, subtasks and fold errors: a spinner
/// while running, otherwise Carbon's label-less icon indicator. The status
/// word is the tooltip and the accessible name. [status] values outside the
/// four below draw nothing.
class TranscriptStatusIcon extends StatelessWidget {
  const TranscriptStatusIcon(this.status, {super.key});

  final String status;

  /// The indicator kind for [status], or null when nothing is drawn. Running
  /// is a spinner, not an indicator, and also answers null.
  static CarbonIconIndicatorKind? kindOf(String status) => switch (status) {
    'error' => CarbonIconIndicatorKind.failed,
    'cancelled' => CarbonIconIndicatorKind.incomplete,
    'completed' => CarbonIconIndicatorKind.succeeded,
    _ => null,
  };

  static String? wordOf(String status) => switch (status) {
    'running' => 'Running',
    'error' => 'Failed',
    'cancelled' => 'Cancelled',
    'completed' => 'Done',
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final word = wordOf(status);
    if (word == null) return const SizedBox.shrink();
    if (status == 'running') {
      return CarbonTooltip(
        message: word,
        child: Semantics(
          label: word,
          image: true,
          excludeSemantics: true,
          child: const CarbonSpinner(size: TranscriptDisclosureRow.iconSlot),
        ),
      );
    }
    return SizedBox.square(
      dimension: TranscriptDisclosureRow.iconSlot,
      child: FittedBox(
        child: CarbonIconIndicator(
          kind: kindOf(status)!,
          label: word,
          compact: true,
        ),
      ),
    );
  }
}

/// Plan-entry status glyph: completed, in progress or not started.
class TranscriptPlanStatusIcon extends StatelessWidget {
  const TranscriptPlanStatusIcon(this.status, {super.key});

  final String status;

  static CarbonIconIndicatorKind kindOf(String status) => switch (status) {
    'completed' => CarbonIconIndicatorKind.succeeded,
    'running' => CarbonIconIndicatorKind.inProgress,
    _ => CarbonIconIndicatorKind.notStarted,
  };

  static String wordOf(String status) => switch (status) {
    'completed' => 'Done',
    'running' => 'In progress',
    _ => 'Not started',
  };

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: TranscriptDisclosureRow.iconSlot,
    child: FittedBox(
      child: CarbonIconIndicator(
        kind: kindOf(status),
        label: wordOf(status),
        compact: true,
      ),
    ),
  );
}

/// A layer-coloured block for the user prompt and open tool-call bodies. Takes
/// the current [CarbonLayer]'s fill and puts its children one layer up, so a
/// band inside a band still steps.
class TranscriptBand extends StatelessWidget {
  const TranscriptBand({
    super.key,
    this.padding = const EdgeInsets.symmetric(
      horizontal: CarbonSpacing.spacing04,
      vertical: CarbonSpacing.spacing03,
    ),
    required this.child,
  });

  final EdgeInsetsGeometry padding;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final level = CarbonLayer.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(color: theme.layer(level)),
      child: Padding(
        padding: padding,
        child: CarbonLayer(level: (level + 1).clamp(1, 3), child: child),
      ),
    );
  }
}

/// Reveals secondary chrome while the pointer is over the subtree or focus is
/// inside it. The builder keeps the revealed content's size reserved (wrap it in
/// a `Visibility` with `maintainSize`) so the list never jumps.
class TranscriptHoverReveal extends StatefulWidget {
  const TranscriptHoverReveal({super.key, required this.builder});

  final Widget Function(BuildContext context, bool revealed) builder;

  @override
  State<TranscriptHoverReveal> createState() => _TranscriptHoverRevealState();
}

class _TranscriptHoverRevealState extends State<TranscriptHoverReveal> {
  bool _hovered = false;

  // Read live in build: a focused descendant that is disposed drops primary
  // focus without notifying its ancestors, so a cached flag would hold the
  // chrome revealed.
  final FocusNode _focus = FocusNode(
    canRequestFocus: false,
    skipTraversal: true,
    debugLabel: 'TranscriptHoverReveal',
  );

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _setHover(bool value) {
    if (_hovered != value) setState(() => _hovered = value);
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => _setHover(true),
    onExit: (_) => _setHover(false),
    child: Focus(
      focusNode: _focus,
      onFocusChange: (_) => setState(() {}),
      child: widget.builder(context, _hovered || _focus.hasFocus),
    ),
  );
}

/// Code role in primary text: commands, paths, tool arguments.
TextStyle transcriptDataStyle(BuildContext context) {
  final theme = CarbonTheme.of(context);
  return theme.typography.code.copyWith(color: theme.colors.textPrimary);
}

/// Helper role in helper-text colour: fold rows, waiting markers, meta.
TextStyle transcriptHelperStyle(BuildContext context) {
  final theme = CarbonTheme.of(context);
  return theme.typography.helper.copyWith(color: theme.colors.textHelper);
}

/// Body role in primary text: row titles that are prose rather than data.
TextStyle transcriptTitleStyle(BuildContext context) {
  final theme = CarbonTheme.of(context);
  return theme.typography.body.copyWith(color: theme.colors.textPrimary);
}

/// Reading text for assistant prose and the user's prompt: Apple body on
/// touch, Carbon body-02 on desktop, both on the shared 24 line.
TextStyle transcriptProseStyle(BuildContext context) {
  final theme = CarbonTheme.of(context);
  final size = theme.isTouch
      ? AbTokens.appleBody
      : AbTokens.transcriptDesktopProse;
  return theme.typography.body.copyWith(
    color: theme.colors.textPrimary,
    fontSize: size,
    height: AbTokens.transcriptProseLine / size,
    letterSpacing: 0,
  );
}
