import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';

class _Host extends StatefulWidget {
  const _Host({required this.autofocus, required this.owner, this.onCopy});

  final bool autofocus;
  final FocusNode owner;
  final VoidCallback? onCopy;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  final controller = CarbonPopupController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Focus(focusNode: widget.owner, child: const SizedBox(width: 40, height: 40)),
      CarbonMenu(
        controller: controller,
        autofocus: widget.autofocus,
        entries: [
          CarbonMenuItem(label: 'Copy', onPressed: widget.onCopy ?? () {}),
          CarbonMenuItem(label: 'Paste', onPressed: () {}),
        ],
        child: const SizedBox(width: 40, height: 40),
      ),
    ],
  );
}

Future<_HostState> _openWith(
  WidgetTester tester, {
  required bool autofocus,
  required FocusNode owner,
  VoidCallback? onCopy,
}) async {
  await pumpCarbon(
    tester,
    Align(
      alignment: AlignmentDirectional.topStart,
      child: _Host(autofocus: autofocus, owner: owner, onCopy: onCopy),
    ),
    size: const Size(800, 600),
  );
  owner.requestFocus();
  await tester.pump();
  final host = tester.state<_HostState>(find.byType(_Host));
  host.controller.open();
  await tester.pump();
  await tester.pump();
  return host;
}

void main() {
  testWidgets('by default opening moves focus to the first item', (
    tester,
  ) async {
    final owner = FocusNode();
    addTearDown(owner.dispose);
    await _openWith(tester, autofocus: true, owner: owner);
    expect(owner.hasFocus, isFalse);
    final focused = FocusManager.instance.primaryFocus!.context!;
    expect(
      find.descendant(
        of: find.byElementPredicate((e) => e == focused),
        matching: find.text('Copy'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('autofocus false leaves focus with its owner', (tester) async {
    final owner = FocusNode();
    addTearDown(owner.dispose);
    await _openWith(tester, autofocus: false, owner: owner);
    expect(find.text('Copy'), findsOneWidget);
    expect(owner.hasPrimaryFocus, isTrue);
  });

  testWidgets('an item of an unfocused menu still activates on tap', (
    tester,
  ) async {
    final owner = FocusNode();
    addTearDown(owner.dispose);
    var copied = 0;
    final host = await _openWith(
      tester,
      autofocus: false,
      owner: owner,
      onCopy: () => copied++,
    );
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(copied, 1);
    expect(host.controller.isOpen, isFalse);
  });

  testWidgets('showCarbonMenuAt with autofocus false leaves focus alone', (
    tester,
  ) async {
    final owner = FocusNode();
    addTearDown(owner.dispose);
    await pumpCarbon(
      tester,
      Focus(focusNode: owner, child: const SizedBox.expand()),
      size: const Size(800, 600),
    );
    owner.requestFocus();
    await tester.pump();
    final handle = showCarbonMenuAt(
      tester.element(find.byType(SizedBox).first),
      const Offset(100, 100),
      [CarbonMenuItem(label: 'Copy', onPressed: () {})],
      autofocus: false,
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('Copy'), findsOneWidget);
    expect(owner.hasPrimaryFocus, isTrue);
    handle.close();
    await tester.pump();
    await tester.pump();
    expect(find.text('Copy'), findsNothing);
  });
}
