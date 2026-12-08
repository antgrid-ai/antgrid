import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/recent_session_row.dart';
import '../providers/session_search.dart';
import 'recent_sessions/carbon_recent_session_row.dart';

/// The session search's answer, without any chrome of its own.
///
/// Shared by the two surfaces that ask the question — the desktop popup and the
/// mobile full-screen modal — so the results can never differ between them,
/// only the box around them.
///
/// Must sit under an `AbCarbonScope`.
class SessionSearchResults extends ConsumerWidget {
  const SessionSearchResults({
    super.key,
    required this.onOpened,
    this.shrinkWrap = false,
  });

  /// Fired once a row has been taken, so the host can dismiss itself rather
  /// than stay open over the session it just opened.
  final VoidCallback onOpened;

  /// True for the popup, which is sized by its content up to a cap; false for
  /// the modal, which is handed a fixed height to fill.
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(sessionSearchResultsProvider);
    final searching = ref.watch(sessionSearchQueryProvider).trim().isNotEmpty;

    if (rows.isEmpty) {
      final t = CarbonTheme.of(context);
      return Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing05),
        child: Text(
          searching ? 'No sessions match.' : 'No recent sessions.',
          style: t.typography.label.copyWith(color: t.colors.textSecondary),
        ),
      );
    }

    Widget rowAt(RecentSessionRow row) => CarbonRecentSessionRow(
      key: ValueKey('${row.origin.registrationId}:${row.session.id}'),
      row: row,
      onOpened: onOpened,
    );

    // Disclosed: the rows take the panel's own surface instead of painting a
    // layer fill over it.
    if (shrinkWrap) {
      // A lazy list would claim its whole height budget, and the popup is
      // meant to be only as tall as its rows.
      return SingleChildScrollView(
        child: CarbonContainedList(
          label: null,
          variant: CarbonContainedListVariant.disclosed,
          children: [for (final row in rows) rowAt(row)],
        ),
      );
    }
    return CarbonContainedList.builder(
      label: null,
      variant: CarbonContainedListVariant.disclosed,
      itemCount: rows.length,
      itemBuilder: (context, i) => rowAt(rows[i]),
    );
  }
}
