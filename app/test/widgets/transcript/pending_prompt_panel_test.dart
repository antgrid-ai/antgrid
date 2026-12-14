// Tests for PendingPromptPanel: the always-visible pinned panel that hosts
// permission/question resolution (permissions/questions live in a fixed slot,
// not as inline transcript rows).
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/carbon_choice_tile.dart';
import 'package:antgrid/widgets/transcript/pending_prompt_panel.dart';

const _sessionId = 'sess-1';

AgentPermissionRequest _permission({
  String permissionId = 'perm-1',
  String title = 'Run rm -rf?',
  String? reason = 'Cleans build output',
  String? detail,
  List<PermissionOption>? options,
}) => AgentPermissionRequest(
  sessionId: _sessionId,
  permissionId: permissionId,
  title: title,
  reason: reason,
  detail: detail,
  options:
      options ??
      const [
        PermissionOption(
          optionId: 'once',
          label: 'Allow once',
          kind: 'allow_once',
        ),
        PermissionOption(
          optionId: 'always',
          label: 'Allow always',
          kind: 'allow_always',
        ),
        PermissionOption(optionId: 'no', label: 'Reject', kind: 'reject'),
      ],
);

AgentQuestion _question({
  String questionId = 'q-1',
  String kind = 'text',
  String prompt = 'What is your name?',
  List<AgentQuestionOption> options = const [],
  bool isSecret = false,
}) => AgentQuestion(
  sessionId: _sessionId,
  questionId: questionId,
  kind: kind,
  prompt: prompt,
  options: options,
  isSecret: isSecret,
);

Widget _wrap(
  Widget child, {
  CarbonDensity density = CarbonDensity.compact,
}) => MaterialApp(
  home: Scaffold(
    body: AbCarbonScope(density: density, child: child),
  ),
);

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.label == label,
  description: 'CarbonButton "$label"',
);

CarbonButton _buttonWidget(WidgetTester tester, String label) =>
    tester.widget<CarbonButton>(_button(label));

