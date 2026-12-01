import 'dart:math' as math;

import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/models/terminal_models.dart';
import 'package:antgrid/providers/client_id.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/terminal_service.dart';
import 'package:antgrid/widgets/terminal_compose_box.dart';
import 'package:antgrid/widgets/terminal_view_wrapper.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart'
    show SharedPreferencesWithCache;

import '../helpers/fake_agent_transport.dart';
import '../helpers/fake_project_session.dart';
import '../helpers/prefs_test_mock.dart';

Future<TerminalService> _makeService(
  void Function(Future<void> Function()) registerTearDown,
) async {
  final transport = FakeAgentTransport();
  final session = await newFakeProjectSession(transport);
  final bundle = session.servicesForCheckout('main');
  registerTearDown(() async {
    await bundle.dispose();
    await session.close();
  });
  return bundle.terminalService;
}

TerminalTab _tab([String id = 'agent-1']) => TerminalTab(
  terminalId: id,
  name: id,
  sessionState: TerminalSessionState.running,
  type: 'agent',
  cols: 80,
  rows: 24,
  driverClientId: null,
);

Widget _host(
  SharedPreferencesWithCache prefs,
  Widget child, {
  required double height,
}) => ProviderScope(
  overrides: [
    clientIdProvider.overrideWith((ref) async => 'this-install'),
    agentTerminalProvider.overrideWith((ref) => null),
    appSettingsServiceProvider.overrideWith(
      () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
    ),
  ],
  child: MaterialApp(
    theme: ThemeData.dark().copyWith(
      extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
    ),
    home: Scaffold(
      body: SizedBox(width: 400, height: height, child: child),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => debugHasPhysicalKeyboardOverride = false);
  tearDown(() => debugHasPhysicalKeyboardOverride = null);

  // Literal budgets for the pane left under the 45px quick-actions bar. Touch
  // density's box is 16px of chrome around 22px lines and never shorter than
  // 60, so below about 75px the inset shrinks to nothing and the budget holds
  // at 2: one line and two lines make the same 60px box.
  const budgets = <(double, int)>[
    (700.0, 10),
    (320.0, 10),
    (180.0, 4),
    (140.0, 2),
    (120.0, 2),
    (105.0, 2),
  ];
  for (final (height, expected) in budgets) {
    testWidgets(
      'the prompt box line budget fits a $height pane without overflowing it',
      (tester) async {
        useInMemoryPrefs(const {});
        final prefs = await openAppSettingsPrefs();
        final service = await _makeService(addTearDown);
        final tab = _tab();
        tab.ghostty.attachExternalTransport(writeBytes: (_) => true);

        await tester.pumpWidget(
          _host(
            prefs,
            TerminalViewWrapper(
              tab: tab,
              terminalService: service,
              readImage: () async => null,
            ),
            height: height,
          ),
        );
        await tester.pump();
        await tester.tap(
          find.byWidgetPredicate(
            (w) => w is CarbonInteraction && w.label == 'Show keyboard',
          ),
        );
        await tester.pump();
        await tester.enterText(
          find.descendant(
            of: find.byType(TerminalComposeBox),
            matching: find.byType(TextField),
          ),
          List.generate(14, (i) => 'line $i').join('\n'),
        );
        await tester.pump();

        final box = find.byType(TerminalComposeBox);
        final pane = find
            .ancestor(of: box, matching: find.byType(LayoutBuilder))
            .first;
        final paneSize = tester.getSize(pane);
        final field = tester.widget<TextField>(
          find.descendant(of: box, matching: find.byType(TextField)),
        );

        expect(field.maxLines, expected);
        expect(
          tester.getRect(box).bottom,
          lessThanOrEqualTo(tester.getRect(pane).bottom + 0.01),
          reason: 'the box stays inside the pane it was budgeted for',
        );
        expect(
          tester.getSize(box).height,
          lessThanOrEqualTo(
            math.max(paneSize.height, TerminalComposeBox.minHeight) + 0.01,
          ),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
