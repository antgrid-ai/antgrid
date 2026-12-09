// A merged project row removes its LOCAL copy through a Carbon overflow menu
// and danger modal. What these tests hold: removal needs a confirmation, a
// confirmed removal runs exactly once, the trigger is disabled while teardown
// is in flight, and a copy in use is not offered for removal at all.
import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/demo/demo_identity.dart'
    show kDemoBaseName, kDemoDisplayName, kDemoProjectId;
import 'package:antgrid/widgets/drawer_entry_row.dart'
    show DrawerRemoveButton, DrawerSampleTag;
import 'package:antgrid/models/ab_project.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/project/project_status.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/projects.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/widgets/sidebar/project_group_row.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

const _projectId = 'beta-local';
const _projectName = 'Beta local';

AbProject _project() => AbProject(
  projectId: _projectId,
  folder: '/tmp/$_projectId',
  displayName: _projectName,
  hostDeviceUuid: _projectId,
  hostMachineName: '',
  lastOpenedAt: DateTime(2026, 1, 1),
);

const _sampleMember = ProjectMember(
  machineId: kLocalMachineKey,
  entryId: kDemoProjectId,
  projectId: kDemoProjectId,
  name: kDemoDisplayName,
);

const _remoteMember = ProjectMember(
  machineId: 'machine-2',
  entryId: 'machine-2.remote',
  projectId: 'remote',
  name: _projectName,
);

/// The local copy plus a remote twin that has sessions.
ProjectView _mergedView() => const ProjectView(
  group: ProjectGroup(
    key: 'name:beta local',
    name: _projectName,
    members: [
      ProjectMember(
        machineId: kLocalMachineKey,
        entryId: _projectId,
        projectId: _projectId,
        name: _projectName,
      ),
      _remoteMember,
    ],
  ),
  members: [
    ProjectMember(
      machineId: kLocalMachineKey,
      entryId: _projectId,
      projectId: _projectId,
      name: _projectName,
    ),
    _remoteMember,
  ],
  machines: [],
  hasSessionsAnywhere: true,
  sessions: [],
  liveCount: 0,
  needsYouCount: 0,
);

ProjectView _view() => const ProjectView(
  group: ProjectGroup(
    key: 'name:beta local',
    name: _projectName,
    members: [
      ProjectMember(
        machineId: kLocalMachineKey,
        entryId: _projectId,
        projectId: _projectId,
        name: _projectName,
      ),
    ],
  ),
  members: [
    ProjectMember(
      machineId: kLocalMachineKey,
      entryId: _projectId,
      projectId: _projectId,
      name: _projectName,
    ),
  ],
  machines: [],
  hasSessionsAnywhere: false,
  sessions: [],
  liveCount: 0,
  needsYouCount: 0,
);

/// Records calls and holds the teardown open until [gate] completes, so the
/// busy window can be observed.
class _SpyProjects extends ProjectsNotifier {
  static final removed = <String>[];
  static Completer<void>? gate;

  @override
  List<AbProject> build() => [_project()];

  @override
  Future<void> remove(String id) async {
    removed.add(id);
    await gate?.future;
  }
}

