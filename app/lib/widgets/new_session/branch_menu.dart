import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/git_branch.dart';
import '../../providers/new_session_picker.dart';
import '../ab_status_helpers.dart' show caughtErrorCopy;
import '../picker_popup.dart';
import 'where_line_picker.dart';

/// The label [BranchChip] draws for the branch catalog's state: the effective
/// branch, or the copy that stands in while it loads or cannot be read. The
/// composer measures it, so the two never disagree about what is seated.
String branchChipLabel(
  AsyncValue<GitBranchCatalog?> catalog,
  String? effective,
) {
  // Error BEFORE the value: Riverpod retains the previous catalog alongside
  // an error, and a stale list must not pass for the current one.
  if (catalog.hasError) return 'Branches unavailable';
  if (!catalog.hasValue) return 'Loading branches…';
  final value = catalog.value;
  if (value == null) return 'Branches unavailable';
  if (!value.isRepository) return 'No Git repository';
  // Resolved centrally so the chip and the remote advisory below it can never
  // name different branches.
  return effective ?? 'Detached HEAD';
}

/// Branch picker for the New Session composer: the selected project's
/// branches behind a type-to-filter list.
class BranchChip extends ConsumerStatefulWidget {
  const BranchChip({super.key, this.enabled = true});

  /// See [EnvironmentChip.enabled] — the composer owns the frozen state. This
  /// is not the same as the `catalogUsable` check below, which only reflects a
  /// branch catalog there is nothing to choose from.
  final bool enabled;

  @override
  ConsumerState<BranchChip> createState() => _BranchChipState();
}

class _BranchChipState extends ConsumerState<BranchChip> {
  // Branches change underneath the composer (checkouts, fetches), so opening
  // the list re-reads them rather than showing what was true at mount.
  void _onOpenChanged(bool open) {
    if (open) ref.invalidate(newSessionBranchCatalogProvider);
  }

  @override
  Widget build(BuildContext context) {
    final target = ref.watch(selectedTargetProjectProvider);
    if (target == null) return const SizedBox.shrink();

    final catalogAsync = ref.watch(newSessionBranchCatalogProvider);
    final effective = ref.watch(newSessionEffectiveBranchProvider);
    final isolated = ref.watch(newSessionIsolatedProvider);

    final label = branchChipLabel(catalogAsync, effective);
    var catalogUsable = false;
    var loading = true;
    String? listError;
    var rows = <PickerPopupRow<String>>[];

    // Error BEFORE the value: Riverpod retains the previous catalog alongside
    // an error, and a stale list must not pass for the current one.
    if (catalogAsync.hasError) {
      loading = false;
      catalogUsable = true;
      listError = caughtErrorCopy(
        catalogAsync.error!,
        'Try again in a moment.',
      );
    } else if (catalogAsync.hasValue) {
      loading = false;
      final catalog = catalogAsync.value;
      if (catalog != null && catalog.isRepository) {
        catalogUsable = true;
        final current = catalog.current;
        // Current branch first, the rest case-insensitively with an exact
        // tie-breaker.
        final sorted = [...catalog.branches]
          ..sort((a, b) {
            if (a == current) return -1;
            if (b == current) return 1;
            final cmp = a.toLowerCase().compareTo(b.toLowerCase());
            return cmp != 0 ? cmp : a.compareTo(b);
          });
        rows = [
          for (final b in sorted)
            PickerPopupRow<String>(
              value: b,
              label: b,
              monoLabel: true,
              secondary: b == current ? 'Current' : null,
              selected: b == effective,
            ),
        ];
      }
    }

    void pick(String branch) =>
        ref
            .read(newSessionBranchSelectionProvider.notifier)
            .set(
              NewSessionBranchSelection(targetId: target.id, branch: branch),
            );

    // "from" already says what the branch is for in the composer's sentence, so
    // the trigger shows the bare name and the role lives in the field name.
    final base = isolated && catalogUsable && effective != null;
    return WhereLinePicker<String>(
      icon: CarbonIcons.branch,
      label: label,
      field: base ? 'Base branch' : 'Branch',
      enabled: widget.enabled && catalogUsable,
      onSelected: pick,
      onOpenChanged: _onOpenChanged,
      filterPlaceholder: 'Filter branches',
      // Match the name only: the "Current" tag is not part of it, and typing
      // "cur" must not light up the checked-out branch.
      filter: (row, query) =>
          row.label.toLowerCase().contains(query.trim().toLowerCase()),
      sections: [
        if (rows.isNotEmpty)
          PickerPopupSection(header: isolated ? 'Base branch' : null, rows: rows),
      ],
      loading: loading,
      errorText: listError,
      emptyText: 'No matching branches',
    );
  }
}
