import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/custom_instructions.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/memory.dart' show MemoryTarget;
import 'package:antgrid/providers/account_machines.dart';
import 'package:antgrid/providers/custom_instructions.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/lead.dart' show machineLeadSupportProvider;
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/provider_retry.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/screens/leads_screen.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/widgets/lead/custom_instructions_editor.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show RpcException;
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_fonts.dart';
import '../../helpers/prefs_test_mock.dart';
import '../../helpers/toast_host.dart';
import 'button_looks.dart';
import 'lead_row_states.dart';

const _id = 'm2';
const _target = MemoryTarget.machine(machineId: _id);
const _name = 'Studio PC';
const _desktop = Size(1280, 820);
const _phone = Size(390, 844);

enum _Link { up, dialling, down }

final _link = NotifierProvider<ValueController<_Link>, _Link>(
  () => ValueController(_Link.up),
);

/// A machine that keeps one text the way the bridge does.
class _Machine {
  _Machine([this.text = '']);

  String text;
  int version = 0;
  Object? readError;
  Object? saveError;

  /// Holds the next answers back until completed.
  Completer<void>? hold;
  final asked = <Map<String, dynamic>>[];

  String get revision => text.isEmpty ? 'none' : 'r$version';
  int get reads => asked.where((r) => r['op'] == 'get').length;
  List<Map<String, dynamic>> get saves => [
    for (final r in asked)
      if (r['op'] == 'set') r,
  ];

  /// A save from another device.
  void changeTo(String other) {
    text = other;
    version++;
  }

  Future<Map<String, dynamic>> answer(Map<String, dynamic> request) async {
    asked.add(request);
    await hold?.future;
    if (request['op'] == 'get') {
      if (readError case final error?) throw error;
      return {'text': text, 'revision': revision};
    }
    if (saveError case final error?) throw error;
    final saved = request['revision'] == revision || request['text'] == text;
    if (saved) changeTo(request['text'] as String);
    return {'saved': saved, 'text': text, 'revision': revision};
  }
}

