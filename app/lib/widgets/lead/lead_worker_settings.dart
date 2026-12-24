import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../screens/leads_screen.dart' show kLeadMaxConcurrency;
import '../../util/detached.dart';

/// The workers' permission mode, how many agents run at once, and how long a
/// finished task waits before it is marked done by itself. Shown where
/// those choices bite: on a draft before the first task starts, then at the
/// top of the Tasks tab. Each shows the value the bridge echoed, with no optimistic
/// state, and nothing for a closed Lead.
class LeadWorkerSettings extends ConsumerWidget {
  const LeadWorkerSettings({super.key, this.preferAbove = false});

  /// Opens the menus above their triggers, for a row that sits low on screen.
  final bool preferAbove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final run = ref.watch(focusedLeadStateProvider.select((s) => s?.lead));
    final mode = run?.workerMode;
    if (run == null || run.status == LeadRunStatus.closed || mode == null) {
      return const SizedBox.shrink();
    }
    final modeLabel = leadWorkerModeTrigger(leadWorkerModeLabel(mode));
    final countLabel = leadAtOnce(run.concurrency);
    final cleanup = run.cleanupAfter;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        CarbonMenuButton(
          key: const ValueKey('lead-worker-mode'),
          label: modeLabel,
          kind: CarbonButtonKind.ghost,
          neutral: true,
          maxLines: 1,
          preferAbove: preferAbove,
          semanticLabel: kLeadWorkerModeField,
          entries: [
            CarbonMenuRadioGroup<String>(
              value: mode.wire,
              options: [
                for (final m in LeadWorkerMode.values)
                  CarbonOption(
                    value: m.wire,
                    label: leadWorkerModeLabel(m),
                    description: leadWorkerModeHelp(m),
                  ),
              ],
              onChanged: (wire) {
                final picked = LeadWorkerMode.fromWire(wire);
                if (picked == null || picked == mode) return;
                final actions = LeadActions.of(context, ref);
                detached(
                  'LeadWorkerSettings',
                  'set worker mode failed',
                  () => actions.setWorkerMode(picked),
                );
              },
            ),
          ],
        ),
        CarbonMenuButton(
          key: const ValueKey('lead-concurrency'),
          label: countLabel,
          kind: CarbonButtonKind.ghost,
          neutral: true,
          maxLines: 1,
          preferAbove: preferAbove,
          semanticLabel: kLeadConcurrencyField,
          triggerSemanticLabel: '$kLeadConcurrencyField: ${run.concurrency}',
          entries: [
            CarbonMenuRadioGroup<String>(
              value: '${run.concurrency}',
              options: [
                for (var n = 1; n <= kLeadMaxConcurrency; n++)
                  CarbonOption(value: '$n', label: leadAtOnce(n)),
              ],
              onChanged: (value) {
                final n = int.tryParse(value);
                if (n == null || n == run.concurrency) return;
                final actions = LeadActions.of(context, ref);
                detached(
                  'LeadWorkerSettings',
                  'set concurrency failed',
                  () => actions.setConcurrency(n),
                );
              },
            ),
          ],
        ),
        if (cleanup != null)
          CarbonMenuButton(
            key: const ValueKey('lead-cleanup-after'),
            label: leadCleanupTrigger(cleanup),
            kind: CarbonButtonKind.ghost,
            neutral: true,
            maxLines: 1,
            preferAbove: preferAbove,
            semanticLabel: kLeadCleanupField,
            entries: [
              // The enum, not int?: a null radio value means nothing selected,
              // which would leave "Never" unchecked.
              CarbonMenuRadioGroup<LeadCleanupAfter>(
                value: cleanup,
                options: [
                  for (final a in run.cleanupOptions)
                    CarbonOption(value: a, label: leadCleanupOption(a)),
                ],
                onChanged: (picked) {
                  if (picked == cleanup) return;
                  final actions = LeadActions.of(context, ref);
                  detached(
                    'LeadWorkerSettings',
                    'set cleanup period failed',
                    () => actions.setCleanupAfter(picked),
                  );
                },
              ),
            ],
          ),
      ],
    );
  }
}
