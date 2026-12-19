import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../lead/lead_strings.dart';
import '../../models/lead_state.dart';
import '../../util/external_url.dart';

/// Where a to-do or task came from in the user's tracker: the issue's own
/// label, the address it points at, and a link that opens it.
///
/// The address is painted in full because the link opens through the
/// terminal-hyperlink path as a disclosed address, which is only honest when
/// the user could read exactly what will open. The path refuses anything but
/// http and https.
class LeadIssueLink extends StatelessWidget {
  const LeadIssueLink({
    super.key,
    required this.link,
    this.showTag = true,
    this.open = openExternalUrl,
  });

  final LeadTodoLink link;

  /// The "from tracker" tag, left off where the heading already says it.
  final bool showTag;

  /// Replaceable so a test can see which address would open.
  final Future<void> Function(BuildContext context, String url) open;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: CarbonSpacing.spacing03,
          runSpacing: CarbonSpacing.spacing02,
          children: [
            if (showTag)
              const CarbonTag(
                label: kLeadFromTracker,
                size: CarbonTagSize.small,
                color: CarbonTagColor.gray,
              ),
            Text(
              leadTodoLinkText(link),
              style: t.typography.body.copyWith(color: c.textSecondary),
            ),
            CarbonLink(
              label: kLeadOpenIssue,
              semanticLabel: kLeadOpenIssueAria,
              size: CarbonLinkSize.small,
              onPressed: () => unawaited(
                openTerminalHyperlink(
                  context,
                  link.url,
                  disclosed: true,
                  open: open,
                ),
              ),
            ),
          ],
        ),
        // Wraps instead of cutting: a clipped host would hide the part that
        // says where the link really goes.
        Text(
          link.url,
          style: t.typography.code.copyWith(color: c.textHelper),
        ),
      ],
    );
  }
}
