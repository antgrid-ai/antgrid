import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/app_toast.dart';
import '../../lead/lead_request_ui.dart';
import '../../lead/lead_strings.dart';
import '../../lead/open_lead.dart';
import '../../models/agent_descriptor.dart';
import '../../models/lead_state.dart';
import '../../models/project_catalog.dart' show kLocalMachineKey;
import '../../providers/lead.dart';
import '../../providers/lead_summary.dart';
import '../../providers/new_session_picker.dart';
import '../../providers/providers.dart';
import '../../lead/lead_capability.dart';
import '../../services/lead_service.dart';
import '../../util/detached.dart';
import '../../utils/platform_utils.dart';
import '../new_session/environment_menu.dart';
import '../new_session/launch_pad_header.dart';
import '../new_session/project_menu.dart';

/// Requests the first-run field accepts; the bridge refuses longer text.
const int _kRequestMaxLength = 16000;

/// Concurrency a new Lead starts with, as the bridge defaults it.
const int _kDefaultConcurrency = 3;

/// How long a freshly warmed project may take to send its first Lead state
/// before it is read as having no Lead yet.
const Duration _kFirstStateWait = Duration(seconds: 5);

/// The widest a where-line picker grows, however long its label.
const double _kPickerMaxWidth = CarbonSpacing.spacing13 * 2;

/// The new-session surface's Lead tab: what the user wants done, which tool
/// leads and how many workers run at once. Pressing the button opens the
/// project's Lead when it has none, hands it the request, and lands in its
/// chat where the drafted task waits for the user's confirmation.
///
/// [compact] is the phone dock: the heading is dropped because the tab already
/// names the surface and the dock has no room to spare.
class LeadFirstRun extends ConsumerStatefulWidget {
  const LeadFirstRun({super.key, this.compact = false, this.onOpenFolder});

  final bool compact;

  /// The project chip's "open a folder" action; the surface owns the picker.
  final VoidCallback? onOpenFolder;

  @override
  ConsumerState<LeadFirstRun> createState() => _LeadFirstRunState();
}

Widget _capped(Widget child) => ConstrainedBox(
  constraints: const BoxConstraints(maxWidth: _kPickerMaxWidth),
  child: child,
);

class _LeadFirstRunState extends ConsumerState<LeadFirstRun> {
  final TextEditingController _text = TextEditingController();
  String? _toolId;
  int? _concurrency;
  bool _busy = false;

  /// Set by build while the button would be enabled; the Enter key goes
  /// through the same guard as a press.
  VoidCallback? _submit;
  late final FocusNode _requestFocus = FocusNode(onKeyEvent: _onRequestKey);

  /// Hardware keys only: a phone's soft-keyboard Enter stays a newline and the
  /// primary button submits.
  KeyEventResult _onRequestKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    // An IME commits its composition with Enter; let the field have it.
    if (_text.value.composing.isValid && !_text.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    // Swallowed while a start runs: this handler writes the controller
    // directly, so read-only alone would still let Shift+Enter edit the text.
    if (_busy) return KeyEventResult.handled;
    if (HardwareKeyboard.instance.isShiftPressed) {
      _insertNewline();
      return KeyEventResult.handled;
    }
    _submit?.call();
    return KeyEventResult.handled;
  }

  void _insertNewline() {
    final value = _text.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    _text.value = TextEditingValue(
      text: value.text.replaceRange(selection.start, selection.end, '\n'),
      selection: TextSelection.collapsed(offset: selection.start + 1),
    );
    setState(() {});
  }

