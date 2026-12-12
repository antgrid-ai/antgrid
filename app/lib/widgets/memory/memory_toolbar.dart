import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../models/memory.dart';

/// The radio group reads a null value as "none selected", so the "All"
/// options need a value of their own to stay selectable.
const _kAll = '*all*';

const _searchOffCopy = "Search is off until it's rebuilt";

class MemoryToolbar extends StatelessWidget {
  const MemoryToolbar({
    super.key,
    required this.filter,
    required this.projects,
    required this.searchReady,
    required this.searchController,
    required this.onChanged,
    required this.onSearchChanged,
    required this.onSearchCleared,
    this.searchFocus,
    this.compact = false,
    this.countLine,
  });

  final MemoryFilter filter;
  final MemoryProjects projects;
  final bool searchReady;
  final TextEditingController searchController;

  /// Every filter edit except typing in the search field.
  final ValueChanged<MemoryFilter> onChanged;

  /// Raw search text, undebounced: the search field never debounces, so the
  /// owner of the query does.
  final ValueChanged<String> onSearchChanged;

  /// The clear button and Escape, which apply at once rather than waiting
  /// out the debounce.
  final VoidCallback onSearchCleared;
  final FocusNode? searchFocus;
  final bool compact;
  final String? countLine;

  String get _projectLabel {
    final id = filter.projectId;
    if (id == null) return 'All projects';
    return projects.stateLabelFor(id);
  }

  String get _kindLabel => filter.memoryType == null
      ? 'All kinds'
      : memoryKindLabel(filter.memoryType!);

  String get _versionsLabel =>
      filter.versions == MemoryVersions.earlier ? 'Earlier versions' : 'Current';

  Widget _picker({
    required String field,
    required String current,
    required List<CarbonOption<String>> options,
    required String selected,
    required ValueChanged<String> onPicked,
  }) => compact
      // Stacked over the list's text on a phone, where a borderless trigger's
      // inset label reads as out of line.
      ? CarbonDropdown<String>(
          label: field,
          options: options,
          value: selected,
          onChanged: onPicked,
        )
      : ConstrainedBox(
    constraints: const BoxConstraints(
      // A long project name must not push the rest of the toolbar onto
      // another line.
      maxWidth: CarbonSpacing.spacing06 * 8,
    ),
    child: CarbonMenuButton(
      label: current,
      kind: CarbonButtonKind.ghost,
      // A picked value reads as a value, not as a link.
      neutral: true,
      size: CarbonButtonSize.small,
      maxLines: 1,
      semanticLabel: field,
      triggerSemanticLabel: '$field: $current, change',
      entries: [
        CarbonMenuRadioGroup<String>(
          value: selected,
          options: options,
          onChanged: onPicked,
        ),
      ],
    ),
  );

  Widget _projectPicker() => _picker(
    field: 'Project',
    current: _projectLabel,
    selected: filter.projectId ?? _kAll,
    options: [
      const CarbonOption<String>(value: _kAll, label: 'All projects'),
      for (final p in projects.projects)
        CarbonOption<String>(value: p.projectId, label: p.stateLabel),
    ],
    onPicked: (picked) => onChanged(
      picked == _kAll
          ? filter.copyWith(clearProjectId: true)
          : filter.copyWith(projectId: picked),
    ),
  );

  Widget _kindPicker() => _picker(
    field: 'Kind',
    current: _kindLabel,
    selected: filter.memoryType ?? _kAll,
    options: [
      const CarbonOption<String>(value: _kAll, label: 'All kinds'),
      for (final kind in kMemoryKindOrder)
        CarbonOption<String>(value: kind, label: memoryKindLabel(kind)),
    ],
    onPicked: (picked) => onChanged(
      picked == _kAll
          ? filter.copyWith(clearMemoryType: true)
          : filter.copyWith(memoryType: picked),
    ),
  );

  Widget _versionsPicker() => _picker(
    field: 'Show',
    current: _versionsLabel,
    selected: filter.versions.name,
    options: [
      CarbonOption<String>(
        value: MemoryVersions.current.name,
        label: 'Current',
      ),
      CarbonOption<String>(
        value: MemoryVersions.earlier.name,
        label: 'Earlier versions',
      ),
    ],
    onPicked: (picked) => onChanged(
      filter.copyWith(versions: MemoryVersions.values.byName(picked)),
    ),
  );

  Widget _search() {
    if (!searchReady) {
      // A disabled search paints its placeholder in the field colour, so the
      // problems strip above is what tells the user why.
      // Keyed apart from the live field: reusing its element would copy the
      // query into a field that no longer applies it.
      return const CarbonSearch(
        key: ValueKey('memory-search-off'),
        enabled: false,
        placeholder: _searchOffCopy,
        semanticLabel: _searchOffCopy,
      );
    }
    return CarbonSearch(
      key: const ValueKey('memory-search'),
      controller: searchController,
      focusNode: searchFocus,
      placeholder: 'Search memories',
      semanticLabel: 'Search memories',
      onChanged: onSearchChanged,
      onCleared: onSearchCleared,
    );
  }

  Widget _label(BuildContext context, String text) {
    final t = CarbonTheme.of(context);
    return ExcludeSemantics(
      child: Text(
        text,
        style: t.typography.label.copyWith(color: t.colors.textSecondary),
      ),
    );
  }

  /// The label shares the menu text's baseline: the two differ in size, so
  /// centring them leaves the smaller label sitting low.
  Widget _field(BuildContext context, String label, Widget picker) => Row(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    children: [_label(context, label), picker],
  );

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final rule = BoxDecoration(
      border: Border(bottom: BorderSide(color: t.borderSubtle(1))),
    );
    if (!compact) {
      return DecoratedBox(
        decoration: rule,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: CarbonSpacing.spacing04,
            horizontal: CarbonSpacing.spacing05,
          ),
          child: Wrap(
            spacing: CarbonSpacing.spacing03,
            runSpacing: CarbonSpacing.spacing03,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Capped rather than fixed so a narrow pane lets it shrink
              // instead of overflowing.
              ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: CarbonSpacing.spacing06 * 15,
                ),
                child: _search(),
              ),
              _field(context, 'Project', _projectPicker()),
              _field(context, 'Kind', _kindPicker()),
              _field(context, 'Show', _versionsPicker()),
            ],
          ),
        ),
      );
    }
    final earlier = filter.versions == MemoryVersions.earlier;
    return DecoratedBox(
      decoration: rule,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          CarbonSpacing.spacing05,
          CarbonSpacing.spacing04,
          CarbonSpacing.spacing05,
          CarbonSpacing.spacing03,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _search(),
            const SizedBox(height: CarbonSpacing.spacing03),
            Row(
              spacing: CarbonSpacing.spacing03,
              children: [
                Expanded(child: _projectPicker()),
                Expanded(child: _kindPicker()),
              ],
            ),
            const SizedBox(height: CarbonSpacing.spacing02),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: CarbonTag(
                label: 'Earlier versions',
                selected: earlier,
                onSelectedChanged: (on) => onChanged(
                  filter.copyWith(
                    versions: on
                        ? MemoryVersions.earlier
                        : MemoryVersions.current,
                  ),
                ),
              ),
            ),
            if (countLine case final line?) ...[
              const SizedBox(height: CarbonSpacing.spacing03),
              Text(
                line,
                style: t.typography.helper.copyWith(
                  color: t.colors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