Future<void> _mount(
  WidgetTester tester,
  _Machine machine, {
  Size size = _desktop,
  bool demo = false,
  bool supported = true,
  _Link link = _Link.up,
  Widget home = const LeadsScreen(),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final prefs = await openAppSettingsPrefs();
  await tester.pumpWidget(
    ProviderScope(
      retry: noProviderRetry,
      overrides: [
        appSettingsServiceProvider.overrideWith(
          () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
        ),
        demoModeProvider.overrideWith(() => ValueController(demo)),
        accountMachinesProvider.overrideWithValue(const {_id: _name}),
        machineTargetProvider.overrideWithValue(_id),
        machineLeadSupportProvider.overrideWithValue({_id: supported}),
        projectGroupsProvider.overrideWithValue(const []),
        _link.overrideWith(() => ValueController(link)),
        machineConnectedProvider.overrideWith(
          (ref, _) => ref.watch(_link) == _Link.up,
        ),
        machineConnectingProvider.overrideWith(
          (ref, _) => ref.watch(_link) == _Link.dialling,
        ),
        customInstructionsRequestProvider.overrideWith(
          (ref, _) => machine.answer,
        ),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: AbCarbonScope(
          density: size == _phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: home,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

void _setLink(WidgetTester tester, _Link link) => ProviderScope.containerOf(
  tester.element(find.byType(AbCarbonScope).first),
).read(_link.notifier).set(link);

Finder get _row => find.descendant(
  of: find.byType(CustomInstructionsRow),
  matching: find.byType(CarbonInteraction),
);

Finder get _modal => find.byType(CarbonModal);

/// The user's own field, not the read-only saved version beside it.
Finder get _field => find.byWidgetPredicate(
  (w) =>
      w is CarbonTextInput &&
      (w.semanticLabel == kCustomInstructionsField ||
          w.semanticLabel == kCustomInstructionsMine),
);

CarbonTextInput _theirs(WidgetTester tester) => tester.widget<CarbonTextInput>(
  find.byWidgetPredicate(
    (w) => w is CarbonTextInput && w.label == kCustomInstructionsTheirs,
  ),
);

String _written(WidgetTester tester) =>
    tester.widget<CarbonTextInput>(_field).controller!.text;

Finder _button(String label) => find.descendant(
  of: _modal,
  matching: find.byWidgetPredicate(
    (w) => w is CarbonButton && w.label == label,
  ),
);

bool _enabled(WidgetTester tester, String label) =>
    tester.widget<CarbonButton>(_button(label)).onPressed != null;

/// Opens the editor from the row, or straight away with [append].
Future<void> _open(WidgetTester tester, {String? append}) async {
  if (append == null) {
    await tester.tap(_row);
  } else {
    unawaited(
      openCustomInstructions(
        tester.element(find.byType(LeadsScreen)),
        target: _target,
        append: append,
      ),
    );
  }
  await tester.pumpAndSettle();
}

Future<void> _write(WidgetTester tester, String text) async {
  await tester.enterText(
    find.descendant(of: _field, matching: find.byType(EditableText)),
    text,
  );
  await tester.pump();
}

Future<void> _press(WidgetTester tester, String label) async {
  await tester.tap(_button(label));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadCarbonFonts);
  setUp(useInMemoryPrefs);

  group('the row', () {
    testWidgets('shows the first line and opens the editor on a phone', (
      tester,
    ) async {
      final machine = _Machine('Ask before big changes.\nOne PR.');
      await _mount(tester, machine, size: _phone);
      expect(find.text('Ask before big changes.'), findsOneWidget);
      final finger = await tester.startGesture(tester.getCenter(_row));
      await tester.pump(leadHold);
      expectLeadRowFill(tester, _row, (c) => c.layerActive01);
      await finger.up();
      await tester.pumpAndSettle();
      expect(_modal, findsOneWidget);
      expect(tester.getSize(_modal).width, _phone.width);
    });

    testWidgets('opens the editor by mouse, Enter and Space', (tester) async {
      await _mount(tester, _Machine('Ask first.'));
      expectNoLeadRowFill(tester, _row);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(-1, -1));
      await mouse.moveTo(tester.getCenter(_row));
      await tester.pump();
      expectLeadRowFill(tester, _row, (c) => c.layerHover01);
      await mouse.down(tester.getCenter(_row));
      await tester.pump(leadHold);
      expectLeadRowFill(tester, _row, (c) => c.layerActive01);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(_modal, findsOneWidget);
      await mouse.removePointer();

      for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(_modal, findsNothing);
        await leadTabTo(tester, _row);
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
        expect(_modal, findsOneWidget, reason: key.debugName);
      }
    });

    testWidgets('an empty text says what to write', (tester) async {
      await _mount(tester, _Machine());
      expect(find.text(kCustomInstructionsRowEmpty), findsOneWidget);
    });

    testWidgets('shows nothing before the machine has answered', (
      tester,
    ) async {
      final machine = _Machine('Ask first.')..hold = Completer();
      await _mount(tester, machine);
      expect(find.text(kCustomInstructions), findsNothing);
      machine.hold!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Ask first.'), findsOneWidget);
    });

    testWidgets('is absent for a machine that cannot keep any', (tester) async {
      for (final (why, mount) in <(String, Future<void> Function())>[
        (
          'an older bridge',
          () => _mount(
            tester,
            _Machine()..readError = RpcException('E_UNKNOWN_METHOD', 'x'),
          ),
        ),
        ('the sample', () => _mount(tester, _Machine(), demo: true)),
        ('offline', () => _mount(tester, _Machine(), link: _Link.down)),
        ('no orchestrator', () => _mount(tester, _Machine(), supported: false)),
      ]) {
        await tester.pumpWidget(const SizedBox());
        await mount();
        await tester.pumpAndSettle();
        expect(find.byType(LeadsScreen), findsOneWidget, reason: why);
        expect(find.text(kCustomInstructions), findsNothing, reason: why);
      }
    });

    testWidgets('a failed read says so and can be tried again', (tester) async {
      final machine = _Machine('Ask first.')
        ..readError = RpcException('UNREADABLE', 'x');
      await _mount(tester, machine);
      await tester.pumpAndSettle();
      expect(find.text(kCustomInstructionsRowFailed), findsOneWidget);
      expect(find.text(kCustomInstructionsRowEmpty), findsNothing);

      machine
        ..readError = null
        ..hold = Completer();
      await tester.tap(find.text(kLeadTryAgain));
      await tester.pump();
      expect(find.text(kCustomInstructionsReading), findsOneWidget);
      machine.hold!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Ask first.'), findsOneWidget);
    });
  });

  group('the editor', () {
    for (final (form, size) in [('desktop', _desktop), ('phone', _phone)]) {
      testWidgets('saves what is written, on $form', (tester) async {
        final machine = _Machine();
        await _mount(tester, machine, size: size);
        await _open(tester);
        expect(
          find.descendant(of: _modal, matching: find.text(_name)),
          findsOneWidget,
        );
        expect(find.text(kCustomInstructionsIntro), findsOneWidget);
        expect(find.textContaining(kCustomInstructionsExample), findsOneWidget);
        expect(_enabled(tester, 'Save'), isFalse);
        expect(buttonLooks(tester, {'Cancel', 'Save'}), [
          'Cancel: secondary',
          'Save: primary',
        ]);

        await _write(tester, 'Ask first.\n');
        expect(find.textContaining(kCustomInstructionsExample), findsNothing);
        expect(find.text(kCustomInstructionsLimits), findsOneWidget);
        await _press(tester, 'Save');
        expect(machine.saves, [
          {'op': 'set', 'text': 'Ask first.', 'revision': 'none'},
        ]);
        expect(_modal, findsNothing);
        expect(find.text('Ask first.'), findsOneWidget);
        expect(find.text(kCustomInstructionsSaved), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      });
    }

    testWidgets('a cleared text can be saved', (tester) async {
      final machine = _Machine('Ask first.');
      await _mount(tester, machine);
      await _open(tester);
      await _write(tester, '');
      await _press(tester, 'Save');
      expect(machine.text, '');
      expect(find.text(kCustomInstructionsRowEmpty), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    testWidgets('a text over the limit is kept whole and cannot be saved', (
      tester,
    ) async {
      await _mount(tester, _Machine(), size: _phone);
      await _open(tester);
      await _write(tester, 'a' * (kCustomInstructionsMax + 3));
      expect(_written(tester), hasLength(kCustomInstructionsMax + 3));
      expect(find.text('2,003/2,000'), findsOneWidget);
      expect(find.text(customInstructionsOver(3)), findsOneWidget);
      expect(_enabled(tester, 'Save'), isFalse);
      await _write(tester, 'a' * kCustomInstructionsMax);
      expect(find.textContaining('over the limit'), findsNothing);
      expect(_enabled(tester, 'Save'), isTrue);
    });

    testWidgets('reads again, with no field until it has', (tester) async {
      final machine = _Machine('Ask first.');
      await _mount(tester, machine);
      machine
        ..changeTo('Ask twice.')
        ..hold = Completer();
      await tester.tap(_row);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.descendant(
          of: _modal,
          matching: find.text(kCustomInstructionsReading),
        ),
        findsOneWidget,
      );
      expect(_field, findsNothing);
      expect(_enabled(tester, 'Save'), isFalse);
      machine.hold!.complete();
      await tester.pumpAndSettle();
      expect(_written(tester), 'Ask twice.');
    });

    testWidgets('a failed read offers another try and no field', (
      tester,
    ) async {
      final machine = _Machine('Ask first.');
      await _mount(tester, machine);
      machine.readError = RpcException('UNREADABLE', 'raw words');
      await _open(tester);
      expect(find.text(customInstructionsUnreadable(_name)), findsOneWidget);
      expect(_field, findsNothing);
      expect(_button('Save'), findsNothing);
      machine.readError = null;
      await _press(tester, kLeadTryAgain);
      expect(_written(tester), 'Ask first.');
    });

    testWidgets('a machine that drops while editing keeps the text', (
      tester,
    ) async {
      final machine = _Machine('Ask first.');
      await _mount(tester, machine);
      await _open(tester);
      await _write(tester, 'Ask twice.');
      _setLink(tester, _Link.down);
      await tester.pumpAndSettle();
      expect(find.text(customInstructionsOffline(_name)), findsOneWidget);
      expect(_written(tester), 'Ask twice.');
      expect(_enabled(tester, 'Save'), isFalse);

      _setLink(tester, _Link.up);
      await tester.pumpAndSettle();
      expect(find.text(customInstructionsOffline(_name)), findsNothing);
      expect(_written(tester), 'Ask twice.');
      expect(_enabled(tester, 'Save'), isTrue);
    });

    testWidgets('a failed save keeps the text and says why', (tester) async {
      final machine = _Machine()
        ..saveError = RpcException('E_TIMEOUT', 'raw words');
      await _mount(tester, machine);
      await _open(tester);
      await _write(tester, 'Ask first.');
      machine.hold = Completer();
      await tester.tap(_button('Save'));
      await tester.pump();
      // Nothing may be typed or closed under a save that is on its way.
      expect(tester.widget<CarbonTextInput>(_field).readOnly, isTrue);
      expect(tester.widget<CarbonButton>(_button('Save')).busy, isTrue);
      expect(_enabled(tester, 'Cancel'), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(_field, findsOneWidget);

      machine.hold!.complete();
      await tester.pumpAndSettle();
      expect(find.text(customInstructionsSaveNoAnswer(_name)), findsOneWidget);
      expect(_written(tester), 'Ask first.');

      machine.saveError = null;
      await _press(tester, 'Save');
      expect(machine.text, 'Ask first.');
      expect(_modal, findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    for (final (form, size) in [('desktop', _desktop), ('phone', _phone)]) {
      testWidgets(
        'a version saved elsewhere is shown to choose from, on $form',
        (tester) async {
          final machine = _Machine('Ask first.');
          await _mount(tester, machine, size: size);
          await _open(tester);
          await _write(tester, 'Mine.');
          machine.changeTo('Theirs.');
          await _press(tester, 'Save');
          expect(machine.text, 'Theirs.');
          expect(
            find.textContaining(
              kCustomInstructionsChangedBody,
              findRichText: true,
            ),
            findsOneWidget,
          );
          expect(_theirs(tester).controller!.text, 'Theirs.');
          expect(_theirs(tester).readOnly, isTrue);
          expect(_written(tester), 'Mine.');

          // Yet another one: the user has not seen it, so it is not saved over.
          machine.changeTo('Theirs again.');
          await _press(tester, kCustomInstructionsKeepMine);
          expect(machine.text, 'Theirs again.');
          expect(find.text('Theirs again.'), findsWidgets);

          await _press(tester, kCustomInstructionsKeepMine);
          expect(machine.text, 'Mine.');
          expect(_modal, findsNothing);
          await tester.pump(const Duration(seconds: 3));
          await tester.pumpAndSettle();
        },
      );
    }

    testWidgets('using the version saved elsewhere leaves nothing to save', (
      tester,
    ) async {
      final machine = _Machine('Ask first.');
      await _mount(tester, machine);
      await _open(tester);
      await _write(tester, 'Mine.');
      machine.changeTo('Theirs.');
      await _press(tester, 'Save');
      await _press(tester, kCustomInstructionsUseTheirs);
      expect(_written(tester), 'Theirs.');
      expect(_enabled(tester, 'Save'), isFalse);
      await _press(tester, 'Cancel');
      expect(_modal, findsNothing);
      expect(machine.text, 'Theirs.');
    });
  });

  group('a version saved elsewhere while the choice is open', () {
    Future<_Machine> conflict(WidgetTester tester) async {
      final machine = _Machine('Old.');
      await _mount(tester, machine);
      await _open(tester);
      await _write(tester, 'Mine.');
      machine.changeTo('Second.');
      await _press(tester, 'Save');
      expect(_theirs(tester).controller!.text, 'Second.');
      return machine;
    }

    testWidgets('is shown once the machine is back', (tester) async {
      final machine = await conflict(tester);
      _setLink(tester, _Link.down);
      await tester.pumpAndSettle();
      machine.changeTo('Third.');
      _setLink(tester, _Link.up);
      await tester.pumpAndSettle();
      expect(_theirs(tester).controller!.text, 'Third.');
      expect(_written(tester), 'Mine.');
    });

    testWidgets('is what using the saved version ends with', (tester) async {
      final machine = await conflict(tester);
      machine.changeTo('Third.');
      await _press(tester, kCustomInstructionsUseTheirs);
      expect(_written(tester), 'Third.');
      expect(_enabled(tester, 'Save'), isFalse);
    });
  });

  group('closing', () {
    final ways = <String, Future<void> Function(WidgetTester)>{
      'Cancel': (t) => t.tap(_button('Cancel')),
      'the X': (t) => t.tap(find.bySemanticsLabel('Close').last),
      'Escape': (t) => t.sendKeyEvent(LogicalKeyboardKey.escape),
      'back': (t) => t.binding.handlePopRoute(),
      'a tap outside': (t) => t.tapAt(const Offset(4, 4)),
    };
    for (final MapEntry(key: way, value: close) in ways.entries) {
      testWidgets('with $way asks before losing what was written', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await _mount(tester, _Machine());
        await _open(tester);
        await _write(tester, 'Ask first.');
        await close(tester);
        await tester.pumpAndSettle();
        expect(find.text(kCustomInstructionsDiscardBody), findsOneWidget);
        expect(_modal, findsOneWidget);
        expect(
          buttonLooks(tester, {
            kCustomInstructionsKeepEditing,
            kCustomInstructionsDiscard,
          }),
          ['Keep editing: secondary', 'Discard changes: danger'],
        );

        // The safe answer holds the focus, so Enter cannot discard.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(_written(tester), 'Ask first.');

        await close(tester);
        await tester.pumpAndSettle();
        await _press(tester, kCustomInstructionsDiscard);
        expect(_modal, findsNothing);
        semantics.dispose();
      });
    }

    testWidgets('an unchanged text closes at once', (tester) async {
      await _mount(tester, _Machine('Ask first.'));
      await _open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_modal, findsNothing);
    });
  });

  group('an addition', () {
    testWidgets('waits for the text, then is there to save', (tester) async {
      final machine = _Machine('Ask first.');
      await _mount(tester, machine);
      await _open(tester, append: 'One PR.');
      expect(_written(tester), 'Ask first.\n\nOne PR.');
      expect(machine.saves, isEmpty);
      await _press(tester, 'Save');
      expect(machine.text, 'Ask first.\n\nOne PR.');
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    testWidgets('that is already there changes nothing', (tester) async {
      await _mount(tester, _Machine('One PR.\n\nAsk first.'));
      await _open(tester, append: 'One PR.');
      expect(_written(tester), 'One PR.\n\nAsk first.');
      expect(_enabled(tester, 'Save'), isFalse);
    });
  });

  testWidgets('a phone keyboard covers neither the field nor Save', (
    tester,
  ) async {
    await _mount(tester, _Machine('Ask first.\n' * 60), size: _phone);
    await _open(tester);
    const keyboard = 336.0;
    await tester.tap(_field);
    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    await tester.pumpAndSettle();
    final top = _phone.height - keyboard;
    expect(tester.getRect(_button('Save')).bottom, lessThanOrEqualTo(top));
    final caret = tester.state<EditableTextState>(
      find.descendant(of: _field, matching: find.byType(EditableText)),
    );
    final box = caret.renderEditable;
    final at = box.localToGlobal(
      box.getLocalRectForCaret(caret.textEditingValue.selection.extent).center,
    );
    expect(at.dy, inExclusiveRange(0, tester.getRect(_button('Save')).top));
    expect(tester.takeException(), isNull);
  });
}
