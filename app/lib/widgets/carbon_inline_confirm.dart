import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Asks a question in place, for a surface that is already a modal and so must
/// not open another one. On a page, use `showCarbonConfirm`.
///
/// The host swaps this in for the control that asked and, once it is gone,
/// returns focus to that control. It opens focused on Cancel, unless [child]
/// holds an autofocused field; Escape cancels without closing the modal around
/// it.
class CarbonInlineConfirm extends StatefulWidget {
  const CarbonInlineConfirm({
    super.key,
    required this.title,
    required this.body,
    required this.confirmLabel,
    required this.onConfirm,
    required this.onCancel,
    this.cancelLabel = 'Cancel',
    this.danger = false,
    this.busy = false,
    this.error,
    this.child,
    this.focusCancel = true,
  });

  /// The action, as a heading: "Turn off Memory".
  final String title;
  final String body;

  /// Repeats the verb in [title].
  final String confirmLabel;

  /// Null while the answer is not ready, such as an unfinished typed word.
  final VoidCallback? onConfirm;
  final VoidCallback onCancel;
  final String cancelLabel;
  final bool danger;

  /// The confirmed action is running: neither button nor Escape responds.
  final bool busy;

  /// Why the confirmed action failed. The question stays open to retry.
  final String? error;

  /// Extra input, between the body and the buttons.
  final Widget? child;
  final bool focusCancel;

  @override
  State<CarbonInlineConfirm> createState() => _CarbonInlineConfirmState();
}

class _CarbonInlineConfirmState extends State<CarbonInlineConfirm> {
  final _cancelNode = FocusNode(debugLabel: 'inline confirm cancel');

  @override
  void initState() {
    super.initState();
    if (!widget.focusCancel) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _cancelNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _cancelNode.dispose();
    super.dispose();
  }

  void _cancel() {
    if (!widget.busy) widget.onCancel();
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _cancel},
      child: Semantics(
        container: true,
        liveRegion: true,
        label: widget.title,
        explicitChildNodes: true,
        child: SizedBox(
          width: double.infinity,
          child: CarbonLayerSurface(
            border: true,
            padding: const EdgeInsets.all(CarbonSpacing.spacing05),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              spacing: CarbonSpacing.spacing03,
              children: [
                Text(
                  widget.title,
                  style: t.typography.heading.copyWith(
                    color: t.colors.textPrimary,
                  ),
                ),
                Text(
                  widget.body,
                  style: t.typography.body.copyWith(
                    color: t.colors.textSecondary,
                  ),
                ),
                ?widget.child,
                if (widget.error case final error?)
                  CarbonNotification(
                    kind: CarbonNotificationKind.error,
                    subtitle: error,
                  ),
                Wrap(
                  spacing: CarbonSpacing.spacing03,
                  runSpacing: CarbonSpacing.spacing03,
                  children: [
                    CarbonButton(
                      label: widget.confirmLabel,
                      kind: widget.danger
                          ? CarbonButtonKind.danger
                          : CarbonButtonKind.primary,
                      busy: widget.busy,
                      onPressed: widget.busy ? null : widget.onConfirm,
                    ),
                    CarbonButton(
                      label: widget.cancelLabel,
                      kind: CarbonButtonKind.secondary,
                      focusNode: _cancelNode,
                      onPressed: widget.busy ? null : _cancel,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
