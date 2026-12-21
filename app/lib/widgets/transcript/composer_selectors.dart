import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';
import '../../util/detached.dart';
import '../carbon_bottom_sheet.dart';
import '../composer/composer_summary.dart';
import 'composer_override.dart' show ComposerContextAction;
import 'context_meter.dart';
import 'context_meter_menu.dart';

typedef _SetConfig = void Function(String key, String value);

/// MODEL / EFFORT / MODE controls for the transcript composer, with the
/// context gauge. On compact density each setting is a ghost menu trigger
/// opening a Carbon menu of the advertised options with the current one
/// ticked, beside the gauge; on touch density one [ComposerSettingsSummary]
/// carries all of them. Picking one fires [onSetConfig]. Labels reflect only
/// the bridge's echoed `current*` ids, with no optimistic state, so each
/// control always shows what is actually applied.
class ComposerSelectors extends StatelessWidget {
  const ComposerSelectors({
    super.key,
    this.capabilities,
    this.usage,
    this.contextActions = const [],
    required this.onSetConfig,
  });

  final AgentCapabilities? capabilities;
  final AgentUsage? usage;

  /// Commands the session offers beside the context reading; any turns the
  /// meter into a menu on desktop and adds buttons to the phone's sheet.
  final List<ComposerContextAction> contextActions;
  final void Function(String key, String value) onSetConfig;

  @override
  Widget build(BuildContext context) {
    final caps = capabilities;
    final usage = this.usage;
    final t = CarbonTheme.of(context);

    // Discovery still in flight: the model/effort/mode lists aren't populated
    // yet, so show a placeholder instead of an empty row (or a partial one that
    // pops in a control at a time as claude's two frames arrive).
    final loading = caps != null && !caps.ready;
    final placeholder = SizedBox(
      height: t.controlHeight,
      child: const Align(
        alignment: AlignmentDirectional.centerStart,
        child: CarbonInlineLoading(
          status: CarbonInlineLoadingStatus.active,
          description: 'loading models…',
        ),
      ),
    );
    final settingCaps = caps != null && !loading && _hasAnySetting(caps)
        ? caps
        : null;
    // No outer padding: this row is docked inside the composer surface's
    // control strip, which owns the insets.
    if (t.isTouch) {
      if (loading) return placeholder;
      final hasReading = usage != null && _hasContextReading(usage);
      if (settingCaps == null && !hasReading) return const SizedBox.shrink();
      return Align(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: 1,
        child: ComposerSettingsSummary(
          capabilities: settingCaps,
          usage: usage,
          contextActions: contextActions,
          onSetConfig: onSetConfig,
        ),
      );
    }

    return Row(
      children: [
        if (usage != null) ...[
          if (contextActions.isNotEmpty && ContextMeter.shows(usage))
            ContextMeterMenu(usage: usage, actions: contextActions)
          else
            ContextMeter(usage: usage),
          const SizedBox(width: CarbonSpacing.spacing03),
        ],
        Expanded(
          child: loading
              ? placeholder
              : settingCaps == null
              ? const SizedBox.shrink()
              : Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    // Opens above the control strip so the menu never covers
                    // the transcript's newest rows or the editor.
                    for (final (_, picker) in composerSettingPickers(
                      settingCaps,
                      onSetConfig,
                      preferAbove: true,
                    ))
                      picker,
                  ],
                ),
        ),
      ],
    );
  }
}

/// The phone form of the composer's pickers: one quiet button reading
/// "model · effort", then the context gauge, opening a [ComposerSettingsSheet]
/// with a labelled row per setting. A sheet rather than a menu because three
/// submenus nested under one trigger hid every value behind two taps, and a
/// sheet lays them all out at once, as the New session sheet does.
class ComposerSettingsSummary extends StatefulWidget {
  const ComposerSettingsSummary({
    super.key,
    required this.capabilities,
    required this.usage,
    this.contextActions = const [],
    required this.onSetConfig,
  });

