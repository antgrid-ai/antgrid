import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/open_lead.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/lead_advert.dart';
import 'package:antgrid/models/lead_messages.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/lead.dart';
import 'package:antgrid/providers/lead_summary.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/sessions.dart' show activeSessionIdProvider;
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/lead_service.dart';
import 'package:antgrid/widgets/lead/lead_first_run.dart';
import 'package:antgrid/widgets/new_session/launch_pad_header.dart';
import 'package:antgrid/widgets/new_session/new_session_content.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import '../helpers/toast_host.dart';
import '../lead/lead_fixtures.dart';

class _FakeLead implements LeadService {
  _FakeLead(this._state);

  LeadStateModel? _state;

  /// How often anything asked for the state; opening the chat reads it first.
  int stateReads = 0;

  @override
  LeadStateModel? get currentState {
    stateReads++;
    return _state;
  }

  /// Runs once an open succeeds, as the bridge's advert would arrive.
  void Function()? onOpened;

  /// Holds a say until completed.
  Completer<void>? sayGate;

  /// The open reply names the new Lead, but no state listing it has arrived.
  bool staleAfterOpen = false;

  final sent = <({String kind, Map<String, Object?> fields})>[];

  @override
  Stream<LeadStateModel> get stateStream => const Stream.empty();

  @override
  Future<LeadResultMessage> request(
    String kind, [
    Map<String, Object?> fields = const {},
  ]) async {
    sent.add((kind: kind, fields: fields));
    if (kind == LeadActionKind.open) {
      if (!staleAfterOpen) _state = leadStateFixture();
      onOpened?.call();
      return const LeadResultMessage(
        requestId: 'r',
        ok: true,
        result: {'sessionId': 's-new'},
      );
    }
    if (kind == LeadActionKind.say) await sayGate?.future;
    return const LeadResultMessage(requestId: 'r', ok: true, result: {});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSession implements ProjectSession {
  _FakeSession(this.leadService);

  @override
  final LeadService leadService;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _target = PickerProject(
  id: 'p',
  name: 'antgrid',
  detail: 'C:/antgrid',
  isLocal: true,
);
const _source = PickerSource(
  id: 'local',
  label: 'This device',
  isLocal: true,
  projects: [_target],
);

AgentDescriptor _tool(
  String tool,
  String label, {
  bool? lead,
  String? why,
}) => AgentDescriptor(
  tool: tool,
  label: label,
  chatCapable: true,
  leadCapable: lead,
  leadUnavailable: why,
);

final _descs = [
  _tool('claude-code', 'Claude Code', lead: true),
  _tool('codex', 'Codex', lead: true),
  _tool('copilot', 'Copilot', lead: false, why: 'not_yet'),
  _tool('opencode', 'OpenCode', lead: false, why: 'no_read_only'),
];

RecentSessionRow _recent(String name) => RecentSessionRow(
  session: SessionEntry(
    id: 'id-$name',
    name: name,
    createdAt: 0,
    lastUsedAt: 0,
    archived: false,
    running: false,
  ),
  origin: const RecentOrigin(
    isLocal: true,
    registrationId: 'p',
    projectId: 'p',
    machineUuid: null,
    projectName: 'antgrid',
    deviceName: 'here',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Widget child, {
    _FakeLead? lead,
    List<AgentDescriptor>? descs,
    bool leadOpen = false,
    List<RecentSessionRow> recent = const [],
    Size size = const Size(1200, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);
    final overrides = <Override>[
      ...stores.overrides,
      visiblePickerSourceProvider.overrideWithValue(_source),
      selectedTargetProjectProvider.overrideWith(
        () => ValueController<PickerProject?>(_target),
      ),
      recentSessionsProvider.overrideWithValue(recent),
      if (lead != null)
        projectSessionProvider(
          'p',
        ).overrideWith((ref) async => _FakeSession(lead)),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          theme: ThemeData.dark().copyWith(
            extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
          ),
          builder: appToastHostBuilder,
          home: Scaffold(body: AbCarbonScope(child: child)),
        ),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Scaffold)),
    );
    container
        .read(machineAgentDescriptorsProvider.notifier)
        .setMachine(kLocalMachineKey, descs ?? _descs);
    if (leadOpen) {
      container.read(leadSummaryProvider.notifier).setLocal({
        'p': const LeadAdvertSummary(
          open: true,
          status: LeadRunStatus.running,
          sessionId: 's-lead',
          tasks: 0,
          unfinished: 0,
          needsYou: 0,
        ),
      });
    }
    await tester.pump();
    await tester.pump();
    return container;
  }

  Future<void> openMenu(WidgetTester tester, Pattern label) async {
    await tester.tap(find.textContaining(label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('the Lead tab appears only when the target machine supports the Lead',
      (tester) async {
    await pump(
      tester,
      const NewSessionContent(),
      descs: [_tool('claude-code', 'Claude Code')],
    );
    expect(find.byType(CarbonTabs<bool>), findsNothing);
    expect(find.text(kLeadTabLead), findsNothing);
  });

  testWidgets('the lead picker groups Lead runs on and Can\'t be the lead with the reason',
      (tester) async {
    await pump(tester, const SingleChildScrollView(child: LeadFirstRun()));
    expect(find.textContaining('Lead: Claude Code'), findsOneWidget);
    await openMenu(tester, 'Lead: Claude Code');
    expect(find.text(kLeadPickerGroupCan), findsOneWidget);
    expect(find.text(kLeadPickerGroupCannot), findsOneWidget);
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('Copilot'), findsOneWidget);
    expect(find.text('OpenCode'), findsOneWidget);
    // A disabled row is not selectable; tapping leaves the choice alone.
    await tester.tap(find.text('Copilot'));
    await tester.pump();
    expect(find.textContaining('Lead: Claude Code'), findsOneWidget);
    expect(kLeadUnavailableNotYet, startsWith('Not available as the lead yet.'));
    expect(kLeadUnavailableNoReadOnly, startsWith("Can't be the lead: its read-only setup"));
  });

  testWidgets('3 at a time is the default and lists 1 to 5', (tester) async {
    await pump(tester, const SingleChildScrollView(child: LeadFirstRun()));
    expect(find.text(leadPickerConcurrency(3)), findsOneWidget);
    await openMenu(tester, '3 at a time');
    for (var i = 1; i <= 5; i++) {
      expect(find.text('$i'), findsOneWidget);
    }
    await tester.tap(find.text('5'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(leadPickerConcurrency(5)), findsOneWidget);
  });

  testWidgets('Show me the goals opens the lead then says the text and opens the chat',
      (tester) async {
    final lead = _FakeLead(null);
    await pump(
      tester,
      const SingleChildScrollView(child: LeadFirstRun()),
      lead: lead,
    );
    await tester.enterText(find.byType(EditableText), '  ship it  ');
    await tester.pump();
    await tester.tap(find.text(kLeadShowGoals));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 6));
    expect([for (final s in lead.sent) s.kind], [
      LeadActionKind.open,
      LeadActionKind.say,
    ]);
    expect(lead.sent[0].fields, {'tool': 'claude-code', 'concurrency': 3});
    expect(lead.sent[1].fields, {'text': 'ship it'});
    expect(tester.widget<EditableText>(find.byType(EditableText)).controller.text, '');
  });

  testWidgets('Show me the goals opens the new Lead\'s chat before any state lists it',
      (tester) async {
    final lead = _FakeLead(null)..staleAfterOpen = true;
    final container = await pump(
      tester,
      const SingleChildScrollView(child: LeadFirstRun()),
      lead: lead,
    );
    await tester.enterText(find.byType(EditableText), 'ship it');
    await tester.pump();
    await tester.tap(find.text(kLeadShowGoals));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(seconds: 6));
    expect([for (final s in lead.sent) s.kind], [
      LeadActionKind.open,
      LeadActionKind.say,
    ]);
    expect(container.read(activeSessionIdProvider), 's-new');
  });

  testWidgets('with a lead already open the tab offers its chat, not a new one',
      (tester) async {
    final lead = _FakeLead(leadStateFixture());
    await pump(
      tester,
      const SingleChildScrollView(child: LeadFirstRun()),
      lead: lead,
      leadOpen: true,
    );
    expect(find.text(kLeadAlreadyOpenHeading), findsOneWidget);
    expect(find.byType(EditableText), findsNothing);
    expect(find.text(kLeadShowGoals), findsNothing);
    expect(find.text(kLeadFirstRunHeading), findsNothing);
    expect(lead.stateReads, 0);
    await tester.tap(find.text(kLeadOpenChat));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // Opening the chat looks the Lead up; it never asks the bridge for one.
    expect(lead.stateReads, greaterThan(0));
    expect(lead.sent, isEmpty);
  });

  testWidgets('the form stays while a start runs, though the Lead it opened '
      'already shows as open', (tester) async {
    final lead = _FakeLead(null)..sayGate = Completer<void>();
    final container = await pump(
      tester,
      const SingleChildScrollView(child: LeadFirstRun()),
      lead: lead,
    );
    lead.onOpened = () => container.read(leadSummaryProvider.notifier).setLocal({
      'p': const LeadAdvertSummary(
        open: true,
        status: LeadRunStatus.running,
        sessionId: 's-lead',
        tasks: 0,
        unfinished: 0,
        needsYou: 0,
      ),
    });
    await tester.enterText(find.byType(EditableText), 'ship it');
    await tester.pump();
    await tester.tap(find.text(kLeadShowGoals));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect([for (final s in lead.sent) s.kind], [
      LeadActionKind.open,
      LeadActionKind.say,
    ]);
    expect(find.text(kLeadAlreadyOpenHeading), findsNothing);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      'ship it',
    );
    lead.sayGate!.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('with no lead open the tab still shows the first-run form',
      (tester) async {
    await pump(tester, const SingleChildScrollView(child: LeadFirstRun()));
    expect(find.byType(EditableText), findsOneWidget);
    expect(find.text(kLeadOpenChat), findsNothing);
  });

  testWidgets('the request field wraps and grows to at most eight lines', (
    tester,
  ) async {
    await pump(tester, const SingleChildScrollView(child: LeadFirstRun()));
    final field = find.byType(EditableText);
    final h0 = tester.getSize(field).height;
    await tester.enterText(field, List.filled(5, 'line').join('\n'));
    await tester.pump();
    final h5 = tester.getSize(field).height;
    expect(h5, greaterThan(h0));
    await tester.enterText(field, List.filled(20, 'line').join('\n'));
    await tester.pump();
    final h20 = tester.getSize(field).height;
    await tester.enterText(field, List.filled(8, 'line').join('\n'));
    await tester.pump();
    expect(h20, tester.getSize(field).height);
  });

  group('request field keys', () {
    Future<_FakeLead> focused(WidgetTester tester, {String text = ''}) async {
      final lead = _FakeLead(null);
      await pump(
        tester,
        const SingleChildScrollView(child: LeadFirstRun()),
        lead: lead,
      );
      await tester.enterText(find.byType(EditableText), text);
      await tester.pump();
      return lead;
    }

    String text(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(seconds: 6));
    }

    testWidgets('Enter submits once', (tester) async {
      final lead = await focused(tester, text: 'go');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect([for (final s in lead.sent) s.kind], [
        LeadActionKind.open,
        LeadActionKind.say,
      ]);
      expect(text(tester), '');
    });

    testWidgets('Shift+Enter inserts a newline and does not submit', (
      tester,
    ) async {
      final lead = await focused(tester, text: 'go');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settle(tester);
      expect(lead.sent, isEmpty);
      expect(text(tester), 'go\n');
    });

    testWidgets('Enter on an empty field does nothing', (tester) async {
      final lead = await focused(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(lead.sent, isEmpty);
      expect(text(tester), '');
    });

    testWidgets('Enter while a request is running does not send again', (
      tester,
    ) async {
      final lead = await focused(tester, text: 'go');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect([for (final s in lead.sent) s.kind], [
        LeadActionKind.open,
        LeadActionKind.say,
      ]);
    });
  });

  testWidgets('each suggestion fills the field and can be sent as it is',
      (tester) async {
    await pump(tester, const SingleChildScrollView(child: LeadFirstRun()));
    String text() =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;
    for (final s in [
      kLeadSuggestionTests,
      kLeadSuggestionReview,
      kLeadSuggestionExplain,
    ]) {
      await tester.tap(find.text(s));
      await tester.pump();
      expect(text(), s);
      final button = tester.widget<CarbonButton>(
        find.widgetWithText(CarbonButton, kLeadShowGoals),
      );
      expect(button.onPressed, isNotNull);
    }
  });

  testWidgets('the suggestions and the placeholder name no project work',
      (tester) async {
    await pump(
      tester,
      const SingleChildScrollView(child: LeadFirstRun()),
      recent: [_recent('Relay limits')],
    );
    expect(find.textContaining('Relay limits'), findsNothing);
    for (final s in [
      kLeadSuggestionTests,
      kLeadSuggestionReview,
      kLeadSuggestionExplain,
      kLeadFirstRunPlaceholder,
    ]) {
      for (final word in ['PR', '#', 'pull request', 'bridge']) {
        expect(s.contains(word), isFalse, reason: '"$s" contains $word');
      }
    }
  });

  testWidgets('switching tabs keeps the content below the tabs at the same y',
      (tester) async {
    final container = await pump(tester, const NewSessionContent());
    final tabs = find.byType(CarbonTabs<bool>);
    expect(tabs, findsOneWidget);
    final tabsTop = tester.getTopLeft(tabs).dy;
    final tabsHeight = tester.getSize(tabs).height;
    final t = CarbonTheme.of(tester.element(tabs));
    expect(tabsHeight, leadTabsExtent(t));
    final sessionY = tester.getTopLeft(find.text('What should an agent work on?')).dy;
    expect(sessionY, greaterThanOrEqualTo(tabsTop + tabsHeight));

    container.read(newSessionLeadTabProvider.notifier).set(true);
    await tester.pump();
    await tester.pump();
    expect(tester.getTopLeft(tabs).dy, tabsTop);
    expect(tester.getTopLeft(find.text(kLeadFirstRunHeading)).dy, sessionY);
    expect(launchPadHeaderExtent(t), isPositive);
  });
}
