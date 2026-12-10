import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/app_settings_service.dart';
import '../../util/detached.dart';

/// The "By date" control in the sessions header: how the session list is
/// arranged, remembered across launches.
class SidebarGroupByMenu extends ConsumerWidget {
  const SidebarGroupByMenu({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pref = ref.watch(sidebarGroupByProvider);
    final container = ref.container;
    final label = pref == SidebarGroupBy.date ? 'By date' : 'By project';
    return CarbonMenuButton(
      kind: CarbonButtonKind.ghost,
      neutral: true,
      size: CarbonButtonSize.extraSmall,
      label: label,
      triggerSemanticLabel: 'Group sessions: $label',
      entries: [
        CarbonMenuRadioGroup<SidebarGroupBy>(
          label: 'Group sessions by',
          value: pref,
          options: const [
            CarbonOption(
              value: SidebarGroupBy.date,
              label: 'Date',
              description: 'What you worked on most recently',
            ),
            CarbonOption(
              value: SidebarGroupBy.project,
              label: 'Project',
              description: 'Every session under its project',
            ),
          ],
          onChanged: (value) => detached(
            'SidebarGroupByMenu',
            'set sidebar grouping',
            () => container
                .read(appSettingsServiceProvider.notifier)
                .setSidebarGroupBy(value),
          ),
        ),
      ],
    );
  }
}