  /// Null when the agent offers no setting and only the gauge is left.
  final AgentCapabilities? capabilities;
  final AgentUsage? usage;
  final List<ComposerContextAction> contextActions;
  final void Function(String key, String value) onSetConfig;

  /// The button's text for [caps], listing only settings that have a value. A
  /// placeholder such as "Effort" reads as a value the agent never reported,
  /// and the agent's own default applies until the user picks one. The
  /// capabilities carry no explicit default mode, so the first advertised mode
  /// counts as the default and is left out of the label.
  static String labelFor(AgentCapabilities caps) {
    final parts = <String>[];
    final model = caps.currentModel;
    if (model != null) parts.add(model.name);
    final effort = _currentEffort(caps);
    if (effort != null && _efforts(caps).isNotEmpty) {
      parts.add(_displayLabel(effort));
    }
    final mode = _currentMode(caps);
    // A mode-only agent still needs something to read, default or not.
    if (mode != null && (parts.isEmpty || mode.id != caps.modes.first.id)) {
      parts.add(_displayLabel(mode.name));
    }
    return parts.join(' · ');
  }

  @override
  State<ComposerSettingsSummary> createState() =>
      _ComposerSettingsSummaryState();
}

typedef _SheetState = ({
  AgentCapabilities? capabilities,
  AgentUsage? usage,
  List<ComposerContextAction> actions,
});

class _ComposerSettingsSummaryState extends State<ComposerSettingsSummary> {
  // The open sheet lives on its own route, outside this subtree, so it reads
  // the values through this rather than the props it was opened with: a pick
  // only shows once the bridge echoes it back, and that arrives here.
  late final _sheetState = ValueNotifier<_SheetState>(_current);
  bool _sheetOpen = false;

  static const _fallbackLabel = 'Settings';

  _SheetState get _current =>
      (
        capabilities: widget.capabilities,
        usage: widget.usage,
        actions: widget.contextActions,
      );

  @override
  void didUpdateWidget(ComposerSettingsSummary oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The composer rebuilds on every keystroke; only a changed value is news
    // to an open sheet.
    if (!_sheetOpen ||
        (oldWidget.capabilities == widget.capabilities &&
            oldWidget.usage == widget.usage &&
            listEquals(oldWidget.contextActions, widget.contextActions))) {
      return;
    }
    // Post-frame: notifying during this build would mark the sheet's route
    // dirty mid-build, which the framework rejects.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sheetState.value = _current;
    });
  }

  @override
  void dispose() {
    _sheetState.dispose();
    super.dispose();
  }

  void _openSheet() {
    _sheetState.value = _current;
    _sheetOpen = true;
    detached('ComposerSettingsSummary', 'open settings sheet', () async {
      try {
        await showCarbonModal<void>(
          context,
          presentation: const CarbonBottomSheetPresentation(),
          builder: (_) => ValueListenableBuilder<_SheetState>(
            valueListenable: _sheetState,
            builder: (_, state, _) => ComposerSettingsSheet(
              capabilities: state.capabilities,
              usage: state.usage,
              contextActions: state.actions,
              onSetConfig: widget.onSetConfig,
            ),
          ),
        );
      } finally {
        _sheetOpen = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final caps = widget.capabilities;
    final usage = widget.usage;
    final label = caps == null ? '' : ComposerSettingsSummary.labelFor(caps);
    final reading = usage != null && _hasContextReading(usage);
    final contextLine = reading ? ContextMeter.describe(usage) : null;
    // Capabilities can exist with no value to show and nothing measured; the
    // button still needs a word so the 44pt target is never empty.
    final visible = label.isEmpty && !reading ? _fallbackLabel : label;
    final style = ComposerSummaryButton.textStyle(t);
    return ComposerSummaryButton(
      key: const Key('composer-settings-summary'),
      onPressed: _openSheet,
      label: [
        'Session settings',
        if (label.isNotEmpty) label,
        if (contextLine != null) 'context $contextLine',
      ].join(', '),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (visible.isNotEmpty)
            Flexible(
              child: Text(
                visible,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
          if (visible.isNotEmpty && reading)
            Text(' · ', style: style.copyWith(color: t.colors.textHelper)),
          if (reading) ContextMeter(usage: usage, bare: true),
        ],
      ),
    );
  }
}

/// Every setting the phone summary stands for, one labelled row each, with the
/// context window as a read-only row beneath them.
class ComposerSettingsSheet extends StatelessWidget {
  const ComposerSettingsSheet({
    super.key,
    required this.capabilities,
    required this.usage,
    this.contextActions = const [],
    required this.onSetConfig,
  });

  final AgentCapabilities? capabilities;
  final AgentUsage? usage;
  final List<ComposerContextAction> contextActions;
  final void Function(String key, String value) onSetConfig;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final caps = capabilities;
    final usage = this.usage;
    final tokens = usage == null ? null : ContextMeter.tokensLine(usage);
    final rows = <(String, Widget)>[
      if (caps != null)
        ...composerSettingPickers(caps, onSetConfig, preferAbove: false),
      if (tokens != null)
        (
          'Context',
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (usage != null && _hasContextReading(usage)) ...[
                    ContextMeter(usage: usage, bare: true),
                    const SizedBox(width: CarbonSpacing.spacing03),
                  ],
                  Flexible(
                    child: Text(
                      tokens,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.typography.body.copyWith(
                        color: t.colors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              if (contextActions.isNotEmpty)
                _ContextActionButtons(actions: contextActions),
            ],
          ),
        ),
    ];
    final labelWidth = composerSheetLabelWidth(context, _sheetLabels);
    return CarbonModal.informational(
      title: 'Session settings',
      size: CarbonModalSize.lg,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (label, trigger) in rows)
            ComposerSheetRow(
              label: label,
              labelWidth: labelWidth,
              trigger: trigger,
            ),
        ],
      ),
    );
  }
}

