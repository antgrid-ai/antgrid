// The relay-error banner is a Carbon error notification. What these hold: it
// takes no space with nothing to show, a code nobody mapped never leaks the raw
// code, the SESSIONS notice carries a title of its own and
// a Retry, and the close button clears the provider.
import 'package:antgrid/providers/relay_error_banner.dart'
    as model
    show RelayErrorBanner;
import 'package:antgrid/providers/relay_error_banner.dart'
    show relayErrorBannerProvider;
import 'package:antgrid/widgets/relay_error_banner.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  model.RelayErrorBanner? error,
  VoidCallback? onRetrySessions,
}) async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  if (error != null) {
    container.read(relayErrorBannerProvider.notifier).set(error);
  }
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(size: Size(800, 600)),
          child: Column(
            children: [RelayErrorBanner(onRetrySessions: onRetrySessions)],
          ),
        ),
      ),
    ),
  );
  return container;
}

Finder _text(String s) => find.textContaining(s, findRichText: true);

void main() {
  testWidgets('is hidden and zero-size when there is no error', (tester) async {
    await _pump(tester);
    expect(find.byType(CarbonNotification), findsNothing);
    expect(tester.getSize(find.byType(RelayErrorBanner)), Size.zero);
  });

  testWidgets('shows a low-contrast error notification with no Ab widgets', (
    tester,
  ) async {
    await _pump(
      tester,
      error: const model.RelayErrorBanner('NOT_ALLOWED', 'raw refusal'),
    );
    final n = tester.widget<CarbonNotification>(
      find.byType(CarbonNotification),
    );
    expect(n.kind, CarbonNotificationKind.error);
    expect(n.highContrast, isFalse);
    expect(_text('Remote access is off on this machine'), findsOneWidget);
    expect(_text('raw refusal'), findsNothing);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('an unmapped code shows its message without the raw code', (
    tester,
  ) async {
    await _pump(
      tester,
      error: const model.RelayErrorBanner('WEIRD_CODE', 'something broke'),
    );
    expect(_text('something broke'), findsOneWidget);
    expect(_text('WEIRD_CODE'), findsNothing);
  });

  testWidgets('SESSIONS has a plain title and offers Retry', (tester) async {
    var retries = 0;
    await _pump(
      tester,
      error: const model.RelayErrorBanner('SESSIONS', 'Try again.'),
      onRetrySessions: () => retries++,
    );
    final n = tester.widget<CarbonNotification>(
      find.byType(CarbonNotification),
    );
    expect(n.title, 'Couldn\'t load this project\'s sessions');
    expect(n.subtitle, 'Try again.');
    expect(_text('SESSIONS'), findsNothing);
    await tester.tap(find.text('Retry'));
    expect(retries, 1);
  });

  testWidgets('the close button clears the provider', (tester) async {
    final container = await _pump(
      tester,
      error: const model.RelayErrorBanner('WEIRD_CODE', 'something broke'),
    );
    await tester.tap(find.bySemanticsLabel('Dismiss'));
    await tester.pump();
    expect(container.read(relayErrorBannerProvider), isNull);
    expect(find.byType(CarbonNotification), findsNothing);
  });
}
