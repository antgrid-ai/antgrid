import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';

typedef _SetConfig = void Function(String key, String value);

/// MODEL / EFFORT / MODE controls for the transcript composer. On compact
/// density each is a ghost menu trigger opening a Carbon menu of the advertised
/// options with the current one ticked; on touch density one combined
/// [ComposerSettingsMenuButton] carries all three. Picking one fires
/// [onSetConfig]. Labels reflect only the bridge's echoed `current*` ids, with
/// no optimistic state, so each control always shows what is actually applied.
class ComposerSelectors extends StatelessWidget {
  const ComposerSelectors({
    super.key,
    this.capabilities,
    required this.onSetConfig,
  });

  final AgentCapabilities? capabilities;
  final void Function(String key, String value) onSetConfig;

  @override
  Widget build(BuildContext context) {
    final caps = capabilities;
    final t = CarbonTheme.of(context);

    // Discovery still in flight: the model/effort/mode lists aren't populated
    // yet, so show a placeholder instead of an empty row (or a partial one that
    // pops in a control at a time as claude's two frames arrive).
    if (caps != null && !caps.ready) {
      return SizedBox(
        height: t.controlHeight,
        child: const Align(
          alignment: AlignmentDirectional.centerStart,
          child: CarbonInlineLoading(
            status: CarbonInlineLoadingStatus.active,
            description: 'loading models…',
          ),
        ),
      );
    }
    if (caps == null || !_hasAnySetting(caps)) return const SizedBox.shrink();

    // No outer padding: this row is docked inside the composer surface's
    // control strip, which owns the insets.
    if (t.isTouch) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: 1,
        child: ComposerSettingsMenuButton(
          capabilities: caps,
          onSetConfig: onSetConfig,
        ),
      );
    }

    final efforts = _efforts(caps);
    final currentEffort = _currentEffort(caps);
    final currentMode = _currentMode(caps);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (caps.models.isNotEmpty)
          _picker(
            label: caps.currentModel?.name ?? 'Model',
            field: 'Model',
            entries: [_modelGroup(caps, onSetConfig)],
          ),
        if (efforts.isNotEmpty)
          _picker(
            label: currentEffort == null
                ? 'Effort'
                : _displayLabel(currentEffort),
            field: 'Effort',
            entries: [_effortGroup(caps, onSetConfig)],
          ),
        if (caps.modes.isNotEmpty)
          _picker(
            label: currentMode == null ? 'Mode' : _displayLabel(currentMode.name),
            field: 'Mode',
            entries: [_modeGroup(caps, onSetConfig)],
          ),
      ],
    );
  }

  // Opens above the control strip so the menu never covers the transcript's
  // newest rows or the editor.
  Widget _picker({
    required String label,
    required String field,
    required List<CarbonMenuEntry> entries,
  }) => CarbonMenuButton(
    label: label,
    kind: CarbonButtonKind.ghost,
    // A picked value reads as a value, not as a link.
    neutral: true,
    entries: entries,
    maxLines: 1,
    preferAbove: true,
    semanticLabel: field,
    triggerSemanticLabel: '$field: $label',
  );
}

/// The phone form of the composer's pickers: one ghost trigger reading
/// "model · effort" (the mode joins only when it is not the default), opening
/// a menu with Model, Effort and Mode submenus. A submenu the capabilities do
/// not offer is omitted. Ellipsizes rather than overflowing a narrow composer.
class ComposerSettingsMenuButton extends StatelessWidget {
  const ComposerSettingsMenuButton({
    super.key,
    required this.capabilities,
    required this.onSetConfig,
  });

  final AgentCapabilities capabilities;
  final void Function(String key, String value) onSetConfig;

  /// The trigger's text for [caps]. The capabilities carry no explicit default
  /// mode, so the first advertised mode counts as the default and is left out
  /// of the label.
  static String labelFor(AgentCapabilities caps) {
    final parts = <String>[];
    if (caps.models.isNotEmpty) parts.add(caps.currentModel?.name ?? 'Model');
    if (_efforts(caps).isNotEmpty) {
      final effort = _currentEffort(caps);
      parts.add(effort == null ? 'Effort' : _displayLabel(effort));
    }
    if (caps.modes.isNotEmpty) {
      final mode = _currentMode(caps);
      final isDefault = mode != null && mode.id == caps.modes.first.id;
      // A mode-only agent still needs something to read, default or not.
      if (parts.isEmpty || (mode != null && !isDefault)) {
        parts.add(mode == null ? 'Mode' : _displayLabel(mode.name));
      }
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final caps = capabilities;
    final label = labelFor(caps);
    return CarbonMenuButton(
      label: label,
      kind: CarbonButtonKind.ghost,
      neutral: true,
      maxLines: 1,
      preferAbove: true,
      semanticLabel: 'Session settings',
      triggerSemanticLabel: 'Session settings: $label',
      entries: [
        if (caps.models.isNotEmpty)
          CarbonMenuSubmenu(
            label: 'Model',
            entries: [_modelGroup(caps, onSetConfig)],
          ),
        if (_efforts(caps).isNotEmpty)
          CarbonMenuSubmenu(
            label: 'Effort',
            entries: [_effortGroup(caps, onSetConfig)],
          ),
        if (caps.modes.isNotEmpty)
          CarbonMenuSubmenu(
            label: 'Mode',
            entries: [_modeGroup(caps, onSetConfig)],
          ),
      ],
    );
  }
}

bool _hasAnySetting(AgentCapabilities caps) =>
    caps.models.isNotEmpty || _efforts(caps).isNotEmpty || caps.modes.isNotEmpty;

List<String> _efforts(AgentCapabilities caps) =>
    caps.currentModel?.efforts ?? const <String>[];

String? _currentEffort(AgentCapabilities caps) =>
    caps.currentEffortId ?? caps.currentModel?.defaultEffort;

AgentCapabilityMode? _currentMode(AgentCapabilities caps) {
  for (final m in caps.modes) {
    if (m.id == caps.currentModeId) return m;
  }
  return null;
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