/// The session's context commands as buttons under the reading. A command
/// that is unavailable says why beneath, since a disabled button has no hover
/// to carry the reason on a phone.
class _ContextActionButtons extends StatefulWidget {
  const _ContextActionButtons({required this.actions});

  final List<ComposerContextAction> actions;

  @override
  State<_ContextActionButtons> createState() => _ContextActionButtonsState();
}

class _ContextActionButtonsState extends State<_ContextActionButtons> {
  // One command at a time: the sheet stays open until the request returns, and
  // a second tap would send the same command again.
  bool _busy = false;

  Future<void> _run(BuildContext context, ComposerContextAction a) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final went = await a.onPressed(context);
      if (went && context.mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final actions = widget.actions;
    final t = CarbonTheme.of(context);
    final reasons = {
      for (final a in actions)
        if (a.disabledReason != null) a.disabledReason!,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          children: [
            for (final a in actions)
              CarbonButton(
                label: a.label,
                kind: a.ghost
                    ? CarbonButtonKind.ghost
                    : CarbonButtonKind.tertiary,
                onPressed: a.enabled && !_busy
                    ? () => detached(
                        'ComposerSettingsSheet',
                        a.label,
                        () => _run(context, a),
                      )
                    : null,
              ),
          ],
        ),
        for (final reason in reasons)
          Text(
            reason,
            style: t.typography.helper.copyWith(color: t.colors.textHelper),
          ),
      ],
    );
  }
}

const _sheetLabels = ['Model', 'Effort', 'Mode', 'Context'];

