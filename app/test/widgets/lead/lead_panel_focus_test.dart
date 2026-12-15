// The two desktop panels share one slot, so swapping them must leave focus in
// the incoming panel and still return it to where the user came from on close.
import 'package:antgrid/widgets/lead/lead_panel_focus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _Panel extends StatefulWidget {
  const _Panel(this.label, {super.key});
  final String label;

  @override
  State<_Panel> createState() => _PanelState();
}

class _PanelState extends State<_Panel> {
  final FocusNode node = FocusNode(debugLabel: 'panel');
  late final LeadPanelFocusHandoff handoff = LeadPanelFocusHandoff(node);

  @override
  void initState() {
    super.initState();
    handoff.enter(isMounted: () => mounted);
  }

  @override
  void dispose() {
    handoff.leave();
    node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: node,
    child: Text(widget.label, textDirection: TextDirection.ltr),
  );
}

void main() {
  testWidgets('a panel that replaces the other keeps focus and the way back', (
    tester,
  ) async {
    final chat = FocusNode(debugLabel: 'chat');
    addTearDown(chat.dispose);
    final show = ValueNotifier<String?>(null);
    await tester.pumpWidget(
      ValueListenableBuilder<String?>(
        valueListenable: show,
        builder: (_, which, _) => Column(
          textDirection: TextDirection.ltr,
          children: [
            Focus(focusNode: chat, child: const SizedBox(height: 10)),
            if (which != null) _Panel(which),
          ],
        ),
      ),
    );
    chat.requestFocus();
    await tester.pump();

    show.value = 'backlog';
    await tester.pump();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'panel');

    show.value = null;
    await tester.pump();
    await tester.pump();
    expect(chat.hasPrimaryFocus, isTrue);
  });

  testWidgets('swapping one panel for another keeps focus off the chat and '
      'still returns it on close', (tester) async {
    final chat = FocusNode(debugLabel: 'chat');
    addTearDown(chat.dispose);
    final show = ValueNotifier<String?>(null);
    await tester.pumpWidget(
      ValueListenableBuilder<String?>(
        valueListenable: show,
        builder: (_, which, _) => Column(
          textDirection: TextDirection.ltr,
          children: [
            Focus(focusNode: chat, child: const SizedBox(height: 10)),
            if (which != null) _Panel(which, key: ValueKey(which)),
          ],
        ),
      ),
    );
    chat.requestFocus();
    await tester.pump();
    show.value = 'a';
    await tester.pump();
    await tester.pump();

    show.value = 'b';
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'panel');
    expect(chat.hasFocus, isFalse);

    show.value = null;
    await tester.pump();
    await tester.pump();
    expect(chat.hasPrimaryFocus, isTrue);
  });
}