void main() {
  testWidgets('renders nothing when both lists are empty', (tester) async {
    await tester.pumpWidget(
      _wrap(
        PendingPromptPanel(
          permissions: const [],
          questions: const [],
          onPermission: (req, opt) {},
          onQuestion: (req, opt) {},
        ),
      ),
    );

    expect(find.byType(PendingPromptPanel), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PendingPromptPanel),
        matching: find.byType(CarbonButton),
      ),
      findsNothing,
    );
    final box = tester.getSize(find.byType(PendingPromptPanel));
    expect(box, Size.zero);
  });

  group('permission', () {
    testWidgets('shows Permission label, title, reason, and ordered buttons', (
      tester,
    ) async {
      final request = _permission();
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [request],
            questions: const [],
            onPermission: (req, opt) {},
            onQuestion: (req, opt) {},
          ),
        ),
      );

      expect(find.text('Permission'), findsOneWidget);
      expect(find.text('Run rm -rf?'), findsOneWidget);
      expect(find.text('Cleans build output'), findsOneWidget);

      // Ordered: allow_once, allow_always, reject.
      final labels = ['Allow once', 'Allow always', 'Reject'];
      final positions = labels
          .map((l) => tester.getTopLeft(find.text(l)).dx)
          .toList();
      for (var i = 1; i < positions.length; i++) {
        expect(positions[i], greaterThan(positions[i - 1]));
      }
    });

    testWidgets('options sharing a kind keep the order the agent sent', (
      tester,
    ) async {
      final request = _permission(
        options: const [
          PermissionOption(optionId: 'no', label: 'Deny', kind: 'reject'),
          PermissionOption(
            optionId: 'session',
            label: 'Allow for session',
            kind: 'allow_always',
          ),
          PermissionOption(
            optionId: 'always',
            label: 'Always allow',
            kind: 'allow_always',
          ),
          PermissionOption(optionId: 'ok', label: 'Allow', kind: 'allow_once'),
        ],
      );
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [request],
            questions: const [],
            onPermission: (req, opt) {},
            onQuestion: (req, opt) {},
          ),
        ),
      );

      // Reading order: top to bottom, then left to right.
      final labels = ['Allow', 'Allow for session', 'Always allow', 'Deny'];
      final corners = labels.map((l) => tester.getTopLeft(_button(l))).toList();
      for (var i = 1; i < corners.length; i++) {
        final prev = corners[i - 1], next = corners[i];
        expect(
          next.dy > prev.dy || (next.dy == prev.dy && next.dx > prev.dx),
          isTrue,
          reason: '${labels[i]} should follow ${labels[i - 1]}',
        );
      }
    });

    testWidgets('maps option kinds to Carbon button kinds', (tester) async {
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [_permission()],
            questions: const [],
            onPermission: (req, opt) {},
            onQuestion: (req, opt) {},
          ),
        ),
      );

      expect(_buttonWidget(tester, 'Allow once').kind, CarbonButtonKind.primary);
      expect(
        _buttonWidget(tester, 'Allow always').kind,
        CarbonButtonKind.tertiary,
      );
      expect(
        _buttonWidget(tester, 'Reject').kind,
        CarbonButtonKind.dangerTertiary,
      );
    });

    testWidgets('options arriving out of order are still sorted', (
      tester,
    ) async {
      final request = _permission(
        options: const [
          PermissionOption(optionId: 'no', label: 'Reject', kind: 'reject'),
          PermissionOption(
            optionId: 'always',
            label: 'Allow always',
            kind: 'allow_always',
          ),
          PermissionOption(
            optionId: 'once',
            label: 'Allow once',
            kind: 'allow_once',
          ),
        ],
      );
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [request],
            questions: const [],
            onPermission: (req, opt) {},
            onQuestion: (req, opt) {},
          ),
        ),
      );

      expect(
        tester.getTopLeft(find.text('Allow once')).dx,
        lessThan(tester.getTopLeft(find.text('Reject')).dx),
      );
      expect(_buttonWidget(tester, 'Allow once').kind, CarbonButtonKind.primary);
    });

    testWidgets('tapping a button fires onPermission with the optionId', (
      tester,
    ) async {
      final request = _permission();
      AgentPermissionRequest? gotRequest;
      String? gotOptionId;
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [request],
            questions: const [],
            onPermission: (req, optionId) {
              gotRequest = req;
              gotOptionId = optionId;
            },
            onQuestion: (req, opt) {},
          ),
        ),
      );

      await tester.tap(find.text('Allow always'));
      await tester.pump();

      expect(gotRequest, same(request));
      expect(gotOptionId, 'always');
    });

    testWidgets('two pending prompts show "1 of 2" and only the first', (
      tester,
    ) async {
      final first = _permission(permissionId: 'perm-1', title: 'First');
      final second = _permission(permissionId: 'perm-2', title: 'Second');
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [first, second],
            questions: const [],
            onPermission: (req, opt) {},
            onQuestion: (req, opt) {},
          ),
        ),
      );

      expect(find.text('1 of 2'), findsOneWidget);
      expect(find.text('First'), findsOneWidget);
      expect(find.text('Second'), findsNothing);
    });

    testWidgets('a single prompt shows no count', (tester) async {
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [_permission()],
            questions: const [],
            onPermission: (req, opt) {},
            onQuestion: (req, opt) {},
          ),
        ),
      );

      expect(find.textContaining(' of '), findsNothing);
    });

    testWidgets('count spans permissions and questions', (tester) async {
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [_permission()],
            questions: [_question()],
            onPermission: (req, opt) {},
            onQuestion: (req, opt) {},
          ),
        ),
      );

      expect(find.text('1 of 2'), findsOneWidget);
      expect(find.text('Permission'), findsOneWidget);
      expect(find.text('Question'), findsNothing);
    });

    testWidgets('desktop lays buttons in a row, touch stacks them full width', (
      tester,
    ) async {
      Widget panel(CarbonDensity density) => _wrap(
        PendingPromptPanel(
          permissions: [_permission()],
          questions: const [],
          onPermission: (req, opt) {},
          onQuestion: (req, opt) {},
        ),
        density: density,
      );

      await tester.pumpWidget(panel(CarbonDensity.compact));
      expect(
        tester.getTopLeft(_button('Allow once')).dy,
        tester.getTopLeft(_button('Reject')).dy,
      );

      await tester.pumpWidget(panel(CarbonDensity.touch));
      await tester.pump();
      expect(
        tester.getTopLeft(_button('Reject')).dy,
        greaterThan(tester.getTopLeft(_button('Allow once')).dy),
      );
      expect(
        tester.getSize(_button('Allow once')).width,
        tester.getSize(find.byType(PendingPromptPanel)).width -
            2 * CarbonSpacing.spacing05,
      );
    });

    testWidgets('a narrow desktop pane also stacks the buttons', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: 360,
            child: PendingPromptPanel(
              permissions: [_permission()],
              questions: const [],
              onPermission: (req, opt) {},
              onQuestion: (req, opt) {},
            ),
          ),
        ),
      );

      expect(
        tester.getTopLeft(_button('Reject')).dy,
        greaterThan(tester.getTopLeft(_button('Allow once')).dy),
      );
    });

    testWidgets('detail renders as code beneath the title', (tester) async {
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [
              _permission(title: 'Run command?', detail: 'rm -rf build'),
            ],
            questions: const [],
            onPermission: (req, opt) {},
            onQuestion: (req, opt) {},
          ),
        ),
      );

      final context = tester.element(find.byType(PendingPromptPanel));
      expect(
        tester.widget<Text>(find.text('rm -rf build')).style?.fontFamily,
        CarbonTheme.of(context).typography.code.fontFamily,
      );
      expect(
        tester.getTopLeft(find.text('rm -rf build')).dy,
        greaterThan(tester.getTopLeft(find.text('Run command?')).dy),
      );
    });

    // Mounted the way the transcript mounts it: a non-flex child under the
    // transcript's Expanded, which is what let a long command push the
    // buttons off screen.
    testWidgets('a command taller than the screen scrolls and keeps the '
        'buttons on screen', (tester) async {
      final command = [
        "/bin/zsh -lc \"cat > index.html <<'EOF'",
        for (var i = 0; i < 300; i++) '<p>line $i</p>',
        'EOF"',
      ].join('\n');
      String? gotOptionId;
      await tester.pumpWidget(
        _wrap(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Expanded(child: SizedBox()),
              PendingPromptPanel(
                permissions: [
                  _permission(title: 'Run command?', detail: command),
                ],
                questions: const [],
                onPermission: (req, optionId) => gotOptionId = optionId,
                onQuestion: (req, opt) {},
              ),
            ],
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
      for (final label in ['Allow once', 'Allow always', 'Reject']) {
        expect(tester.getRect(_button(label)).bottom, lessThanOrEqualTo(screen.height));
      }
      expect(
        tester.getSize(find.byType(SingleChildScrollView)).height,
        lessThan(screen.height / 2),
      );

      await tester.tap(_button('Allow once'));
      await tester.pump();
      expect(gotOptionId, 'once');
    });
  });

  group('question', () {
    testWidgets('text question with isSecret uses the password field', (
      tester,
    ) async {
      final question = _question(kind: 'text', isSecret: true);
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: const [],
            questions: [question],
            onPermission: (req, opt) {},
            onQuestion: (req, opt) {},
          ),
        ),
      );

      expect(find.text('Question'), findsOneWidget);
      final field = tester.widget<CarbonTextInput>(
        find.byType(CarbonTextInput),
      );
      expect(field.variant, CarbonTextInputVariant.password);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: find.byType(CarbonTextInput),
                matching: find.byType(EditableText),
              ),
            )
            .obscureText,
        isTrue,
      );
    });

    testWidgets('text question submits trimmed text from Answer and Enter', (
      tester,
    ) async {
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final question = _question();
      final answers = <Object>[];
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: const [],
            questions: [question],
            inputFocusNode: focus,
            onPermission: (req, opt) {},
            onQuestion: (q, answer) => answers.add(answer),
          ),
        ),
      );

      expect(
        tester.widget<CarbonTextInput>(find.byType(CarbonTextInput)).variant,
        CarbonTextInputVariant.text,
      );
      expect(_buttonWidget(tester, 'Answer').kind, CarbonButtonKind.primary);

      // Empty input is not an answer.
      await tester.tap(_button('Answer'));
      await tester.pump();
      expect(answers, isEmpty);

      await tester.enterText(find.byType(EditableText), '  Ada  ');
      await tester.tap(_button('Answer'));
      await tester.pump();
      expect(answers, ['Ada']);

      focus.requestFocus();
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(answers, ['Ada', 'Ada']);
    });

    testWidgets('single_select fires onQuestion(q, optionId) on tap', (
      tester,
    ) async {
      final question = _question(
        kind: 'single_select',
        options: const [
          AgentQuestionOption(id: 'yes', label: 'Yes'),
          AgentQuestionOption(id: 'no', label: 'No'),
        ],
      );
      AgentQuestion? gotQuestion;
      Object? gotAnswer;
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: const [],
            questions: [question],
            onPermission: (req, opt) {},
            onQuestion: (q, answer) {
              gotQuestion = q;
              gotAnswer = answer;
            },
          ),
        ),
      );

      expect(_buttonWidget(tester, 'Yes').kind, CarbonButtonKind.tertiary);
      expect(_buttonWidget(tester, 'No').kind, CarbonButtonKind.tertiary);

      await tester.tap(find.text('Yes'));
      await tester.pump();

      expect(gotQuestion, same(question));
      expect(gotAnswer, 'yes');
    });

    testWidgets(
      'resolving a question drops its ephemeral picks (no bleed into a re-ask)',
      (tester) async {
        final multi = _question(
          kind: 'multi_select',
          options: const [
            AgentQuestionOption(id: 'a', label: 'Alpha'),
            AgentQuestionOption(id: 'b', label: 'Beta'),
          ],
        );
        Object? gotAnswer;
        Widget panel(List<AgentQuestion> questions) => _wrap(
          PendingPromptPanel(
            permissions: const [],
            questions: questions,
            onPermission: (req, opt) {},
            onQuestion: (q, answer) => gotAnswer = answer,
          ),
        );

        // Ask, pick Alpha.
        await tester.pumpWidget(panel([multi]));
        await tester.tap(find.text('Alpha'));
        await tester.pump();

        // Resolve (question leaves the pending list), then re-ask the same id.
        await tester.pumpWidget(panel(const []));
        await tester.pump();
        await tester.pumpWidget(panel([multi]));
        await tester.pump();

        // The earlier Alpha pick must not survive the resolve.
        await tester.tap(find.text('Submit'));
        await tester.pump();
        expect(gotAnswer, isA<List<String>>());
        expect((gotAnswer as List<String>), isEmpty);
      },
    );

    testWidgets(
      'multi_select toggles checkboxes then Submit fires onQuestion with a List<String>',
      (tester) async {
        final question = _question(
          kind: 'multi_select',
          options: const [
            AgentQuestionOption(id: 'a', label: 'Alpha'),
            AgentQuestionOption(id: 'b', label: 'Beta'),
            AgentQuestionOption(id: 'c', label: 'Gamma'),
          ],
        );
        AgentQuestion? gotQuestion;
        Object? gotAnswer;
        await tester.pumpWidget(
          _wrap(
            PendingPromptPanel(
              permissions: const [],
              questions: [question],
              onPermission: (req, opt) {},
              onQuestion: (q, answer) {
                gotQuestion = q;
                gotAnswer = answer;
              },
            ),
          ),
        );

        expect(find.byType(CarbonCheckbox), findsNWidgets(3));
        expect(_buttonWidget(tester, 'Submit').kind, CarbonButtonKind.primary);

        await tester.tap(find.text('Alpha'));
        await tester.pump();
        await tester.tap(find.text('Gamma'));
        await tester.pump();

        final boxes = tester
            .widgetList<CarbonCheckbox>(find.byType(CarbonCheckbox))
            .map((c) => c.value)
            .toList();
        expect(boxes, [true, false, true]);

        await tester.tap(find.text('Submit'));
        await tester.pump();

        expect(gotQuestion, same(question));
        expect(gotAnswer, isA<List<String>>());
        expect(gotAnswer as List<String>, containsAll(<String>['a', 'c']));
        expect((gotAnswer as List<String>).length, 2);
      },
    );
  });

  group('question group', () {
    List<AgentQuestion> members({
      int count = 3,
      String kind = 'single_select',
      bool headers = true,
      bool other = false,
      bool skip = false,
      bool notes = false,
      bool reply = false,
      bool previews = false,
    }) => [
      for (var i = 0; i < count; i++)
        AgentQuestion(
          sessionId: _sessionId,
          questionId: 'g$i',
          kind: kind,
          prompt: 'Q$i',
          header: headers ? 'H$i' : null,
          options: kind == 'text'
              ? const []
              : [
                  AgentQuestionOption(
                    id: 'a',
                    label: 'A$i',
                    description: 'desc A$i',
                    preview: previews ? 'PREV-A$i' : null,
                  ),
                  AgentQuestionOption(
                    id: 'b',
                    label: 'B$i',
                    preview: previews ? 'PREV-B$i\nsecond line' : null,
                  ),
                ],
          group: AgentQuestionGroup(
            id: 'grp',
            index: i,
            count: count,
            reply: reply,
          ),
          allowOther: other,
          allowSkip: skip,
          allowNotes: notes,
        ),
    ];

    Future<void> pump(
      WidgetTester tester,
      List<AgentQuestion> questions, {
      List<AgentPermissionRequest> permissions = const [],
      void Function(List<AgentQuestionAnswer>)? onGroup,
      void Function(String)? onReply,
      CarbonDensity density = CarbonDensity.compact,
      double? maxHeight,
      VoidCallback? onStop,
    }) => tester.pumpWidget(
      _wrap(
        Align(
          alignment: Alignment.bottomCenter,
          child: PendingPromptPanel(
            permissions: permissions,
            questions: questions,
            onPermission: (r, o) {},
            onQuestion: (q, a) {},
            onQuestionGroup: onGroup ?? (_) {},
            onQuestionReply: onReply,
            onStop: onStop,
            maxHeight: maxHeight,
          ),
        ),
        density: density,
      ),
    );

    Future<void> tapText(WidgetTester tester, String text) async {
      await tester.tap(find.text(text));
      await tester.pump();
    }

    bool? submitEnabled(WidgetTester tester, String label) =>
        _buttonWidget(tester, label).onPressed != null;

    testWidgets('a group is one unit counted beside a permission', (
      tester,
    ) async {
      await pump(tester, members(), permissions: [_permission()]);
      expect(find.text('1 of 2'), findsOneWidget);
      expect(find.text('Permission'), findsOneWidget);
      expect(find.text('Q0'), findsNothing);
    });

    testWidgets('tabs carry headers; Submit waits for every member', (
      tester,
    ) async {
      List<AgentQuestionAnswer>? got;
      await pump(tester, members(), onGroup: (a) => got = a);
      expect(find.byType(CarbonTabs<String>), findsOneWidget);
      expect(find.text('H1'), findsOneWidget);
      expect(find.text('Questions'), findsOneWidget);
      expect(find.text('desc A0'), findsOneWidget);

      await tapText(tester, 'A0');
      expect(got, isNull, reason: 'picking does not submit a group');
      expect(submitEnabled(tester, 'Submit answers'), isFalse);
      // The pick moved on to the next unanswered tab.
      expect(find.text('Q1'), findsOneWidget);
      await tapText(tester, 'B1');
      await tapText(tester, 'A2');
      expect(submitEnabled(tester, 'Submit answers'), isTrue);

      await tapText(tester, 'Submit answers');
      expect(got!.map((a) => a.questionId), ['g0', 'g1', 'g2']);
      expect(got!.map((a) => a.answer), ['a', 'b', 'a']);
      expect(got!.every((a) => a.other == null && !a.skipped), isTrue);
    });

    testWidgets('Other reveals a field and sends other with an empty answer', (
      tester,
    ) async {
      List<AgentQuestionAnswer>? got;
      await pump(
        tester,
        members(count: 1, other: true),
        onGroup: (a) => got = a,
      );
      expect(find.byType(EditableText), findsNothing);
      await tapText(tester, 'Other');
      expect(find.byType(EditableText), findsOneWidget);
      await tester.enterText(find.byType(EditableText), 'Mine');
      await tester.pump();
      await tapText(tester, 'Submit');
      expect(got, hasLength(1));
      expect(got!.single.answer, '');
      expect(got!.single.other, 'Mine');
    });

    testWidgets('Skip and Skip all send skipped', (tester) async {
      List<AgentQuestionAnswer>? got;
      await pump(tester, members(skip: true), onGroup: (a) => got = a);
      await tapText(tester, 'Skip all');
      expect(got!.length, 3);
      expect(got!.every((a) => a.skipped && a.answer == ''), isTrue);

      got = null;
      await tapText(tester, 'Skip');
      await tapText(tester, 'Skip');
      await tapText(tester, 'Skip');
      await tapText(tester, 'Submit answers');
      expect(got!.every((a) => a.skipped), isTrue);
    });

    testWidgets('Add note sends notes', (tester) async {
      List<AgentQuestionAnswer>? got;
      await pump(
        tester,
        members(count: 1, kind: 'multi_select', notes: true),
        onGroup: (a) => got = a,
      );
      await tapText(tester, 'Add note');
      await tester.enterText(find.byType(EditableText), '  why  ');
      await tester.pump();
      await tapText(tester, 'A0');
      await tapText(tester, 'Submit');
      expect(got!.single.answer, ['a']);
      expect(got!.single.notes, 'why');
    });

    testWidgets('a lone plain question submits on tap', (tester) async {
      List<AgentQuestionAnswer>? got;
      await pump(
        tester,
        members(count: 1, headers: false),
        onGroup: (a) => got = a,
      );
      expect(find.text('Skip all'), findsNothing);
      await tapText(tester, 'A0');
      expect(got!.single.answer, 'a');
    });

    testWidgets('a header chip shows for a single-member group', (
      tester,
    ) async {
      await pump(tester, members(count: 1));
      expect(
        find.byWidgetPredicate((w) => w is CarbonTag && w.label == 'H0'),
        findsOneWidget,
      );
      expect(find.byType(CarbonTabs<String>), findsNothing);
    });

    testWidgets('the preview is mono and follows the picked option', (
      tester,
    ) async {
      await pump(tester, members(count: 1, previews: true));
      final style = tester.widget<Text>(find.text('PREV-A0')).style!;
      expect(style.fontFamily!.toLowerCase(), contains('mono'));
      expect(find.text('Preview · A0'), findsOneWidget);

      await tapText(tester, 'B0');
      expect(find.text('PREV-B0\nsecond line'), findsOneWidget);
      expect(find.text('PREV-A0'), findsNothing);
    });

    testWidgets('Reply instead sends the typed reply', (tester) async {
      String? reply;
      await pump(tester, members(reply: true), onReply: (t) => reply = t);
      await tapText(tester, 'Reply instead');
      expect(_buttonWidget(tester, 'Send reply').onPressed, isNull);
      await tester.enterText(find.byType(EditableText), ' talk first ');
      await tester.pump();
      await tapText(tester, 'Send reply');
      expect(reply, 'talk first');
    });

    testWidgets('picks survive a permission taking the slot', (tester) async {
      final qs = members();
      await pump(tester, qs);
      await tapText(tester, 'A0');
      await pump(tester, qs, permissions: [_permission()]);
      expect(find.text('Permission'), findsOneWidget);
      await pump(tester, qs);
      expect(find.text('1 of 3 answered'), findsOneWidget);
    });

    testWidgets('a touch option tile is at least 44 tall', (tester) async {
      await pump(tester, members(), density: CarbonDensity.touch);
      final h = tester.getSize(find.byType(CarbonChoiceTile).first).height;
      expect(h, greaterThanOrEqualTo(44));
    });

    testWidgets('a legacy frame renders as before', (tester) async {
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: const [],
            questions: [
              _question(
                kind: 'single_select',
                options: const [
                  AgentQuestionOption(id: 'x', label: 'Ex'),
                  AgentQuestionOption(id: 'y', label: 'Why'),
                ],
              ),
            ],
            onPermission: (r, o) {},
            onQuestion: (q, a) {},
          ),
        ),
      );
      expect(find.byType(CarbonTabs<String>), findsNothing);
      expect(find.byType(CarbonChoiceTile), findsNothing);
      expect(_buttonWidget(tester, 'Ex').kind, CarbonButtonKind.tertiary);
    });

    testWidgets('Enter advances, then submits', (tester) async {
      List<AgentQuestionAnswer>? got;
      await pump(
        tester,
        members(count: 2, kind: 'text'),
        onGroup: (a) => got = a,
      );
      await tester.enterText(find.byType(EditableText), 'x');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.text('Q1'), findsOneWidget);
      await tester.enterText(find.byType(EditableText), 'y');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(got!.map((a) => a.answer), ['x', 'y']);
    });

    testWidgets('a phone with the keyboard up does not overflow', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.viewInsets = const FakeViewPadding(bottom: 336);
      addTearDown(tester.view.reset);
      await pump(
        tester,
        members(previews: true, skip: true, notes: true, other: true,
            reply: true),
        onReply: (_) {},
        density: CarbonDensity.touch,
      );
      expect(tester.getSize(find.byKey(const ValueKey('g0'))).height, greaterThan(150));
      await tester.ensureVisible(find.text('Add note'));
      await tapText(tester, 'Add note');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a short budget scrolls the footer with the body', (
      tester,
    ) async {
      // An iPhone SE with the keyboard up leaves the card about 225pt: the
      // tabs, Submit and the link row alone would overflow it.
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 667);
      addTearDown(tester.view.reset);
      await pump(
        tester,
        members(previews: true, skip: true, notes: true, other: true,
            reply: true),
        onReply: (_) {},
        onStop: () {},
        maxHeight: 225,
        density: CarbonDensity.touch,
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Add note'));
      await tapText(tester, 'Add note');
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Submit answers'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.text('Submit answers')).bottom,
        lessThanOrEqualTo(667),
      );
    });
  });
}
