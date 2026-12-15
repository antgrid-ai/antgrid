import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';
import '../../util/detached.dart';
import '../carbon_bottom_sheet.dart';
import '../composer/composer_summary.dart';
import 'composer_override.dart';
import 'context_meter.dart';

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
    this.extras = const [],
    required this.onSetConfig,
  });

  final AgentCapabilities? capabilities;
  final AgentUsage? usage;

  /// Pickers an override adds after the agent's own; they do not depend on
  /// the agent's capabilities, so they show while those are still loading.
  final List<ComposerExtraSetting> extras;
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
      final hasContext = usage != null && ContextMeter.shows(usage);
      if (settingCaps == null && !hasContext && extras.isEmpty) {
        return const SizedBox.shrink();
      }
      return Align(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: 1,
        child: ComposerSettingsSummary(
          capabilities: settingCaps,
          usage: usage,
          extras: extras,
          onSetConfig: onSetConfig,
        ),
      );
    }

    return Row(
      children: [
        if (usage != null) ...[
          ContextMeter(usage: usage),
          const SizedBox(width: CarbonSpacing.spacing03),
        ],
        Expanded(
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (loading) placeholder,
              // Opens above the control strip so the menu never covers the
              // transcript's newest rows or the editor.
              if (settingCaps != null)
                for (final (_, picker) in composerSettingPickers(
                  settingCaps,
                  onSetConfig,
                  preferAbove: true,
                ))
                  picker,
              for (final (_, picker) in composerExtraPickers(
                extras,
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
    this.extras = const [],
    required this.onSetConfig,
  });

  /// Null when the agent offers no setting and only the gauge is left.
  final AgentCapabilities? capabilities;
  final AgentUsage? usage;
  final List<ComposerExtraSetting> extras;
  final void Function(String key, String value) onSetConfig;

  /// The button's text for [caps]. The capabilities carry no explicit default
  /// mode, so the first advertised mode counts as the default and is left out
  /// of the label.
  ///
  /// An extra reads as "label: value" and only when its value is not its
  /// [ComposerExtraSetting.quietValue], unless it is all there is to read.
  static String labelFor(
    AgentCapabilities? caps, {
    List<ComposerExtraSetting> extras = const [],
  }) {
    final parts = <String>[];
    if (caps != null && caps.models.isNotEmpty) {
      parts.add(caps.currentModel?.name ?? 'Model');
    }
    if (caps != null && _efforts(caps).isNotEmpty) parts.add(_effortLabel(caps));
    if (caps != null && caps.modes.isNotEmpty) {
      final mode = _currentMode(caps);
      final isDefault = mode != null && mode.id == caps.modes.first.id;
      // A mode-only agent still needs something to read, default or not.
      if (parts.isEmpty || (mode != null && !isDefault)) {
        parts.add(_modeLabel(caps));
      }
    }
    for (final e in extras) {
      if (e.value != e.quietValue) parts.add('${e.label}: ${e.valueLabel}');
    }
    // Nothing else to read: the button still needs a label, default or not.
    if (parts.isEmpty && extras.isNotEmpty) {
      parts.add('${extras.first.label}: ${extras.first.valueLabel}');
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
  List<ComposerExtraSetting> extras,
});

class _ComposerSettingsSummaryState extends State<ComposerSettingsSummary> {
  // The open sheet lives on its own route, outside this subtree, so it reads
  // the values through this rather than the props it was opened with: a pick
  // only shows once the bridge echoes it back, and that arrives here.
  late final _sheetState = ValueNotifier<_SheetState>(_current);
  bool _sheetOpen = false;

  _SheetState get _current =>
      (
        capabilities: widget.capabilities,
        usage: widget.usage,
        extras: widget.extras,
      );

  @override
  void didUpdateWidget(ComposerSettingsSummary oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The composer rebuilds on every keystroke; only a changed value is news
    // to an open sheet.
    if (!_sheetOpen ||
        (oldWidget.capabilities == widget.capabilities &&
            oldWidget.usage == widget.usage &&
            listEquals(oldWidget.extras, widget.extras))) {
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
              extras: state.extras,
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
    final label = ComposerSettingsSummary.labelFor(
      caps,
      extras: widget.extras,
    );
    final contextLine = usage == null ? null : ContextMeter.describe(usage);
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
          if (label.isNotEmpty)
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
          if (label.isNotEmpty && contextLine != null)
            Text(' · ', style: style.copyWith(color: t.colors.textHelper)),
          if (contextLine != null) ContextMeter(usage: usage!, bare: true),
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
    this.extras = const [],
    required this.onSetConfig,
  });

  final AgentCapabilities? capabilities;
  final AgentUsage? usage;
  final List<ComposerExtraSetting> extras;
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
      ...composerExtraPickers(extras, preferAbove: false),
      if (tokens != null)
        (
          'Context',
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ContextMeter(usage: usage!, bare: true),
              const SizedBox(width: CarbonSpacing.spacing03),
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
        ),
    ];
    final labelWidth = composerSheetLabelWidth(context, [
      ..._sheetLabels,
      for (final e in extras) e.label,
    ]);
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

/// A labelled trigger per [extras] entry, in the same shape as
/// [composerSettingPickers] so both lay out alike.
List<(String, Widget)> composerExtraPickers(
  List<ComposerExtraSetting> extras, {
  required bool preferAbove,
}) => [
  for (final e in extras)
    (
      e.label,
      CarbonMenuButton(
        key: ValueKey('composer-setting-${e.field}'),
        label: e.valueLabel,
        enabled: e.enabled,
        kind: CarbonButtonKind.ghost,
        neutral: true,
        entries: [
          CarbonMenuRadioGroup<String>(
            value: e.value,
            options: [
              for (final o in e.options)
                CarbonOption(
                  value: o.value,
                  label: o.label,
                  description: o.description,
                ),
            ],
            onChanged: e.onChanged,
          ),
        ],
        maxLines: 1,
        preferAbove: preferAbove,
        semanticLabel: e.label,
        triggerSemanticLabel: '${e.label}: ${e.valueLabel}',
      ),
    ),
];

bool _hasAnySetting(AgentCapabilities caps) =>
    caps.models.isNotEmpty || _efforts(caps).isNotEmpty || caps.modes.isNotEmpty;

List<String> _efforts(AgentCapabilities caps) =>
    caps.currentModel?.efforts ?? const <String>[];

String? _currentEffort(AgentCapabilities caps) =>
    caps.currentEffortId ?? caps.currentModel?.defaultEffort;

String _effortLabel(AgentCapabilities caps) {
  final effort = _currentEffort(caps);
  return effort == null ? 'Effort' : _displayLabel(effort);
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
