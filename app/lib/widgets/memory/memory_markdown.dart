import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:markdown_widget/markdown_widget.dart';

import '../../design/app_toast.dart';
import '../../util/detached.dart';
import '../../util/external_url.dart';
import '../markdown_document_config.dart';
import '../markdown_heading_configs.dart';

/// A memory's body as markdown, on the file viewer's Carbon config.
///
/// Not selectable by itself: the pane wraps the whole record in one
/// `SelectionArea`, so a drag can run from the title through the body. Single
/// newlines stay line breaks because agents write memories as plain text.
///
/// Headings are held under the pane's title: a `#` in a memory marks a section
/// of the note, never something louder than the note's own name.
class MemoryMarkdown extends StatelessWidget {
  const MemoryMarkdown({super.key, required this.data, this.compact = false});

  final String data;

  /// An earlier version's body: helper size in `textSecondary`, with headings
  /// no larger than that entry's heading-role title, so a list of old versions
  /// stays quieter than the current one above it.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final type = theme.typography;
    void onLinkTap(String url) => detached(
      'Memory',
      'open link failed',
      () => openMemoryLink(context, url),
    );
    final base = buildMarkdownDocumentConfig(context, onLinkTap: onLinkTap);

    TextStyle heading(TextStyle role, Color color) => markdownMergingStyle(
      role.copyWith(color: color, fontWeight: FontWeight.w600),
    );

    // An image is a chip that opens through [openMemoryLink], never a fetch:
    // loading it on view would let an agent's text reach any server unasked.
    final image = markdownImageConfig(onOpen: onLinkTap, fetchRemote: false);
    final List<WidgetConfig> overrides;
    if (compact) {
      final text = markdownMergingStyle(
        type.helper.copyWith(color: c.textSecondary),
      );
      final head = heading(type.helper, c.textSecondary);
      overrides = [
        PConfig(textStyle: text),
        LinkConfig(
          style: text.copyWith(
            color: c.linkPrimary,
            decoration: TextDecoration.underline,
            decorationColor: c.linkPrimary,
          ),
          onTap: onLinkTap,
        ),
        H1ConfigNoRule(style: head),
        H2ConfigNoRule(style: head),
        H3ConfigNoRule(style: head),
        H4Config(style: head),
        H5Config(style: head),
        H6Config(style: head),
        image,
      ];
    } else {
      // The chat transcript's scale rather than the file viewer's, whose H1 is
      // the title role the pane's own title is set in.
      overrides = [
        H1ConfigNoRule(style: heading(type.headingLarge, c.textPrimary)),
        H2ConfigNoRule(style: heading(type.heading, c.textPrimary)),
        H3ConfigNoRule(style: heading(type.heading, c.textPrimary)),
        image,
      ];
    }
    final config = base.copy(configs: overrides);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: compact ? CarbonSpacing.spacing03 : CarbonSpacing.spacing05,
      children: markdownPlainTextDocumentGenerator.buildWidgets(
        data,
        config: config,
      ),
    );
  }
}

/// Opens a link tapped in a memory.
///
/// Memory text is written by an agent, so a link takes the terminal's
/// untrusted-link path (web schemes only, confirmed when it looks deceptive).
/// The scheme is checked here first so a refusal names this screen rather than
/// the terminal.
///
/// Never completes with an error, like [openTerminalHyperlink].
Future<void> openMemoryLink(BuildContext context, String url) async {
  if (openableTerminalHyperlink(url) == null) {
    if (context.mounted) {
      showAppToast(
        context,
        'Only http and https links open from a memory.',
        kind: ToastKind.error,
      );
    }
    return;
  }
  await openTerminalHyperlink(context, url);
}
