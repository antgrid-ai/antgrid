// The blocking launch-error screen is a Carbon surface whose text is
// selectable. Its selection must use Carbon's colours and its context menu must
// be the shared Carbon one, not the platform toolbar of the host app.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/providers/local_transport_fault.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/workspace_shell_harness.dart';

const _raw = 'WebSocketException: connection reset (errno 10054)';
const _message = 'Another Antgrid window took over this project';

/// Reaches the blocking screen the way production does: a live local transport
/// whose socket then tore down leaves a fault the shell ranks as a transport
/// error.
Future<void> _pumpLaunchError(WidgetTester tester) async {
  final container = await pumpWorkspaceShell(tester);
  container
      .read(localTransportFaultProvider(testAgentDeviceId).notifier)
      .set(const LocalTransportFault(closeCode: 4409, message: _raw));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _settleMenu(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

// The screen's own scope, not the shell's root one above it.
Finder get _screenScope => find.ancestor(
  of: find.text(_message),
  matching: find.byType(AbCarbonScope),
);

void main() {
  testWidgets('the launch error screen is one Carbon scope with no Ab widget', (
    tester,
  ) async {
    await _pumpLaunchError(tester);

    expect(find.text(_message), findsOneWidget);
    expect(find.textContaining(_raw), findsNothing);
    expect(_screenScope, findsWidgets);
    expect(abWidgetsInScope(tester, scope: _screenScope.first), isEmpty);
  });

  testWidgets('the error text selects with Carbon colours', (tester) async {
    await _pumpLaunchError(tester);

    expect(selectionStyleViolations(tester, scope: _screenScope.first), isEmpty);
  });

  testWidgets('there is exactly one SelectionArea', (tester) async {
    await _pumpLaunchError(tester);

    expect(find.byType(SelectionArea), findsOneWidget);
  });

  testWidgets('a long press shows the Carbon menu, not the platform toolbar', (
    tester,
  ) async {
    await _pumpLaunchError(tester);

    await tester.longPress(find.text(_message));
    await _settleMenu(tester);

    expect(platformSelectionToolbars(), isEmpty);
    expect(find.text('Copy'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a desktop secondary click on a selection shows the Carbon menu', (
    tester,
  ) async {
    await _pumpLaunchError(tester);
    final text = find.text(_message);

    // A right click inside a selection keeps it; one outside would collapse
    // it and leave nothing to copy.
    final drag = await tester.startGesture(
      tester.getTopLeft(text) + const Offset(2, 4),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveTo(tester.getTopLeft(text) + const Offset(80, 4));
    await tester.pump();
    await drag.up();
    await tester.pump();

    final click = await tester.startGesture(
      tester.getTopLeft(text) + const Offset(20, 4),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await click.up();
    await _settleMenu(tester);

    expect(platformSelectionToolbars(), isEmpty);
    expect(find.text('Copy'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
