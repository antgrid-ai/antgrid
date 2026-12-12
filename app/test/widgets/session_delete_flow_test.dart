import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/design/app_toast.dart';
import 'package:antgrid/services/pending_reply.dart' show NotConnectedException;
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/widgets/ab_status_helpers.dart';
import 'package:antgrid/widgets/session_delete_flow.dart';

import '../helpers/toast_host.dart';

/// One recorded delete attempt — the pair the ladder is actually responsible
/// for, since force and deleteBranch destroy different things.
typedef _Attempt = ({bool? force, bool? deleteBranch});

/// A deleter that answers each attempt from [answers] in order and records what
/// it was asked. An answer is either a [SessionDeleteAck] or an exception to
/// raise.
class _Deleter {
  _Deleter(this.answers);

  final List<Object> answers;
  final attempts = <_Attempt>[];
  final requestIds = <String>[];

  Future<SessionDeleteAck> call({
    bool? force,
    bool? deleteBranch,
    required String requestId,
  }) async {
    attempts.add((force: force, deleteBranch: deleteBranch));
    requestIds.add(requestId);
    final answer = answers[attempts.length - 1];
    if (answer is Exception) throw answer;
    return answer as SessionDeleteAck;
  }
}

Future<BuildContext> _pumpHost(WidgetTester tester) async {
  late BuildContext ctx;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark().copyWith(
        extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
      ),
      builder: appToastHostBuilder,
      home: Scaffold(
        body: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return ctx;
}

Future<SessionDeleteResult> _run(
  WidgetTester tester,
  BuildContext context, {
  required String checkoutKind,
  required _Deleter deleter,
  Future<void> Function(WidgetTester tester)? drive,
  void Function(bool inFlight)? onInFlight,
  void Function()? onRetryDeleted,
  bool sharedWorkspace = false,
}) async {
  final result = confirmAndDeleteSession(
    context: context,
    sessionName: 'Fix auth bug',
    checkoutKind: checkoutKind,
    sharedWorkspace: sharedWorkspace,
    sharedBody: 'Shared-surface body.',
    machine: 'studio',
    delete: deleter.call,
    onInFlight: onInFlight,
    onRetryDeleted: onRetryDeleted,
  );
  await tester.pumpAndSettle();
  if (drive != null) await drive(tester);
  return result;
}

/// Confirms whatever dialog is open, then settles.
Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

/// Clears a reported refusal so its dismissal timer cannot outlive the test.
Future<void> _dismissToast(WidgetTester tester) async {
  clearAppToasts(tester.element(find.byType(Scaffold)));
  await tester.pumpAndSettle();
}

void main() {
  // Three arms, not two: the bridge removes a checkout only for the kinds it
  // recognises, so a shared session, a managed one, and one this build cannot
  // name are three different promises about what deletion leaves behind.
  testWidgets('a shared session is asked about without mentioning isolation', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final deleter = _Deleter([SessionDeleteAck.deleted]);
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'main',
      deleter: deleter,
      drive: (t) async {
        expect(find.text('Delete session?'), findsOneWidget);
        expect(
          find.text('Shared-surface body. This cannot be undone.'),
          findsOneWidget,
        );
        await _tap(t, 'Delete');
      },
    );
    expect(result, SessionDeleteResult.deleted);
  });

  testWidgets('a managed checkout names what deleting it removes', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'managed-worktree',
      deleter: _Deleter([SessionDeleteAck.deleted]),
      drive: (t) async {
        expect(find.text('Delete session and its worktree?'), findsOneWidget);
        // The surface's own body survives verbatim — this arm may only ADD what
        // a managed checkout costs, never restate what deleting one does.
        expect(find.textContaining('Shared-surface body.'), findsOneWidget);
        expect(
          find.textContaining('It also removes its worktree'),
          findsOneWidget,
        );
        expect(find.textContaining('Its branch is kept'), findsOneWidget);
        await _tap(t, 'Delete');
      },
    );
    expect(result, SessionDeleteResult.deleted);
  });

  testWidgets('a shared workspace never claims its worktree is removed', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'managed-worktree',
      sharedWorkspace: true,
      deleter: _Deleter([SessionDeleteAck.deleted]),
      drive: (t) async {
        expect(find.text('Delete session?'), findsOneWidget);
        expect(find.textContaining('own-worktree'), findsNothing);
        expect(find.textContaining('and its worktree'), findsNothing);
        expect(find.textContaining('is shared with other sessions'), findsOneWidget);
        await _tap(t, 'Delete');
      },
    );
    expect(result, SessionDeleteResult.deleted);
  });

  // The forward pin: an unknown kind still gets the own-worktree TITLE, because it
  // is certainly not the shared tree — but the shared BODY, because nothing in
  // the app can say what the bridge will remove for a kind it has to guess at.
  testWidgets('an unknown checkout kind claims a worktree and nothing more', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'dev-container',
      deleter: _Deleter([SessionDeleteAck.deleted]),
      drive: (t) async {
        expect(find.text('Delete own-worktree session?'), findsOneWidget);
        expect(find.textContaining('and its worktree'), findsNothing);
        expect(
          find.text('Shared-surface body. This cannot be undone.'),
          findsOneWidget,
        );
        expect(find.textContaining('also removes its worktree'), findsNothing);
        await _tap(t, 'Delete');
      },
    );
    expect(result, SessionDeleteResult.deleted);
  });

  testWidgets('uncommitted changes offer force alone, never branch deletion', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final deleter = _Deleter([
      const SessionOperationException('WORKTREE_DIRTY', 'dirty'),
      SessionDeleteAck.deleted,
    ]);
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'managed-worktree',
      deleter: deleter,
      drive: (t) async {
        await _tap(t, 'Delete');
        expect(
          find.text('Delete session and its worktree? It has uncommitted changes.'),
          findsOneWidget,
        );
        // Keeping the branch preserves nothing here — the work at risk was
        // never committed — so offering to delete it would be a second
        // destructive choice with no upside to weigh it against.
        expect(find.byType(CarbonCheckbox), findsNothing);
        await _tap(t, 'Force delete');
      },
    );
    expect(result, SessionDeleteResult.deleted);
    expect(deleter.attempts, [
      // The first attempt is always non-destructive: the refusal it earns is
      // what the second question is built from.
      (force: null, deleteBranch: null),
      (force: true, deleteBranch: false),
    ]);
  });

  testWidgets('unpushed commits offer branch deletion as a separate opt-in', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final deleter = _Deleter([
      const SessionOperationException('WORKTREE_UNPUSHED', 'unpushed'),
      SessionDeleteAck.deleted,
    ]);
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'managed-worktree',
      deleter: deleter,
      drive: (t) async {
        await _tap(t, 'Delete');
        expect(
          find.text('Delete session and its worktree? It has unpushed commits.'),
          findsOneWidget,
        );
        expect(
          find.text('Also delete the branch and its commits'),
          findsOneWidget,
        );
        await t.tap(find.byType(CarbonCheckbox));
        await t.pumpAndSettle();
        await _tap(t, 'Force delete');
      },
    );
    expect(result, SessionDeleteResult.deleted);
    // deleteBranch rides its own flag: folding it into force would destroy
    // commits on the strength of an answer about the working directory.
    expect(deleter.attempts.last, (force: true, deleteBranch: true));
  });

  testWidgets('the force retry is the last one — a second refusal ends it', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final deleter = _Deleter([
      const SessionOperationException('WORKTREE_DIRTY', 'dirty'),
      const SessionOperationException('WORKTREE_DIRTY', 'still dirty'),
    ]);
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'managed-worktree',
      deleter: deleter,
      drive: (t) async {
        await _tap(t, 'Delete');
        await _tap(t, 'Force delete');
      },
    );
    expect(result, SessionDeleteResult.failed);
    expect(deleter.attempts, hasLength(2));
    // A ladder that re-asked on its own refusal would loop the user through the
    // same dialog with nothing changed between rungs.
    expect(
      find.text('Delete session and its worktree? It has uncommitted changes.'),
      findsNothing,
    );
    expect(find.text('dirty'), findsNothing);
    await _dismissToast(tester);
  });

  testWidgets('a refusal with no second question is reported, not retried', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final deleter = _Deleter([
      const SessionOperationException('WORKTREE_MISSING', 'gone'),
    ]);
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'managed-worktree',
      deleter: deleter,
      drive: (t) async => _tap(t, 'Delete'),
    );
    expect(result, SessionDeleteResult.failed);
    expect(deleter.attempts, hasLength(1));
    // The product copy, not the bridge's own wording — the code is the contract
    // and the message is not.
    expect(find.text(friendlyErrorCopy('WORKTREE_MISSING')!), findsOneWidget);
    expect(find.text('gone'), findsNothing);
    await _dismissToast(tester);
  });

  testWidgets('an unmapped code falls back to the bridge message', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'main',
      deleter: _Deleter([
        const SessionOperationException('DELETE_FAILED', 'Disk is on fire.'),
      ]),
      drive: (t) async => _tap(t, 'Delete'),
    );
    expect(result, SessionDeleteResult.failed);
    expect(find.text('Disk is on fire.'), findsOneWidget);
    await _dismissToast(tester);
  });

  testWidgets('cancelling the first question never reaches the deleter', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final deleter = _Deleter([SessionDeleteAck.deleted]);
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'managed-worktree',
      deleter: deleter,
      drive: (t) async => _tap(t, 'Cancel'),
    );
    expect(result, SessionDeleteResult.cancelled);
    expect(deleter.attempts, isEmpty);
  });

  // An unanswered delete may have executed, so the ladder says exactly that
  // and releases the row for a deliberate fresh user action.
  testWidgets('an unresolved delete reports uncertainty and permits retry', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final marks = <bool>[];
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'managed-worktree',
      deleter: _Deleter([SessionDeleteAck.outcomeUnknown]),
      onInFlight: marks.add,
      drive: (t) async => _tap(t, 'Delete'),
    );
    expect(result, SessionDeleteResult.outcomeUnknown);
    expect(find.text(sessionDeleteNoAnswerMessage), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(marks, [true, false]);
    await _dismissToast(tester);
  });

  // The bridge replays its answer to a repeated id, so only the same id makes a
  // Retry safe against a delete that did run.
  testWidgets('Retry resends the unanswered delete under the same id', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final marks = <bool>[];
    var retriedDeleted = 0;
    final deleter = _Deleter([
      SessionDeleteAck.outcomeUnknown,
      SessionDeleteAck.deleted,
    ]);
    await _run(
      tester,
      ctx,
      checkoutKind: 'main',
      deleter: deleter,
      onInFlight: marks.add,
      onRetryDeleted: () => retriedDeleted++,
      drive: (t) async => _tap(t, 'Delete'),
    );
    await _tap(tester, 'Retry');

    expect(deleter.requestIds, hasLength(2));
    expect(deleter.requestIds[1], deleter.requestIds[0]);
    expect(deleter.attempts[1], deleter.attempts[0]);
    expect(retriedDeleted, 1);
    expect(marks, [true, false, true, false]);
    expect(find.text(sessionDeleteNoAnswerMessage), findsNothing);
  });

  testWidgets('Retry of the forced attempt keeps its force and branch choice', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final deleter = _Deleter([
      const SessionOperationException('WORKTREE_UNPUSHED', 'unpushed'),
      SessionDeleteAck.outcomeUnknown,
      SessionDeleteAck.deleted,
    ]);
    await _run(
      tester,
      ctx,
      checkoutKind: 'managed-worktree',
      deleter: deleter,
      drive: (t) async {
        await _tap(t, 'Delete');
        await t.tap(find.byType(CarbonCheckbox));
        await t.pumpAndSettle();
        await _tap(t, 'Force delete');
      },
    );
    await _tap(tester, 'Retry');

    expect(deleter.attempts, [
      (force: null, deleteBranch: null),
      (force: true, deleteBranch: true),
      (force: true, deleteBranch: true),
    ]);
    // The forced rung is a different request from the refused one.
    expect(deleter.requestIds[1], isNot(deleter.requestIds[0]));
    expect(deleter.requestIds[2], deleter.requestIds[1]);
  });

  testWidgets('a delete that never left says so and offers no Retry', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final marks = <bool>[];
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'main',
      deleter: _Deleter([const NotConnectedException()]),
      onInFlight: marks.add,
      drive: (t) async => _tap(t, 'Delete'),
    );
    expect(result, SessionDeleteResult.failed);
    expect(find.text("Not sent — studio isn't connected."), findsOneWidget);
    expect(find.text('Could not delete the session'), findsNothing);
    expect(find.text('Retry'), findsNothing);
    expect(marks, [true, false]);
    await _dismissToast(tester);
  });

  testWidgets('the in-flight mark is released by every settled outcome', (
    tester,
  ) async {
    for (final answer in <Object>[
      SessionDeleteAck.deleted,
      const SessionOperationException('WORKTREE_MISSING', 'gone'),
      Exception('transport gone'),
    ]) {
      final ctx = await _pumpHost(tester);
      final marks = <bool>[];
      await _run(
        tester,
        ctx,
        checkoutKind: 'managed-worktree',
        deleter: _Deleter([answer]),
        onInFlight: marks.add,
        drive: (t) async => _tap(t, 'Delete'),
      );
      expect(marks, [true, false], reason: '$answer');
      await _dismissToast(tester);
    }
  });

  testWidgets('cancelling the force question leaves nothing armed', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);
    final marks = <bool>[];
    final result = await _run(
      tester,
      ctx,
      checkoutKind: 'managed-worktree',
      deleter: _Deleter([
        const SessionOperationException('WORKTREE_DIRTY', 'dirty'),
      ]),
      onInFlight: marks.add,
      drive: (t) async {
        await _tap(t, 'Delete');
        await _tap(t, 'Cancel');
      },
    );
    expect(result, SessionDeleteResult.cancelled);
    expect(marks, [true, false]);
  });
}
