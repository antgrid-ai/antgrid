import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../models/lead_state.dart';
import '../../providers/now_ticker.dart';
import '../../util/external_url.dart';
import 'lead_glyph.dart';
import 'lead_selectable.dart';

/// The state line that heads the page of a finished or closed task.
class LeadStatusHeading extends StatelessWidget {
  const LeadStatusHeading({super.key, required this.glyph, required this.text});

  final Widget glyph;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: CarbonSpacing.spacing01),
          // The text names the state already.
          child: ExcludeSemantics(child: glyph),
        ),
        const SizedBox(width: CarbonSpacing.spacing03),
        Expanded(
          child: Text(
            text,
            style: t.typography.heading.copyWith(color: t.colors.textPrimary),
          ),
        ),
      ],
    );
  }
}

/// The rule between what a task did and what can still be done with it.
class LeadPageRule extends StatelessWidget {
  const LeadPageRule({super.key});

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing05),
      child: SizedBox(
        height: CarbonBorders.hairline,
        width: double.infinity,
        child: ColoredBox(color: t.borderSubtle(CarbonLayer.of(context))),
      ),
    );
  }
}

/// A link to a task's pull request.
class LeadPrLink extends StatelessWidget {
  const LeadPrLink._(this._url);

  final String _url;

  /// Null when [url] is not a web address: the text comes from an agent, and
  /// only a web page is safe to hand to the system.
  static LeadPrLink? forUrl(String? url) {
    final uri = url == null ? null : Uri.tryParse(url);
    final web = uri != null && (uri.scheme == 'https' || uri.scheme == 'http');
    return web ? LeadPrLink._(url!) : null;
  }

  @override
  Widget build(BuildContext context) => CarbonLink(
    label: kLeadOpenPr,
    onPressed: () => unawaited(openExternalUrl(context, _url)),
  );
}

/// A closed task as the done record keeps it. Its agent and copy are gone, so
/// there is nothing here to press but its pull request.
class LeadDoneTaskBody extends ConsumerWidget {
  const LeadDoneTaskBody({super.key, required this.record});

  final LeadDoneRecord record;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final now = ref.watch(nowMinuteProvider).value ?? DateTime.now();
    final body = t.typography.body.copyWith(color: t.colors.textPrimary);
    final quiet = t.typography.body.copyWith(color: t.colors.textSecondary);
    final r = record;
    final summary = r.summary;
    final where = [
      if (r.branches.isNotEmpty)
        Text(leadDoneOnBranch(leadJoinAnd(r.branches)), style: body),
      if (r.mergedInto.isNotEmpty)
        Text(leadMergedInto(r.mergedInto), style: quiet),
      ?LeadPrLink.forUrl(r.pr),
    ];
    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          LeadStatusHeading(
            glyph: LeadClosedGlyph(cancelled: r.cancelled),
            text: leadDoneRecordStatus(r),
          ),
          const SizedBox(height: CarbonSpacing.spacing02),
          Text(
            leadDoneRecordWhen(r, leadDayAt(leadTime(r.closedAt), now)),
            style: quiet,
          ),
          if (summary != null && summary.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            LeadSelectable(child: Text(summary, style: body)),
          ],
          if (where.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              spacing: CarbonSpacing.spacing02,
              children: where,
            ),
          ],
          const LeadPageRule(),
          Text(leadDoneCarryOn(r), style: quiet),
        ],
      ),
    );
  }
}
