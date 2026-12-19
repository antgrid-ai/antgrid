import 'package:antgrid/lead/lead_request_ui.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_messages.dart';
import 'package:antgrid/services/lead_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../design/test_harness.dart';

class _FakeLead implements LeadService {
  _FakeLead(this._answer);

  final Future<LeadResultMessage> Function() _answer;

  @override
  Future<LeadResultMessage> request(
    String kind, [
    Map<String, Object?> fields = const {},
  ]) => _answer();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

LeadResultMessage _refused(String code) =>
    LeadResultMessage(requestId: 'r', ok: false, errorCode: code);

Future<LeadResultMessage?> _run(
  WidgetTester tester,
  Future<LeadResultMessage> Function() answer,
) async {
  late BuildContext ctx;
  await pumpAntgrid(
    tester,
    Builder(
      builder: (context) {
        ctx = context;
        return const SizedBox.shrink();
      },
    ),
  );
  final result = await leadRequestOrToast(ctx, _FakeLead(answer), 'close');
  await tester.pump();
  return result;
}

void main() {
  testWidgets('a timeout shows Couldn\'t reach your computer', (tester) async {
    final r = await _run(tester, () async => throw const LeadRequestTimeout());
    expect(r, isNull);
    expect(find.text(kLeadCouldNotReach), findsOneWidget);
  });

  testWidgets('ALREADY_ANSWERED shows nothing and returns null', (tester) async {
    final r = await _run(tester, () async => _refused('ALREADY_ANSWERED'));
    expect(r, isNull);
    expect(find.text(kLeadCouldNotReach), findsNothing);
    expect(find.text(kLeadRequestRefused), findsNothing);
  });

  testWidgets('TASK_BUSY shows its sentence', (tester) async {
    final r = await _run(tester, () async => _refused('TASK_BUSY'));
    expect(r, isNull);
    expect(find.text(kLeadTaskBusy), findsOneWidget);
  });

  testWidgets('an unknown code shows the generic refusal', (tester) async {
    await _run(tester, () async => _refused('SOMETHING_NEW'));
    expect(find.text(kLeadRequestRefused), findsOneWidget);
  });

  testWidgets('an ok result is returned without a toast', (tester) async {
    final r = await _run(
      tester,
      () async => const LeadResultMessage(requestId: 'r', ok: true),
    );
    expect(r?.ok, isTrue);
    expect(find.text(kLeadCouldNotReach), findsNothing);
  });
}
