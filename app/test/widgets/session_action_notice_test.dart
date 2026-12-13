import 'dart:async';

import 'package:antgrid/design/app_toast.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/providers.dart'
    show focusedMachineNameProvider;
import 'package:antgrid/providers/sessions.dart'
    show sessionActionMachineName;
import 'package:antgrid/services/pending_reply.dart';
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/widgets/session_action_notice.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/toast_host.dart';

void main() {
  test('a not-sent notice names the acted-on project\'s machine, not the '
      'focused one', () {
    final container = ProviderContainer(
      overrides: [
        selectedRegistrationIdProvider.overrideWithValue('m1.focused'),
        focusedMachineNameProvider.overrideWithValue('Studio'),
      ],
    );
    addTearDown(container.dispose);

    expect(sessionActionMachineName(container, 'm1.focused'), 'Studio');
    // Another machine's project the app knows nothing about: no name, so the
    // copy says "the machine" rather than naming the focused one.
    expect(sessionActionMachineName(container, 'm2.other'), isNull);
    expect(sessionActionMachineName(container, null), isNull);
  });

  Future<void> pumpHost(WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(
          builder: (context) =>
              appToastHostBuilder(context, const SizedBox(key: Key('host'))),
        ),
      ),
    );
  }

  testWidgets('a repeat after an unanswered attempt reuses the id', (
    tester,
  ) async {
    await pumpHost(tester);
    final inner = tester.element(find.byKey(const Key('host')));
    final live = AppToaster.maybeOf(inner)!;
    final ids = <String>[];
    final retried = <String?>[];

    final outcome = await runSessionAction<String?>(
      live,
      machine: 'Studio',
      unknownMessage: 'No answer.',
      run: (id) {
        ids.add(id);
        if (ids.length == 1) throw TimeoutException('no reply');
        return Future.value('done');
      },
      onRetried: retried.add,
    );
    expect(outcome.completed, isFalse);
    expect(outcome.unknown, isTrue);
    await tester.pump();
    expect(find.text('No answer.'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();

    expect(ids, hasLength(2));
    expect(ids[1], ids[0]);
    expect(retried, ['done']);
    await tester.pumpAndSettle(const Duration(seconds: 10));
  });

  testWidgets('a request that never left names the machine, with no Retry', (
    tester,
  ) async {
    await pumpHost(tester);
    final live = AppToaster.maybeOf(tester.element(find.byKey(const Key('host'))))!;

    final outcome = await runSessionAction<void>(
      live,
      machine: 'Studio',
      unknownMessage: 'No answer.',
      run: (_) => throw const NotConnectedException(),
    );
    await tester.pump();

    expect(outcome.completed, isFalse);
    expect(outcome.unknown, isFalse);
    expect(find.text("Not sent — Studio isn't connected."), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 10));
  });

  testWidgets('a refusal goes to onRefused and offers no Retry', (
    tester,
  ) async {
    await pumpHost(tester);
    final live = AppToaster.maybeOf(tester.element(find.byKey(const Key('host'))))!;
    SessionOperationException? refused;

    final outcome = await runSessionAction<void>(
      live,
      machine: null,
      unknownMessage: 'No answer.',
      run: (_) => throw const SessionOperationException('X', 'no'),
      onRefused: (e) => refused = e,
    );

    expect(outcome.completed, isFalse);
    expect(outcome.unknown, isFalse);
    expect(refused?.errorCode, 'X');
    expect(sessionNotSentCopy(null), "Not sent — the machine isn't connected.");
  });
}
