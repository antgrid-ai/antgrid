import 'dart:ui' show CheckedState;

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/composer_override.dart';
import 'package:antgrid/widgets/transcript/composer_selectors.dart';
import 'package:antgrid/widgets/transcript/context_meter.dart';
import 'package:antgrid/widgets/transcript/context_meter_menu.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_guard.dart';

const _models = [
  AgentCapabilityModel(
    id: 'gpt-5.2',
    name: 'GPT-5.2',
    efforts: ['low', 'high'],
  ),
  AgentCapabilityModel(id: 'gpt-5.2-mini', name: 'GPT-5.2 Mini'),
];
const _modes = [
  AgentCapabilityMode(id: ':workspace', name: ':workspace'),
  AgentCapabilityMode(id: ':readonly', name: ':readonly'),
];
const _caps = AgentCapabilities(
  sessionId: 's1',
  models: _models,
  modes: _modes,
  currentModelId: 'gpt-5.2',
  currentEffortId: 'high',
  currentModeId: ':workspace',
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  CarbonDensity density = CarbonDensity.compact,
  double width = 600,
  Alignment alignment = Alignment.topLeft,
}) => tester.pumpWidget(
  MaterialApp(
    theme: ThemeData.dark(),
    home: AbCarbonScope(
      density: density,
      child: Scaffold(
        body: Align(
          alignment: alignment,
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
      expect(find.byType(ComposerSettingsSummary), findsNothing);
      expect(abWidgetsInScope(tester), isEmpty);
    });

    testWidgets('keeps the meter while occupancy is unknown', (tester) async {
      // The desktop meter carries a tooltip explaining the unknown, so unlike
      // the phone summary it shows before a reading arrives.
      await _pump(
        tester,
        ComposerSelectors(
          capabilities: _caps,
          usage: const AgentUsage(
            total: AgentTokenUsage(),
            contextWindow: 200000,
          ),
          onSetConfig: (_, _) {},
        ),
      );
      expect(find.byType(ContextMeter), findsOneWidget);
      expect(find.text('–%'), findsOneWidget);
    });

    testWidgets('labels an Effort trigger with no value as Default effort', (
      tester,
    ) async {
      await _pump(
        tester,
        ComposerSelectors(
          capabilities: const AgentCapabilities(
            sessionId: 's1',
            models: _models,
            currentModelId: 'gpt-5.2',
          ),
          onSetConfig: (_, _) {},
        ),
      );
      expect(
        find.widgetWithText(CarbonMenuButton, 'Default effort'),
        findsOneWidget,
      );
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
    const usage = AgentUsage(
      total: AgentTokenUsage(totalTokens: 92000),
      contextWindow: 200000,
    );
    final summary = find.byKey(const Key('composer-settings-summary'));

    Future<void> pumpTouch(
      WidgetTester tester,
      AgentCapabilities? caps, {
      AgentUsage? usage,
      double width = 320,
      void Function(String, String)? onSetConfig,
    }) => _pump(
      tester,
      ComposerSelectors(
        capabilities: caps,
        usage: usage,
        onSetConfig: onSetConfig ?? (_, _) {},
      ),
      density: CarbonDensity.touch,
      width: width,
    );

    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(summary);
      await tester.pumpAndSettle();
    }

    testWidgets('renders one "model · effort" summary with the context', (
      tester,
    ) async {
      await pumpTouch(tester, _caps, usage: usage);
      expect(find.byType(ComposerSettingsSummary), findsOneWidget);
      expect(find.byType(CarbonMenuButton), findsNothing);
      // ':workspace' is the first mode, so it counts as the default.
      expect(find.text('GPT-5.2 · High'), findsOneWidget);
      expect(find.text('46%'), findsOneWidget);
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

    testWidgets('shows the context alone when the agent offers no setting', (
      tester,
    ) async {
      await pumpTouch(tester, null, usage: usage);
      expect(summary, findsOneWidget);
      expect(find.text('46%'), findsOneWidget);
    });

    testWidgets('renders nothing with neither settings nor context', (
      tester,
    ) async {
      await pumpTouch(tester, null);
      expect(summary, findsNothing);
    });

    testWidgets('leaves out an effort the agent has not reported', (
      tester,
    ) async {
      await pumpTouch(
        tester,
        const AgentCapabilities(
          sessionId: 's1',
          models: [
            AgentCapabilityModel(
              id: 'opus',
              name: 'Opus 5.5',
              efforts: ['low', 'high'],
            ),
          ],
          modes: [
            AgentCapabilityMode(id: 'default', name: 'default'),
            AgentCapabilityMode(id: 'auto', name: 'auto'),
          ],
          currentModelId: 'opus',
          currentModeId: 'auto',
        ),
      );
      expect(find.text('Opus 5.5 · Auto'), findsOneWidget);
      expect(find.textContaining('Effort'), findsNothing);
    });

    testWidgets('falls back to the model default effort', (tester) async {
      await pumpTouch(
        tester,
        const AgentCapabilities(
          sessionId: 's1',
          models: [
            AgentCapabilityModel(
              id: 'opus',
              name: 'Opus 5.5',
              efforts: ['low', 'high'],
              defaultEffort: 'high',
            ),
          ],
          currentModelId: 'opus',
        ),
      );
      expect(find.text('Opus 5.5 · High'), findsOneWidget);
    });

    testWidgets('leaves out a model it cannot name', (tester) async {
      await pumpTouch(
        tester,
        const AgentCapabilities(
          sessionId: 's1',
          models: _models,
          modes: [AgentCapabilityMode(id: 'only', name: 'only')],
          currentModeId: 'only',
        ),
      );
      expect(find.text('Only'), findsOneWidget);
      expect(find.text('Model'), findsNothing);
    });

    testWidgets('reads Settings when no setting has a value and nothing is '
        'measured', (tester) async {
      await pumpTouch(
        tester,
        const AgentCapabilities(sessionId: 's1', models: _models),
      );
      expect(find.text('Settings'), findsOneWidget);
      expect(tester.getSize(summary).height, greaterThanOrEqualTo(44));
    });

    const windowOnly = AgentUsage(
      total: AgentTokenUsage(),
      contextWindow: 200000,
    );

    testWidgets('hides the gauge until occupancy is reported', (tester) async {
      await pumpTouch(tester, _caps, usage: windowOnly);
      expect(find.text('GPT-5.2 · High'), findsOneWidget);
      expect(find.byType(ContextMeter), findsNothing);
      expect(find.text('–%'), findsNothing);
      expect(find.text(' · '), findsNothing);
    });

    testWidgets('hides the gauge on a zero reading', (tester) async {
      await pumpTouch(
        tester,
        _caps,
        usage: const AgentUsage(
          total: AgentTokenUsage(),
          last: AgentTokenUsage(totalTokens: 0),
          contextWindow: 200000,
        ),
      );
      expect(find.byType(ContextMeter), findsNothing);
      expect(find.text('0%'), findsNothing);
    });

    testWidgets('renders nothing with neither settings nor a reading', (
      tester,
    ) async {
      await pumpTouch(tester, null, usage: windowOnly);
      expect(summary, findsNothing);
    });

    testWidgets('shows the gauge once a reading arrives', (tester) async {
      await pumpTouch(tester, _caps, usage: windowOnly);
      expect(find.byType(ContextMeter), findsNothing);
      await pumpTouch(tester, _caps, usage: usage);
      expect(find.text('46%'), findsOneWidget);
    });

    testWidgets('the summary label omits context until a reading arrives', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpTouch(tester, _caps, usage: windowOnly);
      expect(tester.getSemantics(summary).label, isNot(contains('context')));
      // The same node does name the context once measured, so the absence
      // above is the reading's doing and not a label this finder never sees.
      await pumpTouch(tester, _caps, usage: usage);
      expect(tester.getSemantics(summary).label, contains('context 46%'));
      handle.dispose();
    });

    testWidgets('a reading alone stands in for settings with no value', (
      tester,
    ) async {
      await pumpTouch(
        tester,
        const AgentCapabilities(sessionId: 's1', models: _models),
        usage: usage,
      );
      expect(find.text('46%'), findsOneWidget);
      expect(find.text('Settings'), findsNothing);
      expect(find.text(' · '), findsNothing);
    });

    testWidgets('the sheet shows the window without a gauge until occupancy '
        'is reported', (tester) async {
      await pumpTouch(tester, _caps, usage: windowOnly);
      await openSheet(tester);
      expect(find.text('Context'), findsOneWidget);
      expect(find.text('200.0k tokens'), findsOneWidget);
      expect(find.byType(ContextMeter), findsNothing);
    });

    testWidgets('an open sheet gains the gauge when a reading arrives', (
      tester,
    ) async {
      await pumpTouch(tester, _caps, usage: windowOnly);
      await openSheet(tester);
      final sheetMeter = find.descendant(
        of: find.byType(ComposerSettingsSheet),
        matching: find.byType(ContextMeter),
      );
      expect(sheetMeter, findsNothing);
      await pumpTouch(tester, _caps, usage: usage);
      await tester.pumpAndSettle();
      expect(find.text('92.0k of 200.0k tokens'), findsOneWidget);
      // The summary behind the sheet gains a gauge too; only the sheet's own
      // counts here.
      expect(sheetMeter, findsOneWidget);
    });

    testWidgets('is at least the touch target high', (tester) async {
      await pumpTouch(tester, _caps, usage: usage);
      expect(tester.getSize(summary).height, greaterThanOrEqualTo(44));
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
        usage: usage,
      );
      expect(tester.takeException(), isNull);
      expect(tester.getSize(summary).width, lessThanOrEqualTo(320));
      // The gauge is what gets squeezed last: the label gives way first.
      expect(find.text('46%'), findsOneWidget);
    });

    testWidgets('opens a sheet with a labelled row per offered setting', (
      tester,
    ) async {
      await pumpTouch(
        tester,
        const AgentCapabilities(
          sessionId: 's1',
          models: [AgentCapabilityModel(id: 'm1', name: 'Plain')],
          currentModelId: 'm1',
        ),
        usage: usage,
      );
      await openSheet(tester);
      expect(find.text('Session settings'), findsOneWidget);
      expect(find.text('Model'), findsOneWidget);
      expect(find.text('Effort'), findsNothing);
      expect(find.text('Mode'), findsNothing);
      expect(find.text('Context'), findsOneWidget);
      expect(find.text('92.0k of 200.0k tokens'), findsOneWidget);
    });

    testWidgets("the sheet's Model, Effort and Mode rows fire onSetConfig", (
      tester,
    ) async {
      final calls = <(String, String)>[];
      await pumpTouch(tester, _caps, onSetConfig: (k, v) => calls.add((k, v)));
      await openSheet(tester);
      expect(find.byType(CarbonMenuButton), findsNWidgets(3));

      await tester.tap(find.widgetWithText(CarbonMenuButton, 'Workspace'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Readonly'));
      await tester.pumpAndSettle();
      expect(calls, [('mode', ':readonly')]);

      await tester.tap(find.widgetWithText(CarbonMenuButton, 'High'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Low'));
      await tester.pumpAndSettle();
      expect(calls.last, ('effort', 'low'));
    });

    testWidgets('an open sheet follows the applied values', (tester) async {
      await pumpTouch(tester, _caps);
      await openSheet(tester);
      expect(find.widgetWithText(CarbonMenuButton, 'Workspace'), findsOneWidget);

      await pumpTouch(
        tester,
        const AgentCapabilities(
          sessionId: 's1',
          models: _models,
          modes: _modes,
          currentModelId: 'gpt-5.2',
          currentEffortId: 'high',
          currentModeId: ':readonly',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.widgetWithText(CarbonMenuButton, 'Readonly'), findsOneWidget);
    });

    testWidgets("a row's menu ticks the current value", (tester) async {
      final handle = tester.ensureSemantics();
      await pumpTouch(tester, _caps);
      await openSheet(tester);
      await tester.tap(find.widgetWithText(CarbonMenuButton, 'Workspace'));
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

  group('context actions', () {
    const usage = AgentUsage(
      total: AgentTokenUsage(totalTokens: 144000),
      contextWindow: 200000,
    );
    var compacts = 0;
    var fresh = 0;

    List<ComposerContextAction> actions({String? reason}) => [
      ComposerContextAction(
        label: 'Compact context',
        disabledReason: reason,
        onPressed: (_) async {
          compacts++;
          return true;
        },
      ),
      ComposerContextAction(
        label: 'Start fresh…',
        ghost: true,
        onPressed: (_) async {
          fresh++;
          return false;
        },
      ),
    ];

    setUp(() {
      compacts = 0;
      fresh = 0;
    });

    testWidgets('desktop: the meter opens a menu headed by the reading', (
      tester,
    ) async {
      await _pump(
        tester,
        ComposerSelectors(
          usage: usage,
          contextActions: actions(),
          onSetConfig: (_, _) {},
        ),
        alignment: Alignment.bottomLeft,
      );
      expect(find.byType(ContextMeterMenu), findsOneWidget);
      await tester.tap(find.byType(ContextMeterMenu));
      await tester.pumpAndSettle();
      expect(
        find.text('144.0k / 200.0k tokens · 56.0k free'),
        findsOneWidget,
      );
      await tester.tap(find.text('Compact context'));
      await tester.pumpAndSettle();
      expect(compacts, 1);
    });

    testWidgets('desktop: a disabled command carries its reason', (
      tester,
    ) async {
      await _pump(
        tester,
        ComposerSelectors(
          usage: usage,
          contextActions: actions(reason: 'Available once its turn ends'),
          onSetConfig: (_, _) {},
        ),
        alignment: Alignment.bottomLeft,
      );
      await tester.tap(find.byType(ContextMeterMenu));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Compact context'));
      await tester.pumpAndSettle();
      expect(compacts, 0);
      final item = find.text('Start fresh…');
      await tester.tap(item);
      await tester.pumpAndSettle();
      expect(fresh, 1);
    });

    testWidgets('desktop: without commands the meter stays a tooltip', (
      tester,
    ) async {
      await _pump(
        tester,
        ComposerSelectors(usage: usage, onSetConfig: (_, _) {}),
      );
      expect(find.byType(ContextMeterMenu), findsNothing);
      expect(find.byType(ContextMeter), findsOneWidget);
    });

    testWidgets('phone: the sheet lists the commands under the reading', (
      tester,
    ) async {
      await _pump(
        tester,
        ComposerSelectors(
          capabilities: _caps,
          usage: usage,
          contextActions: actions(reason: 'Available once its turn ends'),
          onSetConfig: (_, _) {},
        ),
        density: CarbonDensity.touch,
        width: 320,
      );
      await tester.tap(find.byKey(const Key('composer-settings-summary')));
      await tester.pumpAndSettle();
      final compact = find.widgetWithText(CarbonButton, 'Compact context');
      expect(compact, findsOneWidget);
      expect(tester.widget<CarbonButton>(compact).kind, CarbonButtonKind.tertiary);
      expect(tester.widget<CarbonButton>(compact).onPressed, isNull);
      expect(find.text('Available once its turn ends'), findsOneWidget);
      final startFresh = find.widgetWithText(CarbonButton, 'Start fresh…');
      expect(tester.widget<CarbonButton>(startFresh).kind, CarbonButtonKind.ghost);
      await tester.tap(startFresh);
      await tester.pumpAndSettle();
      expect(fresh, 1);
      // The command declined, so the sheet stays open.
      expect(find.byType(ComposerSettingsSheet), findsOneWidget);
    });

    testWidgets('phone: a command that went ahead closes the sheet', (
      tester,
    ) async {
      await _pump(
        tester,
        ComposerSelectors(
          capabilities: _caps,
          usage: usage,
          contextActions: actions(),
          onSetConfig: (_, _) {},
        ),
        density: CarbonDensity.touch,
        width: 320,
      );
      await tester.tap(find.byKey(const Key('composer-settings-summary')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CarbonButton, 'Compact context'));
      await tester.pumpAndSettle();
      expect(compacts, 1);
      expect(find.byType(ComposerSettingsSheet), findsNothing);
    });
  });
}
