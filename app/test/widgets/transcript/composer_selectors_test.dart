import 'dart:ui' show CheckedState;

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/composer_selectors.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_guard.dart';

const _caps = AgentCapabilities(
  sessionId: 's1',
  models: [
    AgentCapabilityModel(
      id: 'gpt-5.2',
      name: 'GPT-5.2',
      efforts: ['low', 'high'],
    ),
    AgentCapabilityModel(id: 'gpt-5.2-mini', name: 'GPT-5.2 Mini'),
  ],
  modes: [
    AgentCapabilityMode(id: ':workspace', name: ':workspace'),
    AgentCapabilityMode(id: ':readonly', name: ':readonly'),
  ],
  currentModelId: 'gpt-5.2',
  currentEffortId: 'high',
  currentModeId: ':workspace',
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  CarbonDensity density = CarbonDensity.compact,
  double width = 600,
}) => tester.pumpWidget(
  MaterialApp(
    theme: ThemeData.dark(),
    home: AbCarbonScope(
      density: density,
      child: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  ),
);

void main() {
  group('compact density', () {
    testWidgets('renders MODEL, EFFORT and MODE ghost menu triggers', (
      tester,
    ) async {
      await _pump(
        tester,
        ComposerSelectors(capabilities: _caps, onSetConfig: (_, _) {}),
      );
      expect(find.byType(CarbonMenuButton), findsNWidgets(3));
      // Mode/effort ids are stripped of their leading ":" and title-cased.
      expect(find.text('GPT-5.2'), findsOneWidget);
      expect(find.text('High'), findsOneWidget);
      expect(find.text('Workspace'), findsOneWidget);
      expect(find.byType(ComposerSettingsMenuButton), findsNothing);
      expect(abWidgetsInScope(tester), isEmpty);
    });

    testWidgets('renders nothing when capabilities are empty', (tester) async {
      await _pump(
        tester,
        ComposerSelectors(
          capabilities: const AgentCapabilities(sessionId: 's1'),
          onSetConfig: (_, _) {},
        ),
      );
      expect(find.byType(CarbonMenuButton), findsNothing);
    });

    testWidgets('renders nothing without capabilities', (tester) async {
      await _pump(tester, ComposerSelectors(onSetConfig: (_, _) {}));
      expect(find.byType(CarbonMenuButton), findsNothing);
    });

    testWidgets('shows a loading placeholder until capabilities are ready', (
      tester,
    ) async {
      await _pump(
        tester,
        ComposerSelectors(
          capabilities: const AgentCapabilities(sessionId: 's1', ready: false),
          onSetConfig: (_, _) {},
        ),
      );
      expect(find.byType(CarbonInlineLoading), findsOneWidget);
      expect(find.text('loading models…'), findsOneWidget);
      expect(find.byType(CarbonMenuButton), findsNothing);
    });

    testWidgets('hides EFFORT when the current model has no efforts', (
      tester,
    ) async {
      const caps = AgentCapabilities(
        sessionId: 's1',
        models: [AgentCapabilityModel(id: 'm1', name: 'Plain')],
        currentModelId: 'm1',
      );
      await _pump(
        tester,
        ComposerSelectors(capabilities: caps, onSetConfig: (_, _) {}),
      );
      expect(find.byType(CarbonMenuButton), findsOneWidget);
      expect(find.text('Plain'), findsOneWidget);
      expect(find.text('Effort'), findsNothing);
    });

    testWidgets('the menu ticks the current value', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        ComposerSelectors(capabilities: _caps, onSetConfig: (_, _) {}),
      );
      await tester.tap(find.text('GPT-5.2'));
      await tester.pumpAndSettle();

      // The open menu is later in the tree than its trigger.
      expect(
        tester.getSemantics(find.text('GPT-5.2').last).flagsCollection.isChecked,
        CheckedState.isTrue,
      );
      expect(
        tester
            .getSemantics(find.text('GPT-5.2 Mini'))
            .flagsCollection
            .isChecked,
        CheckedState.isFalse,
      );
      handle.dispose();
    });

    testWidgets('picking a menu entry fires onSetConfig with the id', (
      tester,
    ) async {
      String? gotKey;
      String? gotValue;
      await _pump(
        tester,
        ComposerSelectors(
          capabilities: _caps,
          onSetConfig: (k, v) {
            gotKey = k;
            gotValue = v;
          },
        ),
      );
      await tester.tap(find.text('GPT-5.2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('GPT-5.2 Mini'));
      await tester.pumpAndSettle();
      expect(gotKey, 'model');
      expect(gotValue, 'gpt-5.2-mini');
    });

    testWidgets(
      'title-cases hyphenated mode ids and strips the colon prefix for '
      'display, but sends the raw id to onSetConfig',
      (tester) async {
        String? gotKey;
        String? gotValue;
        const caps = AgentCapabilities(
          sessionId: 's1',
          modes: [
            AgentCapabilityMode(
              id: ':danger-full-access',
              name: ':danger-full-access',
            ),
            AgentCapabilityMode(id: ':readonly', name: ':readonly'),
          ],
        );
        await _pump(
          tester,
          ComposerSelectors(
            capabilities: caps,
            onSetConfig: (k, v) {
              gotKey = k;
              gotValue = v;
            },
          ),
        );
        await tester.tap(find.text('Mode'));
        await tester.pumpAndSettle();
        expect(find.text('Danger Full Access'), findsOneWidget);
        await tester.tap(find.text('Danger Full Access'));
        await tester.pumpAndSettle();
        expect(gotKey, 'mode');
        expect(gotValue, ':danger-full-access');
      },
    );
  });

  group('touch density', () {
    Future<void> pumpTouch(
      WidgetTester tester,
      AgentCapabilities caps, {
      double width = 320,
      void Function(String, String)? onSetConfig,
    }) => _pump(
      tester,
      ComposerSelectors(
        capabilities: caps,
        onSetConfig: onSetConfig ?? (_, _) {},
      ),
      density: CarbonDensity.touch,
      width: width,
    );

    testWidgets('renders one combined "model · effort" trigger', (
      tester,
    ) async {
      await pumpTouch(tester, _caps);
      expect(find.byType(CarbonMenuButton), findsOneWidget);
      expect(find.byType(ComposerSettingsMenuButton), findsOneWidget);
      // ':workspace' is the first mode, so it counts as the default.
      expect(find.text('GPT-5.2 · High'), findsOneWidget);
      expect(abWidgetsInScope(tester), isEmpty);
    });

    testWidgets('appends the mode when it is not the default', (tester) async {
      await pumpTouch(
        tester,
        const AgentCapabilities(
          sessionId: 's1',
          models: [
            AgentCapabilityModel(id: 'm', name: 'GPT-5.2', efforts: ['high']),
          ],
          modes: [
            AgentCapabilityMode(id: ':workspace', name: ':workspace'),
            AgentCapabilityMode(id: ':read-only', name: ':read-only'),
          ],
          currentModelId: 'm',
          currentEffortId: 'high',
          currentModeId: ':read-only',
        ),
      );
      expect(find.text('GPT-5.2 · High · Read Only'), findsOneWidget);
    });

    testWidgets('is at least the touch target high', (tester) async {
      await pumpTouch(tester, _caps);
      expect(
        tester.getSize(find.byType(CarbonMenuButton)).height,
        greaterThanOrEqualTo(44),
      );
    });

    testWidgets('ellipsizes instead of overflowing a 320px composer', (
      tester,
    ) async {
      await pumpTouch(
        tester,
        const AgentCapabilities(
          sessionId: 's1',
          models: [
            AgentCapabilityModel(
              id: 'm',
              name: 'An extraordinarily long model display name',
              provider: 'some-provider',
              efforts: ['extra-high-reasoning'],
            ),
          ],
          modes: [
            AgentCapabilityMode(id: 'a', name: 'default'),
            AgentCapabilityMode(id: 'b', name: 'danger-full-access'),
          ],
          currentModelId: 'm',
          currentEffortId: 'extra-high-reasoning',
          currentModeId: 'b',
        ),
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(CarbonMenuButton)).width,
        lessThanOrEqualTo(320),
      );
    });

    testWidgets('omits the submenus the capabilities do not offer', (
      tester,
    ) async {
      await pumpTouch(
        tester,
        const AgentCapabilities(
          sessionId: 's1',
          models: [AgentCapabilityModel(id: 'm1', name: 'Plain')],
          currentModelId: 'm1',
        ),
      );
      await tester.tap(find.byType(CarbonMenuButton));
      await tester.pumpAndSettle();
      expect(find.text('Model'), findsOneWidget);
      expect(find.text('Effort'), findsNothing);
      expect(find.text('Mode'), findsNothing);
    });

    testWidgets('Model, Effort and Mode submenus fire onSetConfig', (
      tester,
    ) async {
      final calls = <(String, String)>[];
      await pumpTouch(tester, _caps, onSetConfig: (k, v) => calls.add((k, v)));

      await tester.tap(find.byType(CarbonMenuButton));
      await tester.pumpAndSettle();
      expect(find.text('Model'), findsOneWidget);
      expect(find.text('Effort'), findsOneWidget);
      expect(find.text('Mode'), findsOneWidget);

      await tester.tap(find.text('Mode'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Readonly'));
      await tester.pumpAndSettle();
      expect(calls, [('mode', ':readonly')]);

      await tester.tap(find.byType(CarbonMenuButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Effort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Low'));
      await tester.pumpAndSettle();
      expect(calls.last, ('effort', 'low'));
    });

    testWidgets('a submenu ticks the current value', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpTouch(tester, _caps);
      await tester.tap(find.byType(CarbonMenuButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mode'));
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.text('Workspace').last).flagsCollection.isChecked,
        CheckedState.isTrue,
      );
      expect(
        tester.getSemantics(find.text('Readonly')).flagsCollection.isChecked,
        CheckedState.isFalse,
      );
      handle.dispose();
    });
  });
}