/// A labelled trigger per setting [caps] advertises, shared by the desktop
/// row, the phone sheet and the New Session composer so their labels and
/// fallbacks are one list.
List<(String, Widget)> composerSettingPickers(
  AgentCapabilities caps,
  void Function(String key, String value) onSetConfig, {
  required bool preferAbove,
  bool enabled = true,
}) {
  Widget picker(String field, String label, CarbonMenuEntry group) =>
      CarbonMenuButton(
        key: ValueKey('composer-setting-$field'),
        label: label,
        enabled: enabled,
        kind: CarbonButtonKind.ghost,
        // A picked value reads as a value, not as a link.
        neutral: true,
        entries: [group],
        maxLines: 1,
        preferAbove: preferAbove,
        semanticLabel: field,
        triggerSemanticLabel: '$field: $label',
      );
  return [
    if (caps.models.isNotEmpty)
      (
        'Model',
        picker(
          'Model',
          caps.currentModel?.name ?? 'Model',
          _modelGroup(caps, onSetConfig),
        ),
      ),
    if (_efforts(caps).isNotEmpty)
      (
        'Effort',
        picker('Effort', _effortLabel(caps), _effortGroup(caps, onSetConfig)),
      ),
    if (caps.modes.isNotEmpty)
      ('Mode', picker('Mode', _modeLabel(caps), _modeGroup(caps, onSetConfig))),
  ];
}

// A context window always holds the system prompt, so a zero or absent count
// means "not reported", not "empty"; printing a percent nobody measured is the
// false zero this hides.
bool _hasContextReading(AgentUsage usage) =>
    ContextMeter.shows(usage) &&
    (ContextMeter.activeOf(usage).totalTokens ?? 0) > 0;

bool _hasAnySetting(AgentCapabilities caps) =>
    caps.models.isNotEmpty || _efforts(caps).isNotEmpty || caps.modes.isNotEmpty;

List<String> _efforts(AgentCapabilities caps) =>
    caps.currentModel?.efforts ?? const <String>[];

String? _currentEffort(AgentCapabilities caps) =>
    caps.currentEffortId ?? caps.currentModel?.defaultEffort;

String _effortLabel(AgentCapabilities caps) {
  final effort = _currentEffort(caps);
  return effort == null ? 'Default effort' : _displayLabel(effort);
}

AgentCapabilityMode? _currentMode(AgentCapabilities caps) {
  for (final m in caps.modes) {
    if (m.id == caps.currentModeId) return m;
  }
  return null;
}

String _modeLabel(AgentCapabilities caps) {
  final mode = _currentMode(caps);
  return mode == null ? 'Mode' : _displayLabel(mode.name);
}

CarbonMenuEntry _modelGroup(AgentCapabilities caps, _SetConfig onSetConfig) =>
    CarbonMenuRadioGroup<String>(
      value: caps.currentModelId,
      options: [
        for (final m in caps.models)
          CarbonOption(
            value: m.id,
            label: m.provider == null ? m.name : '${m.name} · ${m.provider}',
          ),
      ],
      onChanged: (picked) => onSetConfig('model', picked),
    );

CarbonMenuEntry _effortGroup(AgentCapabilities caps, _SetConfig onSetConfig) =>
    CarbonMenuRadioGroup<String>(
      value: _currentEffort(caps),
      options: [
        for (final e in _efforts(caps))
          CarbonOption(value: e, label: _displayLabel(e)),
      ],
      onChanged: (picked) => onSetConfig('effort', picked),
    );

CarbonMenuEntry _modeGroup(AgentCapabilities caps, _SetConfig onSetConfig) =>
    CarbonMenuRadioGroup<String>(
      value: caps.currentModeId,
      options: [
        for (final m in caps.modes)
          CarbonOption(value: m.id, label: _displayLabel(m.name)),
      ],
      onChanged: (picked) => onSetConfig('mode', picked),
    );

// codex/opencode expose mode/effort ids as the only label (":read-only",
// "xhigh") with no separate display name; title-case them for the UI only
// — the raw id is still what's sent in onSetConfig.
String _displayLabel(String raw) {
  final stripped = raw.startsWith(':') ? raw.substring(1) : raw;
  final words = stripped.split(RegExp(r'[-_]+')).where((w) => w.isNotEmpty);
  if (words.isEmpty) return stripped;
  return words.map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
}
