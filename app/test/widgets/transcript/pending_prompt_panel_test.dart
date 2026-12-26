// Tests for PendingPromptPanel: the always-visible pinned panel that hosts
// permission/question resolution (permissions/questions live in a fixed slot,
// not as inline transcript rows).
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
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
  bool required = false,
}) => AgentQuestion(
  sessionId: _sessionId,
  questionId: questionId,
  kind: kind,
  prompt: prompt,
  options: options,
  isSecret: isSecret,
  required: required,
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
          onPermission: (req, opt, {note}) {},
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
            onPermission: (req, opt, {note}) {},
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
            onPermission: (req, opt, {note}) {},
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
            onPermission: (req, opt, {note}) {},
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
            onPermission: (req, opt, {note}) {},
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
            onPermission: (req, optionId, {note}) {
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

    testWidgets('Deny asks for an optional reason and sends it with the reject', (
      tester,
    ) async {
      final sent = <(String, String?)>[];
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [_permission()],
            questions: const [],
            onPermission: (req, optionId, {note}) => sent.add((optionId, note)),
            onQuestion: (req, opt) {},
          ),
        ),
      );

      await tester.tap(_button('Reject'));
      await tester.pump();
      expect(sent, isEmpty);
      expect(_button('Allow once'), findsNothing);

      await tester.tap(_button('Cancel'));
      await tester.pump();
      expect(_button('Allow once'), findsOneWidget);

      await tester.tap(_button('Reject'));
      await tester.pump();
      await tester.tap(_button('Deny'));
      await tester.pump();
      expect(sent, [('no', null)]);

      sent.clear();
      await tester.enterText(find.byType(EditableText), '  dry run first  ');
      await tester.tap(_button('Deny'));
      await tester.pump();
      expect(sent, [('no', 'dry run first')]);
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
            onPermission: (req, opt, {note}) {},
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
            onPermission: (req, opt, {note}) {},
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
            onPermission: (req, opt, {note}) {},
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
          onPermission: (req, opt, {note}) {},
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
              onPermission: (req, opt, {note}) {},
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
            onPermission: (req, opt, {note}) {},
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

    // The bridge maps Codex's openai/userVerification onto a permission:
    // title, description as the reason, challenge as the detail.
    testWidgets('a user verification shows title, description and challenge '
        'with Verify primary', (tester) async {
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: [
              _permission(
                title: 'Approve payment',
                reason: 'Send \$5 to Ada',
                detail: 'AQID',
                options: const [
                  PermissionOption(
                    optionId: 'verify',
                    label: 'Verify',
                    kind: 'allow_once',
                  ),
                  PermissionOption(
                    optionId: 'decline',
                    label: 'Decline',
                    kind: 'reject',
                  ),
                ],
              ),
            ],
            questions: const [],
            onPermission: (req, opt, {note}) {},
            onQuestion: (req, opt) {},
          ),
        ),
      );

      final context = tester.element(find.byType(PendingPromptPanel));
      final top = tester.getTopLeft(find.text('Approve payment')).dy;
      final description = tester.getTopLeft(find.text('Send \$5 to Ada')).dy;
      expect(description, greaterThan(top));
      expect(
        tester.getTopLeft(find.text('AQID')).dy,
        greaterThan(description),
      );
      expect(
        tester.widget<Text>(find.text('AQID')).style?.fontFamily,
        CarbonTheme.of(context).typography.code.fontFamily,
      );
      expect(_buttonWidget(tester, 'Verify').kind, CarbonButtonKind.primary);
      expect(
        _buttonWidget(tester, 'Decline').kind,
        CarbonButtonKind.dangerTertiary,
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
                onPermission: (req, optionId, {note}) => gotOptionId = optionId,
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
            onPermission: (req, opt, {note}) {},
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
            onPermission: (req, opt, {note}) {},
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
      expect(find.text('Type an answer'), findsOneWidget);

      await tester.enterText(find.byType(EditableText), '  Ada  ');
      await tester.pump();
      expect(find.text('Type an answer'), findsNothing);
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
            onPermission: (req, opt, {note}) {},
            onQuestion: (q, answer) {
              gotQuestion = q;
              gotAnswer = answer;
            },
          ),
        ),
      );

      // Equal options are list rows, not a set of outlined buttons.
      expect(find.byType(CarbonButton), findsNothing);
      expect(find.byType(CarbonContainedListRow), findsNWidgets(2));

      await tester.tap(find.text('Yes'));
      await tester.pump();

      expect(gotQuestion, same(question));
      expect(gotAnswer, 'yes');
    });

    for (final kind in ['single_select', 'multi_select']) {
      testWidgets('$kind options show their descriptions', (tester) async {
        await tester.pumpWidget(
          _wrap(
            PendingPromptPanel(
              permissions: const [],
              questions: [
                _question(
                  kind: kind,
                  options: const [
                    AgentQuestionOption(
                      id: 'a',
                      label: 'Alpha',
                      description: 'Keeps the old file',
                    ),
                    AgentQuestionOption(id: 'b', label: 'Beta', description: ''),
                  ],
                ),
              ],
              onPermission: (req, opt, {note}) {},
              onQuestion: (q, answer) {},
            ),
          ),
        );
        expect(find.text('Keeps the old file'), findsOneWidget);
        expect(find.text(''), findsNothing);
      });
    }

    testWidgets('single_select rows line up with the question and span the '
        'panel, with no trailing arrow', (tester) async {
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: const [],
            questions: [
              _question(
                kind: 'single_select',
                prompt: 'Pick one',
                options: const [
                  AgentQuestionOption(id: 'yes', label: 'Yes'),
                  AgentQuestionOption(id: 'no', label: 'No'),
                ],
              ),
            ],
            onPermission: (req, opt, {note}) {},
            onQuestion: (q, answer) {},
          ),
        ),
      );

      final panel = find.byType(PendingPromptPanel);
      final list = find.byType(CarbonContainedList);
      expect(tester.getTopLeft(list).dx, tester.getTopLeft(panel).dx);
      expect(tester.getSize(list).width, tester.getSize(panel).width);
      expect(
        tester.getTopLeft(find.text('Yes')).dx,
        tester.getTopLeft(find.text('Pick one')).dx,
      );
      expect(
        tester.widget<CarbonContainedList>(list).variant,
        CarbonContainedListVariant.onPage,
      );
      expect(
        find.descendant(
          of: find.byType(CarbonContainedListRow),
          matching: find.byType(CarbonIcon),
        ),
        findsNothing,
      );
    });

    testWidgets(
      'resolving a question drops its ephemeral picks (no bleed into a re-ask)',
      (tester) async {
        final multi = _question(
          kind: 'multi_select',
          required: true,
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
            onPermission: (req, opt, {note}) {},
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
        await tester.tap(find.text('Answer'));
        await tester.pump();
        expect(gotAnswer, isNull);
        expect(find.text('Pick at least one option'), findsOneWidget);
      },
    );

    testWidgets('an optional multi_select can be answered with no picks', (
      tester,
    ) async {
      Object? gotAnswer;
      await tester.pumpWidget(
        _wrap(
          PendingPromptPanel(
            permissions: const [],
            questions: [
              _question(
                kind: 'multi_select',
                options: const [AgentQuestionOption(id: 'a', label: 'Alpha')],
              ),
            ],
            onPermission: (req, opt, {note}) {},
            onQuestion: (q, answer) => gotAnswer = answer,
          ),
        ),
      );

      await tester.tap(find.text('Answer'));
      await tester.pump();
      expect(gotAnswer, isEmpty);
      expect(find.text('Pick at least one option'), findsNothing);
    });

    testWidgets(
      'multi_select toggles checkboxes then Answer fires onQuestion with a List<String>',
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
              onPermission: (req, opt, {note}) {},
              onQuestion: (q, answer) {
                gotQuestion = q;
                gotAnswer = answer;
              },
            ),
          ),
        );

        expect(find.byType(CarbonCheckbox), findsNWidgets(3));
        expect(_buttonWidget(tester, 'Answer').kind, CarbonButtonKind.primary);

        await tester.tap(find.text('Alpha'));
        await tester.pump();
        await tester.tap(find.text('Gamma'));
        await tester.pump();

        final boxes = tester
            .widgetList<CarbonCheckbox>(find.byType(CarbonCheckbox))
            .map((c) => c.value)
            .toList();
        expect(boxes, [true, false, true]);

        await tester.tap(find.text('Answer'));
        await tester.pump();

        expect(gotQuestion, same(question));
        expect(gotAnswer, isA<List<String>>());
        expect(gotAnswer as List<String>, containsAll(<String>['a', 'c']));
        expect((gotAnswer as List<String>).length, 2);
      },
    );
  });
}
