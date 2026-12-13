import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../design/ab_carbon.dart';
import 'carbon_code_style.dart';

/// Marks the confirmation's body so a test can walk the route it was pushed on.
const terminalHyperlinkConfirmBodyKey = ValueKey<String>(
  'terminal-hyperlink-confirm-body',
);

/// Asks whether to open [target], showing where it actually goes.
///
/// OSC 8 lets a link's visible text disagree with its destination, so the text
/// a user taps is not evidence of anything: `https://github.com@evil.example/`
/// reads as GitHub and resolves to `evil.example`. This is what names the real
/// host wherever nothing else did — a pointer gets `TerminalHyperlinkPreview`
/// instead, and a finger gets no readout at all. Nor is a browser a backstop:
/// an activation may never reach one, because a verified App Link opens its own
/// app.
///
/// Returns false when dismissed, so a stray tap outside the modal cancels.
///
/// Callers sit under no common Carbon scope (chat, Preview and the terminal
/// differ), so the route's content opens its own.
Future<bool> showTerminalHyperlinkSheet(
  BuildContext context,
  Uri target,
) async {
  final confirmed = await showCarbonModal<bool>(
    context,
    presentation: const CarbonModalPresentation.centered(),
    builder: (_) =>
        AbCarbonScope(child: _TerminalHyperlinkConfirm(target: target)),
  );
  return confirmed ?? false;
}

class _TerminalHyperlinkConfirm extends StatelessWidget {
  const _TerminalHyperlinkConfirm({required this.target});

  final Uri target;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final code = CarbonCodeStyle.of(context).text;
    void answer(bool value) => Navigator.of(context).pop(value);
    return CarbonModal.confirmation(
      title: 'Open link',
      body: Column(
        key: terminalHyperlinkConfirmBodyKey,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // The host leads, on its own line: it is the whole of what an
          // impostor URL misrepresents, and burying it inside the full
          // string is how a userinfo prefix goes unread.
          Text(
            target.host,
            style: code.copyWith(
              color: t.colors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          Text(
            target.toString(),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: code.copyWith(color: t.colors.textSecondary),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          Text(
            "You didn't type this link. Check where it goes before you open it.",
            style: t.typography.helper.copyWith(color: t.colors.textHelper),
          ),
        ],
      ),
      secondary: CarbonModalAction(
        label: 'Cancel',
        onPressed: () => answer(false),
      ),
      primary: CarbonModalAction(label: 'Open', onPressed: () => answer(true)),
    );
  }
}