  @override
  void dispose() {
    _requestFocus.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _run(String entryId, String toolId, int concurrency) async {
    final container = ref.container;
    final text = _text.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      final service = await warmServiceFor(
        container,
        entryId,
        (s) => s.leadService,
      );
      if (!mounted) return;
      if (service == null) {
        showAppToast(context, kLeadCouldNotReach, kind: ToastKind.error);
        return;
      }
      LeadStateModel? state = service.currentState;
      if (state == null) {
        try {
          state = await service.stateStream.first.timeout(
            _kFirstStateWait,
            onTimeout: () => throw TimeoutException('no lead state'),
          );
        } catch (_) {
          state = null;
        }
        if (!mounted) return;
      }
      String? leadSessionId = state?.isOpen == true ? state!.lead!.sessionId : null;
      if (state?.isOpen != true) {
        final opened = await leadRequestOrToast(
          context,
          service,
          LeadActionKind.open,
          {'tool': toolId, 'concurrency': concurrency},
        );
        if (opened == null || !mounted) return;
        leadSessionId = opened.result?['sessionId'] as String?;
      } else if (concurrency != state!.lead!.concurrency) {
        final changed = await leadRequestOrToast(
          context,
          service,
          LeadActionKind.setConcurrency,
          {'concurrency': concurrency},
        );
        if (changed == null || !mounted) return;
      }
      final said = await leadRequestOrToast(
        context,
        service,
        LeadActionKind.say,
        {'text': text},
      );
      if (said == null) return;
      if (mounted) _text.clear();
      // The Lead is told; the chat opens even if this form has left the tree.
      await openLeadChat(
        mounted ? context : null,
        container,
        entryId: entryId,
        sessionId: leadSessionId,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final source = ref.watch(visiblePickerSourceProvider);
    final target = ref.watch(selectedTargetProjectProvider);
    final machineKey = source == null
        ? null
        : (source.isLocal ? kLocalMachineKey : source.machineUuid);
    final descs = machineKey == null
        ? const <AgentDescriptor>[]
        : (ref.watch(machineAgentDescriptorsProvider)[machineKey] ??
              const <AgentDescriptor>[]);
    final capable = leadCapableTools(descs);
    final incapable = leadIncapableTools(descs);

    final entryId = target?.id;
    final leadOpen =
        entryId != null &&
        ref.watch(leadSummaryProvider.select((m) => m[entryId]?.open)) == true;
    // While a start runs, the Lead it opens shows up here before the request
    // is said and the chat opens; the form stays until then.
    if (leadOpen && !_busy) {
      // One Lead per project: this tab has nothing to start, so it points at
      // the chat where the user talks to the Lead that is already running.
      _submit = null;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!widget.compact) ...[
            _Heading(t: t, title: kLeadAlreadyOpenHeading, sub: kLeadAlreadyOpenSub),
            const SizedBox(height: CarbonSpacing.spacing05),
          ],
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: _capped(
              ProjectChip(
                onOpenFolder: widget.onOpenFolder ?? _noop,
                enabled: true,
              ),
            ),
          ),
          const SizedBox(height: CarbonSpacing.spacing05),
          if (widget.compact) ...[
            Text(
              kLeadAlreadyOpenHeading,
              style: t.typography.body.copyWith(color: t.colors.textPrimary),
            ),
            const SizedBox(height: CarbonSpacing.spacing05),
          ],
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: CarbonButton(
              label: kLeadOpenChat,
              kind: CarbonButtonKind.primary,
              onPressed: () {
                final container = ref.container;
                detached(
                  'LeadFirstRun',
                  'open lead failed',
                  () => openLeadChat(context, container, entryId: entryId),
                );
              },
            ),
          ),
        ],
      );
    }

    final chosen =
        capable.firstWhereOrNull((d) => d.tool == _toolId) ??
        capable.firstOrNull;
    final n = _concurrency ?? _kDefaultConcurrency;

    final canSubmit =
        !_busy && entryId != null && chosen != null && _text.text.trim().isNotEmpty;

    final submit = canSubmit ? () => unawaited(_run(entryId, chosen.tool, n)) : null;
    _submit = submit;

    final body = t.typography.body;
    final dot = Text(
      '·',
      style: body.copyWith(color: t.colors.textSecondary),
      maxLines: 1,
    );

    final toolPicker = CarbonMenuButton(
      kind: CarbonButtonKind.ghost,
      neutral: true,
      enabled: !_busy && capable.isNotEmpty,
      label: leadPickerTool(chosen?.label ?? ''),
      entries: [
        CarbonMenuGroup(
          label: kLeadPickerGroupCan,
          children: [
            for (final d in capable)
              CarbonMenuItem(
                label: d.label,
                onPressed: () => setState(() => _toolId = d.tool),
              ),
          ],
        ),
        if (incapable.isNotEmpty) ...[
          const CarbonMenuDivider(),
          CarbonMenuGroup(
            label: kLeadPickerGroupCannot,
            children: [
              for (final d in incapable)
                CarbonMenuItem(
                  label: d.label,
                  disabledReason: d.leadUnavailable == 'not_yet'
                      ? kLeadUnavailableNotYet
                      : kLeadUnavailableNoReadOnly,
                ),
            ],
          ),
        ],
      ],
    );

    final concurrencyPicker = CarbonMenuButton(
      kind: CarbonButtonKind.ghost,
      neutral: true,
      enabled: !_busy,
      label: leadPickerConcurrency(n),
      entries: [
        CarbonMenuRadioGroup<int>(
          value: n,
          options: [
            for (var i = 1; i <= 5; i++) CarbonOption(value: i, label: '$i'),
          ],
          onChanged: (v) => setState(() => _concurrency = v),
        ),
      ],
    );

    final where = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: CarbonSpacing.spacing02,
      runSpacing: CarbonSpacing.spacing02,
      children: [
        _capped(ProjectChip(onOpenFolder: widget.onOpenFolder ?? _noop, enabled: !_busy)),
        dot,
        _capped(EnvironmentChip(enabled: !_busy)),
        dot,
        _capped(toolPicker),
        dot,
        _capped(concurrencyPicker),
      ],
    );

    void fill(String s) {
      _text.text = s;
      _text.selection = TextSelection.collapsed(offset: s.length);
      setState(() {});
    }

    Widget suggestion(String s) => CarbonButton(
      label: s,
      kind: CarbonButtonKind.tertiary,
      size: CarbonButtonSize.small,
      onPressed: _busy ? null : () => fill(s),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.compact) ...[
          _Heading(t: t),
          const SizedBox(height: CarbonSpacing.spacing05),
        ],
        where,
        const SizedBox(height: CarbonSpacing.spacing04),
        CarbonTextInput(
          controller: _text,
          label: 'Your request',
          variant: CarbonTextInputVariant.multiline,
          focusNode: _requestFocus,
          helperText: isMobilePlatform ? null : kLeadRequestEnterHint,
          placeholder: kLeadFirstRunPlaceholder,
          minLines: 3,
          maxLines: 8,
          maxLength: _kRequestMaxLength,
          enabled: !_busy,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: CarbonSpacing.spacing04),
        Wrap(
          spacing: CarbonSpacing.spacing03,
          runSpacing: CarbonSpacing.spacing03,
          children: [
            suggestion(kLeadSuggestionTests),
            suggestion(kLeadSuggestionReview),
            suggestion(kLeadSuggestionExplain),
          ],
        ),
        const SizedBox(height: CarbonSpacing.spacing05),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: CarbonButton(
            label: kLeadShowGoals,
            kind: CarbonButtonKind.primary,
            onPressed: submit,
          ),
        ),
      ],
    );
  }

  static void _noop() {}
}

/// Same height as the Session tab's header so the request field starts where
/// the composer would.
class _Heading extends StatelessWidget {
  const _Heading({
    required this.t,
    this.title = kLeadFirstRunHeading,
    this.sub = kLeadFirstRunSub,
  });

  final CarbonThemeData t;
  final String title;
  final String sub;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return SizedBox(
      height: launchPadHeaderExtent(t, textScaler: scaler),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: launchPadHeadingStyle(t).copyWith(color: t.colors.textPrimary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          Text(
            sub,
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}
