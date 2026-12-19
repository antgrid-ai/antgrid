import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../util/detached.dart';

/// What a new Lead's chat shows before its first message: the Lead starts
/// without a prompt and waits, so the chat says what to do with it.
class LeadReadyCard extends ConsumerWidget {
  const LeadReadyCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);

    Widget suggestion(String text) => CarbonButton(
      label: text,
      kind: CarbonButtonKind.tertiary,
      size: CarbonButtonSize.small,
      onPressed: () {
        final actions = LeadActions.of(context, ref);
        detached('LeadReadyCard', 'say failed', () => actions.say(text));
      },
    );

    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            kLeadReadyHeading,
            style: t.typography.heading.copyWith(color: t.colors.textPrimary),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          Text(
            kLeadReadyBody,
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
          ),
          const SizedBox(height: CarbonSpacing.spacing05),
          Wrap(
            spacing: CarbonSpacing.spacing03,
            runSpacing: CarbonSpacing.spacing03,
            children: [
              suggestion(kLeadSuggestionLeft),
              suggestion(kLeadSuggestionIssues),
            ],
          ),
        ],
      ),
    );
  }
}
