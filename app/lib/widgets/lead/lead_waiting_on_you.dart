import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_open_cards.dart';
import '../../models/lead_state.dart';

/// "Waiting on you · n": every card the user has not answered, grouped by
/// task with one line on what it holds up, pinned at the top of the Lead view.
/// A tap on a row asks the chat to bring that card into view. Draws nothing
/// while no card is open, so a calm project shows no empty section.
class LeadWaitingOnYou extends ConsumerWidget {
  const LeadWaitingOnYou({super.key, required this.state});

  final LeadStateModel state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = leadOpenCards(state);
    final n = leadOpenCardCount(groups);
    if (n == 0) return const SizedBox.shrink();
    final t = CarbonTheme.of(context);
    final c = t.colors;
    // A share of the viewport, so a long list scrolls inside the section
    // rather than pushing the chat away.
    final room =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    return Semantics(
      container: true,
      label: kLeadWaitingOnYouAria,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.layer01,
          border: Border(bottom: BorderSide(color: c.borderSubtle01)),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: room * 0.2),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: CarbonSpacing.spacing04,
                vertical: CarbonSpacing.spacing03,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      leadWaitingOnYouTitle(n),
                      style: t.typography.heading.copyWith(
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                  for (final g in groups) ...[
                    const SizedBox(height: CarbonSpacing.spacing02),
                    Text(
                      leadOpenGroupTitle(g),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.typography.label.copyWith(
                        color: c.textSecondary,
                      ),
                    ),
                    for (final card in g.cards) _Row(card: card),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Row extends ConsumerWidget {
  const _Row({required this.card});

  final LeadOpenCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final prompt = leadOpenCardPrompt(card);
    final holds = leadOpenCardHolds(card);
    return CarbonInteraction(
      // A card of a kind this app does not draw has nothing to reveal.
      onPressed: card.needsYouKind == LeadNeedsYouKind.unknown
          ? null
          : () => ref.read(leadRevealCardProvider.notifier).set(card.key),
      label: '$prompt. $holds',
      builder: (context, interaction, child) => CarbonFocusRing(
        visible: interaction.focusVisible,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: interaction.hovered
                ? t.layerHover(CarbonLayer.of(context))
                : null,
          ),
          child: child,
        ),
      ),
      child: ConstrainedBox(
        // A tap target of the platform's size even for a one-line row.
        constraints: BoxConstraints(minHeight: t.controlHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing02),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                prompt,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.typography.body.copyWith(color: c.textPrimary),
              ),
              Text(
                holds,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.typography.helper.copyWith(color: c.textHelper),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
