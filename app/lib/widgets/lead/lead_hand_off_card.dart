import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../util/external_url.dart';
import 'lead_task_card_row.dart' show leadByline;

/// The lead's note that a branch is ready to go out as one pull request.
class LeadHandOffCard extends ConsumerStatefulWidget {
  const LeadHandOffCard({
    super.key,
    required this.landing,
    required this.state,
    this.openUrl = openExternalUrl,
  });

  final LeadLandingModel landing;
  final LeadStateModel state;

  /// Replaceable so a test can see which address would open.
  final Future<void> Function(BuildContext context, String url) openUrl;

  @override
  ConsumerState<LeadHandOffCard> createState() => _LeadHandOffCardState();
}

class _LeadHandOffCardState extends ConsumerState<LeadHandOffCard> {
  bool _busy = false;

  Future<void> _create() async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _busy = true);
    await actions.createPr(widget.landing.id);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final landing = widget.landing;
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final remote = landing.remote;
    final prUrl = landing.publish?.prUrl;
    final published = landing.state == LeadLandingState.published;
    final publishing =
        landing.state == LeadLandingState.publishing || (_busy && !published);
    final failed = landing.publish?.failedAt != null && !publishing;

    final Widget footer;
    if (published) {
      footer = _published(context, prUrl);
    } else if (publishing) {
      footer = const CarbonInlineLoading(
        status: CarbonInlineLoadingStatus.active,
        description: kLeadOpeningPr,
      );
    } else {
      final button = CarbonButton(
        label: kLeadCreatePr,
        kind: CarbonButtonKind.primary,
        onPressed: remote == null ? null : () => unawaited(_create()),
      );
      footer = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (remote == null)
            Text(
              leadHandOffNoRemote(landing.branch),
              style: t.typography.helper.copyWith(color: c.textHelper),
            )
          else
            Text(
              leadHandOffHelper(landing.branch, remote, landing.from),
              style: t.typography.helper.copyWith(color: c.textHelper),
            ),
          if (failed) ...[
            const SizedBox(height: CarbonSpacing.spacing02),
            Text(
              kLeadHandOffRetry,
              style: t.typography.body.copyWith(color: c.supportError),
            ),
          ],
          const SizedBox(height: CarbonSpacing.spacing04),
          if (t.isTouch)
            SizedBox(width: double.infinity, child: button)
          else
            Align(alignment: Alignment.centerRight, child: button),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          leadByline(landing.readyAt),
          style: t.typography.label.copyWith(color: c.linkVisited),
        ),
        const SizedBox(height: CarbonSpacing.spacing03),
        DecoratedBox(
          decoration: BoxDecoration(
            color: c.layer01,
            border: Border.all(color: c.borderSubtle01),
          ),
          child: Padding(
            padding: const EdgeInsets.all(CarbonSpacing.spacing04),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  kLeadHandOffTitle,
                  style: t.typography.heading.copyWith(color: c.textPrimary),
                ),
                const SizedBox(height: CarbonSpacing.spacing02),
                Text(
                  leadHandOffSummary(landing.landedCount, landing.branch),
                  style: t.typography.body.copyWith(color: c.textPrimary),
                ),
                Text(
                  leadHandOffFrom(landing.from),
                  style: t.typography.body.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: CarbonSpacing.spacing03),
                footer,
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _published(BuildContext context, String? prUrl) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final uri = prUrl == null ? null : Uri.tryParse(prUrl);
    final openable = uri != null && uri.scheme == 'https';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          kLeadPrOpened,
          style: t.typography.body.copyWith(color: c.supportSuccess),
        ),
        if (openable) ...[
          Text(
            uri.host,
            style: t.typography.code.copyWith(color: c.textSecondary),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: CarbonLink(
              label: kLeadOpenPr,
              button: true,
              onPressed: () => unawaited(widget.openUrl(context, prUrl!)),
            ),
          ),
        ],
      ],
    );
  }
}
