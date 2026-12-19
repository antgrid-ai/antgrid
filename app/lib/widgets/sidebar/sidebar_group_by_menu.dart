import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../providers/lead.dart' show machineLeadSupportProvider;
import '../../services/app_settings_service.dart';
import '../../util/detached.dart';

/// The grouping control in the sessions header: how the session list is
/// arranged, remembered across launches. One glyph for either choice, so the
/// header does not change width when the grouping does; the menu shows which.
class SidebarGroupByMenu extends ConsumerWidget {
  const SidebarGroupByMenu({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pref = ref.watch(sidebarGroupByProvider);
    final container = ref.container;
    final leadCapable = ref
        .watch(machineLeadSupportProvider)
        .values
        .any((v) => v);
    final showLeadSessions = ref.watch(showLeadSessionsProvider);
    final label = pref == SidebarGroupBy.date ? 'by date' : 'by project';
    return CarbonOverflowMenu(
      icon: const CarbonIcon(CarbonIcons.listBulleted),
      // The size of the refresh beside it and of the rows' session menus.
      size: CarbonButtonSize.extraSmall,
      semanticLabel: 'Group sessions, $label',
      menuLabel: 'Group sessions by',
      entries: [
        // No visible heading: menuLabel names the menu for assistive
        // technology, and Carbon's header row sits off-centre in its band.
        CarbonMenuRadioGroup<SidebarGroupBy>(
          value: pref,
          options: const [
            CarbonOption(value: SidebarGroupBy.date, label: kLeadGroupByDate),
            CarbonOption(value: SidebarGroupBy.project, label: kLeadGroupByProject),
          ],
          onChanged: (value) => detached(
            'SidebarGroupByMenu',
            'set sidebar grouping',
            () => container
                .read(appSettingsServiceProvider.notifier)
                .setSidebarGroupBy(value),
          ),
        ),
        if (leadCapable) ...[
          const CarbonMenuDivider(),
          CarbonMenuCheckItem(
            label: kLeadShowSessions,
            checked: showLeadSessions,
            onChanged: (v) => detached(
              'SidebarGroupByMenu',
              'set show lead sessions',
              () => container
                  .read(appSettingsServiceProvider.notifier)
                  .setShowLeadSessions(v),
            ),
          ),
        ],
      ],
    );
  }
}
