// On desktop App settings is a large modal: a search field across the top, a
// fixed section list at the start and the sections scrolling beside it. These
// tests read rendered geometry rather than parameters, because the list and
// the content only agree when a click really moves the content.
import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/pending_nav.dart';
import 'package:antgrid/models/settings_section.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/screens/app_settings_screen.dart';
import 'package:antgrid/screens/upgrade_screen.dart'
    show nativeUpgradePlatformProvider;
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/auth_service.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
// Riverpod 3 keeps `Override` out of the main barrel.
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';

const _hostKey = ValueKey('settings-host');

PendingNav<SettingsSection> _pending(SettingsSection section) =>
    (target: null, value: section);

/// Opens the settings dialog over a desktop-sized window and hands [body] the
/// tester once it has settled. The platform override is cleared inside the
/// body: the binding asserts every foundation debug variable is unset before
/// tearDown runs.
Future<void> _withDialog(
  WidgetTester tester,
  Future<void> Function() body, {
  List<Override> extraOverrides = const [],
  bool reducedMotion = false,
}) async {
  try {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    useInMemoryPrefs();
    final prefs = await openAppSettingsPrefs();
    final service = AppSettingsService(prefs, AppSettings.fromPrefs(prefs));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsServiceProvider.overrideWith(() => service),
          // The real check reads dart:io's Platform, false on every desktop
          // test host, which would keep Billing out whatever the pricing flag.
          nativeUpgradePlatformProvider.overrideWithValue(true),
          currentUserProvider.overrideWith(
            (ref) => CurrentUser(userId: 'u-1', email: 'a@b.test'),
          ),
          ...extraOverrides,
        ],
        child: MaterialApp(
          theme: buildAbTheme(),
          builder: reducedMotion
              ? (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(disableAnimations: true),
                  child: child!,
                )
              : null,
          home: const AbCarbonScope(child: SizedBox(key: _hostKey)),
        ),
      ),
    );
    unawaited(
      showCarbonModal<void>(
        tester.element(find.byKey(_hostKey)),
        builder: (_) => const AppSettingsScreen(
          presentation: AppSettingsPresentation.dialog,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

Finder _link(String label) => find.byWidgetPredicate(
  (w) => w is CarbonSideNavLink && w.label == label,
);

List<String> _linkLabels(WidgetTester tester) => [
  for (final link in tester.widgetList<CarbonSideNavLink>(
    find.byType(CarbonSideNavLink),
  ))
    link.label,
];

List<String> _currentLabels(WidgetTester tester) => [
  for (final link in tester.widgetList<CarbonSideNavLink>(
    find.byType(CarbonSideNavLink),
  ))
    if (link.current) link.label,
];

/// The scroll view holding the sections: the innermost one around any section.
Finder get _content => find
    .ancestor(
      of: find.byKey(settingsSectionKey(SettingsSection.privacy)),
      matching: find.byType(SingleChildScrollView),
    )
    .first;

/// How far [section]'s header sits below the top of the content viewport.
double _headerBelowTop(WidgetTester tester, SettingsSection section) =>
    tester.getTopLeft(find.byKey(settingsSectionKey(section))).dy -
    tester.getTopLeft(_content).dy;

ScrollPosition _contentPosition(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: _content, matching: find.byType(Scrollable)).first,
    )
    .position;

/// The section link whose focus node holds primary focus, or null.
String? _focusedLink() {
  final context = FocusManager.instance.primaryFocus?.context;
  return context?.findAncestorWidgetOfExactType<CarbonSideNavLink>()?.label;
}

bool _focusInSearch() {
  final context = FocusManager.instance.primaryFocus?.context;
  return context?.findAncestorWidgetOfExactType<CarbonSearch>() != null;
}

Future<void> _tab(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  await tester.pump();
}

Future<void> _search(WidgetTester tester, String text) async {
  await tester.enterText(
    find.descendant(
      of: find.byType(CarbonSearch),
      matching: find.byType(EditableText),
    ),
    text,
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the list names the built sections in order, never Billing', (
    tester,
  ) async {
    await _withDialog(tester, () async {
      expect(find.text('Settings'), findsOneWidget);
      expect(_linkLabels(tester), [
        'Appearance',
        'UI size',
        'Accessibility',
        'Files',
        'Privacy',
        'Account',
      ]);
      expect(find.text('Billing'), findsNothing);
      expect(_currentLabels(tester), ['Appearance']);
    });
  });

  testWidgets('the dialog fits an 800 tall window without scrolling itself', (
    tester,
  ) async {
    await _withDialog(tester, () async {
      final modal = tester.getRect(find.byType(CarbonModal));
      expect(modal.top, greaterThanOrEqualTo(0));
      expect(modal.bottom, lessThanOrEqualTo(800));
      final outer = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(CarbonModal),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      expect(outer.maxScrollExtent, 0);
    });
  });

  testWidgets('choosing a section brings its header to the content top', (
    tester,
  ) async {
    await _withDialog(tester, () async {
      expect(
        _headerBelowTop(tester, SettingsSection.accessibility),
        greaterThan(100),
      );

      await tester.tap(_link('Accessibility'));
      await tester.pumpAndSettle();

      expect(
        _headerBelowTop(tester, SettingsSection.accessibility),
        closeTo(0, 1),
      );
      expect(_currentLabels(tester), ['Accessibility']);
    });
  });

  testWidgets('choosing the last section marks it even if it cannot reach '
      'the top', (tester) async {
    await _withDialog(tester, () async {
      await tester.tap(_link('Account'));
      await tester.pumpAndSettle();

      expect(_currentLabels(tester), ['Account']);
      final viewport = tester.getRect(_content);
      final header = tester.getRect(
        find.byKey(settingsSectionKey(SettingsSection.account)),
      );
      expect(header.top, greaterThanOrEqualTo(viewport.top));
      expect(header.top, lessThan(viewport.bottom));
    });
  });

  testWidgets('scrolling the content moves the current item', (tester) async {
    await _withDialog(tester, () async {
      final position = _contentPosition(tester);
      expect(position.maxScrollExtent, greaterThan(0));

      position.jumpTo(
        position.pixels + _headerBelowTop(tester, SettingsSection.files),
      );
      await tester.pumpAndSettle();
      expect(_currentLabels(tester), ['Files']);

      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(_currentLabels(tester), ['Account']);

      position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(_currentLabels(tester), ['Appearance']);
    });
  });

  testWidgets('searching a caption word leaves only the matching section', (
    tester,
  ) async {
    await _withDialog(tester, () async {
      await _search(tester, 'ANALYTICS');

      expect(_linkLabels(tester), ['Privacy']);
      expect(
        find.byKey(settingsSectionKey(SettingsSection.privacy)),
        findsOneWidget,
      );
      for (final other in [
        SettingsSection.appearance,
        SettingsSection.uiSize,
        SettingsSection.accessibility,
        SettingsSection.files,
        SettingsSection.account,
      ]) {
        expect(
          find.byKey(settingsSectionKey(other)),
          findsNothing,
          reason: other.name,
        );
      }
    });
  });

  testWidgets('a query matching nothing says so and lists nothing', (
    tester,
  ) async {
    await _withDialog(tester, () async {
      await _search(tester, 'zzzqq');

      expect(find.text('No settings match "zzzqq".'), findsOneWidget);
      expect(find.byType(CarbonSideNavLink), findsNothing);
      expect(
        find.byKey(settingsSectionKey(SettingsSection.appearance)),
        findsNothing,
      );
    });
  });

  testWidgets('a section pending before the dialog opens is scrolled to and '
      'marked current', (tester) async {
    await _withDialog(
      tester,
      extraOverrides: [
        pendingSettingsSectionProvider.overrideWith(
          () => ValueController(_pending(SettingsSection.files)),
        ),
      ],
      () async {
        expect(
          _headerBelowTop(tester, SettingsSection.files),
          closeTo(0, 1),
        );
        expect(_currentLabels(tester), ['Files']);
      },
    );
  });

  testWidgets('under reduced motion a section link jumps instead of throwing', (
    tester,
  ) async {
    await _withDialog(tester, reducedMotion: true, () async {
      await tester.tap(_link('Accessibility'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        _headerBelowTop(tester, SettingsSection.accessibility),
        closeTo(0, 1),
      );
      expect(_currentLabels(tester), ['Accessibility']);
    });
  });

  testWidgets('Tab walks search, then every section link, then the content', (
    tester,
  ) async {
    await _withDialog(tester, () async {
      expect(_focusInSearch(), isTrue);

      for (final label in _linkLabels(tester)) {
        await _tab(tester);
        expect(_focusedLink(), label);
      }

      await _tab(tester);
      expect(_focusedLink(), isNull);
      expect(_focusInSearch(), isFalse);
      final focus = FocusManager.instance.primaryFocus!.context!;
      expect(
        find
            .descendant(of: _content, matching: find.byWidget(focus.widget))
            .evaluate()
            .isNotEmpty,
        isTrue,
        reason: 'the stop after the list is inside the content',
      );
    });
  });

  testWidgets('searching text from a helper line finds its section', (
    tester,
  ) async {
    await _withDialog(tester, () async {
      await _search(tester, 'sign out');
      expect(_linkLabels(tester), ['Account']);

      await _search(tester, '1.15');
      expect(_linkLabels(tester), ['UI size']);
    });
  });

  testWidgets('a section pending under a filter that hides it clears the '
      'filter and is scrolled to', (tester) async {
    await _withDialog(tester, () async {
      await _search(tester, 'analytics');
      expect(_linkLabels(tester), ['Privacy']);

      ProviderScope.containerOf(tester.element(find.byKey(_hostKey)))
          .read(pendingSettingsSectionProvider.notifier)
          .set(_pending(SettingsSection.files));
      await tester.pumpAndSettle();

      final field = tester.widget<EditableText>(
        find.descendant(
          of: find.byType(CarbonSearch),
          matching: find.byType(EditableText),
        ),
      );
      expect(field.controller.text, isEmpty);
      expect(_linkLabels(tester), contains('Files'));
      expect(_headerBelowTop(tester, SettingsSection.files), closeTo(0, 1));
      expect(_currentLabels(tester), ['Files']);
    });
  });
}
