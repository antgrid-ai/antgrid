import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import 'suggestion_panel.dart';

/// A candidate for @-mention completion: a project-relative POSIX path plus
/// whether it is a directory (dirs display and insert with a trailing '/').
///
/// Matching and ranking both happen bridge-side now (`file:find`, backing
/// [FileService.find] — basename-subsequence match beats path-only, then
/// shallow-first, then alpha; see the bridge's `matchFindEntries`). There is
/// no client-side re-filter: the bridge already matched [query] fuzzily
/// (subsequence, not substring), so re-testing `path.contains(query)` here
/// would silently drop entries it matched that this simpler test would not.
typedef FileMention = ({String path, bool isDir});

/// @-mention panel rendered directly above the composer input while a mention
/// token is being typed. Pure display + tap, same contract as
/// [SlashSuggestions]: filtering, highlight index, and keyboard handling live
/// in the composer (it owns focus + controller).
class FileMentionSuggestions extends StatelessWidget {
  const FileMentionSuggestions({
    super.key,
    required this.entries,
    required this.selectedIndex,
    required this.onPick,
    this.visible = true,
    this.loading = false,
    this.error,
  });

  final List<FileMention> entries;
  final int selectedIndex;
  final void Function(FileMention entry) onPick;

  /// Whether an @-mention token is active at all. Distinct from [entries]
  /// being empty: an inactive/dismissed token renders nothing (matching
  /// [SuggestionPanel]'s own empty collapse), while an ACTIVE token with no
  /// entries yet must still say something — a still-loading or genuinely
  /// no-match search rendering nothing would look identical to the panel
  /// simply not being open.
  final bool visible;

  /// True while the `file:find` backing [entries] is in flight for the
  /// CURRENT query — distinguishes "still searching" from "searched, no
  /// matches" while [entries] is empty either way.
  final bool loading;

  /// Set when the search itself failed (a killed or timed-out engine, a
  /// dropped reply). [entries] is empty in that case too, which is why the
  /// third state has to be carried rather than inferred. The detail is for the
  /// log, not the user.
  final String? error;

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();
    if (entries.isEmpty) {
      if (error != null && !loading) {
        return const _StatusRow(
          text: "Couldn't search files. Keep typing to try again.",
          isError: true,
        );
      }
      return loading
          ? const _StatusRow(text: 'Searching…', loading: true)
          : const _StatusRow(text: 'No matching files');
    }
    return SuggestionPanel<FileMention>(
      items: entries,
      selectedIndex: selectedIndex,
      onPick: onPick,
      rowBuilder: (context, e, selected) {
        final colors = CarbonTheme.of(context).colors;
        final style = CarbonTheme.of(context).typography.code;
        // The trailing '/' is the directory marker — no icons in v1. The
        // directory prefix recedes so the name is what the eye lands on.
        final full = e.isDir ? '${e.path}/' : e.path;
        final nameStart =
            full.lastIndexOf('/', e.isDir ? full.length - 2 : full.length) + 1;
        return Text.rich(
          TextSpan(
            children: [
              if (nameStart > 0)
                TextSpan(
                  text: full.substring(0, nameStart),
                  style: style.copyWith(
                    color: selected ? colors.textSecondary : colors.textHelper,
                  ),
                ),
              TextSpan(
                text: full.substring(nameStart),
                style: style.copyWith(color: colors.textPrimary),
              ),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
      },
    );
  }
}

/// A single-line, non-interactive row matching [SuggestionPanel]'s chrome —
/// used only for the loading/no-match/error states, which have no item to
/// select or tap.
class _StatusRow extends StatelessWidget {
  const _StatusRow({
    required this.text,
    this.loading = false,
    this.isError = false,
  });

  final String text;
  final bool loading;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    return SuggestionSurface(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: suggestionRowExtent(context)),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: CarbonSpacing.spacing04,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: loading
                ? CarbonInlineLoading(
                    status: CarbonInlineLoadingStatus.active,
                    description: text,
                  )
                : isError
                ? Row(
                    children: [
                      CarbonIcon(
                        CarbonIcons.errorFilled,
                        size: theme.iconSize,
                        color: colors.supportError,
                      ),
                      const SizedBox(width: CarbonSpacing.spacing03),
                      Expanded(
                        child: Text(
                          text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.helper.copyWith(
                            color: colors.textError,
                          ),
                        ),
                      ),
                    ],
                  )
                : Text(
                    text,
                    style: theme.typography.helper.copyWith(
                      color: colors.textHelper,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
