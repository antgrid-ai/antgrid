import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show RpcException;
import 'package:antgrid/connection/supervisor_state.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/providers/agent_setup.dart';
import 'package:antgrid/providers/control_plane.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/supervisor_status.dart';
import 'package:antgrid/services/control_plane_client.dart';
import 'package:antgrid/widgets/agent_setup.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/fake_agent_transport.dart';

const _codex = AgentDescriptor(
  tool: 'codex',
  label: 'Codex',
  chatCapable: true,
  installUrl: 'https://developers.openai.com/codex/cli/',
);

Widget _host(Widget child, List<Override> overrides) => ProviderScope(
  overrides: [
    agentSetupCatalogProvider.overrideWithValue([_codex]),
    ...overrides,
  ],
  child: MaterialApp(
    theme: buildAbTheme(),
    home: Scaffold(body: AbCarbonScope(child: child)),
  ),
);

void main() {
  testWidgets('cleared remote advert can retry again after a failed refresh', (
    tester,
  ) async {
    final transport = FakeAgentTransport();
    final client = ControlPlaneClient(transport: transport);
    addTearDown(transport.dispose);
    addTearDown(client.dispose);
    await tester.pumpWidget(
      _host(const AgentSetupHelp(), [
        agentSetupMachineProvider.overrideWithValue((
          uuid: 'work',
          label: 'Work laptop',
        )),
        controlPlaneClientForProvider('work').overrideWith((_) async => client),
        supervisorStatusProvider(
          'work',
        ).overrideWith((_) => Stream.value(const Connected())),
      ]),
    );
    await tester.pumpAndSettle();
    transport.emit('agent:tools', {
      'tools': [
        {'tool': 'codex', 'label': 'Codex'},
      ],
    });
    await tester.pumpAndSettle();
    expect(find.text('Codex detected on Work laptop.'), findsOneWidget);

    client.clearAdvert();
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);

    final failedRefresh = Completer<Map<String, dynamic>>();
    transport.requestHandler = (_, _) => failedRefresh.future;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(find.text('Checking…'), findsOneWidget);
    expect(transport.requests, hasLength(1));
    failedRefresh.completeError(RpcException('E_TIMEOUT', 'timed out'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);

    transport.requestHandler = (_, _) => {
      'frames': [
        {
          'type': 'agent:tools',
          'tools': [
            {'tool': 'codex', 'label': 'Codex'},
          ],
        },
      ],
    };
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(transport.requests, hasLength(2));
    expect(find.text('Codex detected on Work laptop.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'setup opens installation guidance and hides advanced troubleshooting',
    (tester) async {
      await tester.pumpWidget(
        _host(const AgentSetupHelp(), [
          localDetectedToolsProvider.overrideWith((_) async => {}),
        ]),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('refresh its environment'), findsNothing);
      await tester.tap(find.text('Set up a coding agent'));
      await tester.pumpAndSettle();
      expect(find.byType(AgentSetupDialog), findsOneWidget);
      expect(find.text('Codex installation guide'), findsOneWidget);
      expect(find.textContaining('finish signing in'), findsOneWidget);
      // The setup dialog must not recursively offer another setup dialog.
      expect(
        find.widgetWithText(CarbonButton, 'Set up a coding agent').hitTestable(),
        findsNothing,
      );
    },
  );

  testWidgets(
    'guide uses the advertised URL and identifies the install machine',
    (tester) async {
      String? opened;
      await tester.pumpWidget(
        _host(
          AgentSetupDialog(
            machine: (uuid: 'work', label: 'Work laptop'),
            openUrl: (_, url) async {
              opened = url;
            },
          ),
          [
            agentSetupMachineProvider.overrideWithValue((
              uuid: 'work',
              label: 'Work laptop',
            )),
            agentSetupToolsProvider.overrideWithValue(const AsyncData({})),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Install one agent on Work laptop'),
        findsOneWidget,
      );
      await tester.tap(find.text('Codex installation guide'));
      await tester.pump();
      expect(opened, _codex.installUrl);
    },
  );

  testWidgets('retry remains focused while scanning and announces success', (
    tester,
  ) async {
    final scan = Completer<Map<String, String?>>();
    var attempts = 0;
    await tester.pumpWidget(
      _host(const AgentSetupHelp(), [
        localDetectedToolsProvider.overrideWith((_) {
          attempts++;
          return attempts == 1 ? Future.value({}) : scan.future;
        }),
      ]),
    );
    await tester.pumpAndSettle();
    final focus = Focus.of(tester.element(find.text('Check again')));
    focus.requestFocus();
    await tester.pump();
    await tester.tap(find.text('Check again'));
    await tester.pump();
    expect(find.text('Checking…'), findsOneWidget);
    expect(focus.hasFocus, isTrue);
    scan.complete({'codex': 'Codex'});
    await tester.pumpAndSettle();
    expect(find.text('Codex detected on this computer.'), findsOneWidget);
    expect(
      tester
          .widget<Semantics>(
            find
                .ancestor(
                  of: find.text('Codex detected on this computer.'),
                  matching: find.byType(Semantics),
                )
                .first,
          )
          .properties
          .liveRegion,
      isTrue,
    );
  });

  testWidgets(
    'choosing another computer leaves no stale local project selected',
    (tester) async {
      await tester.pumpWidget(
        _host(const AgentSetupHelp(), [
          localDetectedToolsProvider.overrideWith((_) async => {}),
          pickerSourcesProvider.overrideWithValue(const [
            PickerSource(
              id: 'local',
              label: 'Local',
              isLocal: true,
              projects: [],
            ),
            PickerSource(
              id: 'machine:work',
              label: 'Work laptop',
              isLocal: false,
              projects: [],
              machineUuid: 'work',
            ),
          ]),
          remoteDetectedToolsProvider(
            'work',
          ).overrideWithValue(const AsyncData({'codex': 'Codex'})),
        ]),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AgentSetupHelp)),
      );
      container
          .read(selectedTargetProjectProvider.notifier)
          .set(
            const PickerProject(
              id: 'local-project',
              name: 'Local project',
              detail: '',
              isLocal: true,
            ),
          );
      await tester.tap(find.text('Use another computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Work laptop'));
      await tester.pump();
      expect(container.read(selectedSourceIdProvider), 'machine:work');
      expect(container.read(selectedTargetProjectProvider), isNull);
    },
  );

  testWidgets('has no Ab widget, the setup dialog included', (tester) async {
    await tester.pumpWidget(
      _host(const AgentSetupHelp(), [
        localDetectedToolsProvider.overrideWith((_) async => {}),
      ]),
    );
    await tester.pumpAndSettle();
    expect(
      abWidgetsInScope(tester, scope: find.byType(AbCarbonScope).first),
      isEmpty,
    );
    await tester.tap(find.text('Set up a coding agent'));
    await tester.pumpAndSettle();
    expect(
      abWidgetsInScope(tester, scope: find.byType(AgentSetupDialog)),
      isEmpty,
    );
  });

  testWidgets(
    'a phone looking at a remote machine offers no install guides',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await tester.pumpWidget(
          _host(const AgentSetupHelp(showComputerChoice: false), [
            agentSetupMachineProvider.overrideWithValue((
              uuid: 'work',
              label: 'Work laptop',
            )),
            agentSetupToolsProvider.overrideWithValue(const AsyncData({})),
          ]),
        );
        await tester.pump();
        expect(
          find.text(
            'No coding agent found on Work laptop. Install one on that '
            'computer, then check again.',
          ),
          findsOneWidget,
        );
        expect(find.text('Set up a coding agent'), findsNothing);
        expect(find.text('Check again'), findsOneWidget);
        await tester.tap(find.text('Already installed?'));
        await tester.pump();
        expect(find.textContaining('Make sure Work laptop is awake'), findsOneWidget);
        expect(find.text('Open support'), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('its ghost actions line up with the text under them', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const AgentSetupHelp(showComputerChoice: false), [
        agentSetupMachineProvider.overrideWithValue((
          uuid: 'work',
          label: 'Work laptop',
        )),
        agentSetupToolsProvider.overrideWithValue(const AsyncData({})),
      ]),
    );
    await tester.pump();
    await tester.tap(find.text('Already installed?'));
    await tester.pump();
    expect(
      tester.getTopLeft(find.text('Already installed?')).dx,
      tester.getTopLeft(find.textContaining('Make sure Work laptop')).dx,
    );
  });

  testWidgets('the troubleshoot toggle is a neutral ghost with a down/up chevron', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const AgentSetupHelp(showComputerChoice: false), [
        agentSetupMachineProvider.overrideWithValue((
          uuid: 'work',
          label: 'Work laptop',
        )),
        agentSetupToolsProvider.overrideWithValue(const AsyncData({})),
      ]),
    );
    await tester.pump();
    CarbonButton toggle() => tester.widget<CarbonButton>(
      find.byWidgetPredicate(
        (w) => w is CarbonButton && w.label == 'Already installed?',
      ),
    );
    expect(toggle().kind, CarbonButtonKind.ghost);
    expect(toggle().neutral, isTrue);
    expect(toggle().expanded, isFalse);
    expect((toggle().icon! as CarbonIcon).icon, CarbonIcons.chevronDown);
    await tester.tap(find.text('Already installed?'));
    await tester.pump();
    expect(toggle().expanded, isTrue);
    expect((toggle().icon! as CarbonIcon).icon, CarbonIcons.chevronUp);
  });
}
