import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/widgets/session_delete_flow.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';

Future<BuildContext> _pumpHost(WidgetTester tester) async {
  late BuildContext ctx;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAbTheme(),
      home: AbCarbonScope(
        child: Scaffold(
          body: Builder(
            builder: (c) {
              ctx = c;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    ),
  );
  return ctx;
}

void main() {
  testWidgets('the first question is a Carbon danger modal on Cancel', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final attempts = <({bool? force, bool? deleteBranch})>[];
    final result = confirmAndDeleteSession(
      context: ctx,
      dialogs: carbonSessionDeleteDialogs,
      sessionName: 'Fix auth bug',
      checkoutKind: 'main',
      sharedBody: 'Body.',
      delete: ({force, deleteBranch, required requestId}) async {
        attempts.add((force: force, deleteBranch: deleteBranch));
        return SessionDeleteAck.deleted;
      },
    );
    await tester.pumpAndSettle();
    expect(find.byType(CarbonModal), findsOneWidget);
    expect(find.text('Delete session?'), findsOneWidget);
    expect(find.text('Body. This cannot be undone.'), findsOneWidget);
    expect(
      abWidgetsInScope(tester, scope: find.byType(CarbonModal)),
      isEmpty,
    );

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(await result, SessionDeleteResult.deleted);
    expect(attempts, [(force: null, deleteBranch: null)]);
  });
}
