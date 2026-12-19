// The project row's own menu: New session, Open lead and Reveal in folder, each
// offered only where it can work.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/project/project_status.dart';
import 'package:antgrid/providers/lead.dart' show machineLeadSupportProvider;
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/widgets/sidebar/project_group_row.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

ProjectView _view(ProjectMember m) => ProjectView(
  group: ProjectGroup(key: 'name:antgrid', name: 'antgrid', members: [m]),
  members: [m],
  machines: const [],
  hasSessionsAnywhere: false,
  sessions: const [],
  liveCount: 0,
  needsYouCount: 0,
);

const _local = ProjectMember(
  machineId: kLocalMachineKey,
  entryId: 'p1',
  projectId: 'p1',
  name: 'antgrid',
);
const _remote = ProjectMember(
  machineId: 'mac',
  entryId: 'mac.p1',
  projectId: 'p1',
  name: 'antgrid',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestStoreOverrides stores;

  setUp(() async {
    useInMemoryPrefs();
    stores = await buildTestStoreOverrides();
  });

  tearDown(() async {
    await stores.close();
  });

  Future<void> open(
    WidgetTester tester,
    ProjectMember m, {
    required bool leadCapable,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...stores.overrides,
          machineLeadSupportProvider.overrideWithValue({
            m.machineId: leadCapable,
          }),
          projectStatusProvider(
            m.entryId,
          ).overrideWith((_) => Stream.value(const ProjectStatus.empty())),
        ],
        child: MaterialApp(
          home: AbCarbonScope(
            child: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(width: 300, child: ProjectGroupRow(view: _view(m))),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is CarbonOverflowMenu &&
            w.semanticLabel == 'Project actions for antgrid',
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('project row menu lists New session, Open orchestrator, Reveal in folder',
      (tester) async {
    await open(tester, _local, leadCapable: true);
    expect(find.text(kLeadProjectMenuNewSession), findsOneWidget);
    expect(find.text(kLeadProjectMenuOpenLead), findsOneWidget);
    expect(find.text(kLeadProjectMenuReveal), findsOneWidget);
  });

  testWidgets('Open orchestrator is absent for a machine without orchestrator support', (
    tester,
  ) async {
    await open(tester, _local, leadCapable: false);
    expect(find.text(kLeadProjectMenuNewSession), findsOneWidget);
    expect(find.text(kLeadProjectMenuOpenLead), findsNothing);
  });

  testWidgets('Reveal in folder is absent for a remote-only project', (
    tester,
  ) async {
    await open(tester, _remote, leadCapable: true);
    expect(find.text(kLeadProjectMenuOpenLead), findsOneWidget);
    expect(find.text(kLeadProjectMenuReveal), findsNothing);
  });
}
