import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../design/ab_carbon.dart';
import 'composer/carbon_composer_frame.dart';
import 'composer/carbon_prompt_parts.dart';

/// The prompt box a touch terminal types into instead of the PTY.
///
/// The soft keyboard's Return goes straight to the PTY and an agent CLI's own
/// input line is a sliver on a phone, so a prompt longer than a line cannot be
/// seen while it is written. This box wears the chat composer's surface —
/// focus-coloured frame, `❯` prompt, the shared send key — shows the whole
/// draft, grows with it, and types it into the terminal only on Send.
///
/// Floated, never laid out: making room for it would resize the terminal's grid
/// on every open and close, and the agent redraws its whole screen on each.
/// The draft is owned by the caller so closing the box keeps it.
class TerminalComposeBox extends StatefulWidget {
  const TerminalComposeBox({
    super.key,
    required this.draft,
    required this.focusNode,
    required this.onSend,
    required this.onDirectInput,
    this.maxLines = 10,
  });

  final TextEditingController draft;
  final FocusNode focusNode;

  /// Types [text] into the terminal and presses Enter after it.
  final void Function(String text) onSend;

  /// Closes the box and raises the raw soft keyboard onto the terminal. Only
  /// reachable while the draft is empty.
  final VoidCallback onDirectInput;

  /// Lines the field grows to before it scrolls; the host lowers it when the
  /// pane is short (the keyboard is up) so the box never runs off the top.
  final int maxLines;

  /// What one line of the draft costs on a touch device (the Carbon touch body
  /// line), for the host's line budget. The compact density's line is shorter,
  /// so a budget from this value never hands the field more lines than fit.
  static double get lineHeight => AbCarbonScope.touchBodyLine;

  /// Vertical space the box takes besides the row's content: the padding above
  /// and below it. The row is as tall as its text lines or the touch key
  /// height, whichever is greater, so the box is never shorter than
  /// [minHeight]. The frame's border is painted over the content and costs no
  /// layout.
  static const double chromeHeight = CarbonSpacing.spacing03 * 2;

  /// The shortest the box can be: one touch-height key row plus [chromeHeight].
  static const double minHeight = AbCarbonScope.touchTarget + chromeHeight;

  @override
  State<TerminalComposeBox> createState() => _TerminalComposeBoxState();
}

class _TerminalComposeBoxState extends State<TerminalComposeBox> {
  late bool _focused = widget.focusNode.hasFocus;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(TerminalComposeBox old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode.removeListener(_onFocusChanged);
      widget.focusNode.addListener(_onFocusChanged);
      _focused = widget.focusNode.hasFocus;
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChanged);
    super.dispose();
  }

  void _onFocusChanged() {
    if (widget.focusNode.hasFocus == _focused) return;
    setState(() => _focused = widget.focusNode.hasFocus);
  }

  @override
  Widget build(BuildContext context) {
    const gap = SizedBox(width: CarbonSpacing.spacing03);
    return CarbonComposerFrame(
      focusNode: widget.focusNode,
      child: Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing03),
        child: Row(
          // Keys pinned to the bottom edge: the box is anchored at the pane's
          // bottom and grows upward, so neither key moves as the draft grows.
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: CarbonTextInput(
                bare: true,
                variant: CarbonTextInputVariant.multiline,
                controller: widget.draft,
                focusNode: widget.focusNode,
                semanticLabel: 'Prompt',
                placeholder: 'Type a prompt',
                minLines: widget.maxLines < 3 ? widget.maxLines : 3,
                maxLines: widget.maxLines,
                prefix: CarbonPromptMarker(focused: _focused, enabled: true),
              ),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: widget.draft,
              builder: (context, value, _) {
                final empty = value.text.isEmpty;
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    gap,
                    // Typing into the box commits to Send, so the way around
                    // it is only offered while the draft is empty.
                    if (empty) ...[
                      // Labelled because a bare keyboard glyph beside Send
                      // reads as "show the keyboard", which the box already
                      // does; the key sends typing to the terminal instead.
                      CarbonButton(
                        label: 'Terminal',
                        kind: CarbonButtonKind.ghost,
                        icon: const CarbonIcon(CarbonIcons.keyboard),
                        semanticLabel: 'Type directly in terminal',
                        maxLines: 1,
                        onPressed: widget.onDirectInput,
                      ),
                      gap,
                    ],
                    CarbonComposerSendKey(
                      semanticLabel: 'Send',
                      onPressed: empty ? null : () => widget.onSend(value.text),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