Finder _actions() => find.byWidgetPredicate(
  (w) =>
      w is CarbonOverflowMenu &&
      w.semanticLabel == 'Actions for $_projectName',
  description: 'overflow menu "Actions for $_projectName"',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestStoreOverrides stores;

  setUp(() async {
    useInMemoryPrefs();
    stores = await buildTestStoreOverrides();
    _SpyProjects.removed.clear();
    _SpyProjects.gate = null;
  });

  tearDown(() async {
    await stores.close();
  });

  Future<void> pumpRow(
    WidgetTester tester, {
    bool hasSession = false,
    ProjectView? view,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...stores.overrides,
          projectsProvider.overrideWith(_SpyProjects.new),
          projectStatusProvider(
            _projectId,
          ).overrideWith((_) => Stream.value(const ProjectStatus.empty())),
          sessionsForEntryProvider(_projectId).overrideWith(
            (ref) => hasSession
                ? [
                    SessionEntry(
                      id: 's1',
                      name: 'S',
                      createdAt: 1,
                      lastUsedAt: 2,
                      archived: false,
                      running: true,
                    ),
                  ]
                : const [],
          ),
        ],
        child: MaterialApp(
          home: AbCarbonScope(
            child: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 300,
                  child: ProjectGroupRow(view: view ?? _view()),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> openMenuAndChoose(WidgetTester tester, String item) async {
    await tester.tap(_actions());
    await tester.pumpAndSettle();
    await tester.tap(find.text(item));
    await tester.pumpAndSettle();
  }

  testWidgets('Cancel removes nothing', (tester) async {
    await pumpRow(tester);
    await openMenuAndChoose(tester, 'Remove from history');
    expect(find.text('Remove $_projectName?'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(_SpyProjects.removed, isEmpty);
    expect(find.text('Remove $_projectName?'), findsNothing);
    expect(_actions(), findsOneWidget);
  });

  testWidgets('Confirm removes the project exactly once', (tester) async {
    await pumpRow(tester);
    await openMenuAndChoose(tester, 'Remove from history');
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();

    expect(_SpyProjects.removed, [_projectId]);
  });

  testWidgets('the trigger is disabled while teardown is in flight', (
    tester,
  ) async {
    _SpyProjects.gate = Completer<void>();
    await pumpRow(tester);
    await openMenuAndChoose(tester, 'Remove from history');
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();

    expect(
      tester.widget<CarbonOverflowMenu>(_actions()).enabled,
      isFalse,
      reason: 'a second activation would re-enter the confirmed removal',
    );

    _SpyProjects.gate!.complete();
    await tester.pumpAndSettle();
    expect(_SpyProjects.removed, [_projectId]);
  });

  testWidgets('a local copy with a live session is not offered for removal', (
    tester,
  ) async {
    await pumpRow(tester, hasSession: true);
    expect(_actions(), findsNothing);
  });

  testWidgets("removal is offered by the local copy's sessions, not the "
      "merged project's", (tester) async {
    await pumpRow(tester, view: _mergedView());
    expect(find.byType(DrawerRemoveButton), findsOneWidget);
  });

  testWidgets('keyboard focus reveals the actions a pointer would', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await pumpRow(tester);
    expect(_shown(tester, _actions()), isFalse);

    // Tab rather than a direct focus request: the reveal hangs off the focus
    // highlight, which only a traversal or a key press turns on.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(_shown(tester, _actions()), isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a revealed action outlives the hover its own modal ends', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await pumpRow(tester);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.text(_projectName)));
    await tester.pump();
    expect(_shown(tester, _actions()), isTrue);

    await tester.tap(_actions());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from history'));
    await tester.pumpAndSettle();
    await gesture.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(_shown(tester, _actions()), isTrue);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the sample project carries its marker as a tag', (tester) async {
    await pumpRow(
      tester,
      view: const ProjectView(
        group: ProjectGroup(
          key: 'name:sample',
          name: kDemoDisplayName,
          members: [_sampleMember],
        ),
        members: [_sampleMember],
        machines: [],
        hasSessionsAnywhere: false,
        sessions: [],
        liveCount: 0,
        needsYouCount: 0,
      ),
    );
    expect(find.byType(DrawerSampleTag), findsOneWidget);
    expect(find.text(kDemoBaseName), findsOneWidget);
  });
}

/// Whether [glyph] is both built and painted: Carbon keeps a row's hidden
/// actions mounted under `Visibility`, so presence alone proves nothing.
bool _shown(WidgetTester tester, Finder glyph) {
  if (glyph.evaluate().isEmpty) return false;
  final gate = tester
      .element(glyph.first)
      .findAncestorWidgetOfExactType<Visibility>();
  return gate?.visible ?? true;
}
