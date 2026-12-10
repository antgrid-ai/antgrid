import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../models/ab_message.dart' show GitFileStatusEntry;
import 'carbon_confirm.dart';
import 'carbon_diff_stat.dart';
import 'git_change_list.dart' show GitPathTitle, gitPathParts;
import 'git_status_color.dart';

/// What the user chose when asked whether untracked files join a commit.
enum GitNewFilesChoice { editsOnly, includeAll }

const int _maxListed = 5;

/// Asks before "Commit all" sweeps in files git is not tracking yet: a scratch
/// or log file committed by accident is the costly mistake this guards.
///
/// Null means cancel. The secondary action is "Commit edits only" when there
/// are tracked edits to fall back to, otherwise a plain Cancel (a Carbon
/// confirmation always needs one).
Future<GitNewFilesChoice?> confirmIncludeNewFiles(
  BuildContext context, {
  required List<GitFileStatusEntry> untracked,
  required bool hasEdits,
}) {
  return showCarbonConfirmModal<GitNewFilesChoice>(
    context,
    builder: (modalContext) {
      final one = untracked.length == 1;
      void answer(GitNewFilesChoice? choice) =>
          Navigator.of(modalContext).pop(choice);
      return CarbonModal.confirmation(
        title: one
            ? 'Include 1 new file?'
            : 'Include ${untracked.length} new files?',
        body: _Body(untracked: untracked, one: one),
        secondary: hasEdits
            ? CarbonModalAction(
                label: 'Commit edits only',
                onPressed: () => answer(GitNewFilesChoice.editsOnly),
              )
            : CarbonModalAction(label: 'Cancel', onPressed: () => answer(null)),
        primary: CarbonModalAction(
          label: 'Include and commit',
          onPressed: () => answer(GitNewFilesChoice.includeAll),
        ),
      );
    },
  );
}

class _Body extends StatelessWidget {
  const _Body({required this.untracked, required this.one});

  final List<GitFileStatusEntry> untracked;
  final bool one;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final type = theme.typography;
    final shown = untracked.take(_maxListed).toList();
    final more = untracked.length - shown.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          one
              ? "Git isn't tracking it yet. Check it isn't a scratch or log file."
              : "Git isn't tracking them yet. Check they aren't scratch or log files.",
          style: type.body.copyWith(color: colors.textPrimary),
        ),
        const SizedBox(height: CarbonSpacing.spacing05),
        ColoredBox(
          color: colors.background,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: CarbonSpacing.spacing04,
              vertical: CarbonSpacing.spacing03,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final e in shown) _FileLine(entry: e),
                if (more > 0)
                  Padding(
                    padding: const EdgeInsets.only(
                      top: CarbonSpacing.spacing02,
                    ),
                    child: Text(
                      'and $more more',
                      style: type.helper.copyWith(color: colors.textHelper),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _FileLine extends StatelessWidget {
  const _FileLine({required this.entry});

  final GitFileStatusEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final (:name, :folder) = gitPathParts(entry.path);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing02),
      child: Row(
        children: [
          SizedBox(
            width: theme.iconSize,
            child: Text(
              entry.status,
              style: theme.typography.code.copyWith(
                color: gitStatusColor(theme.colors, entry.status),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: CarbonSpacing.spacing03),
          Expanded(
            child: GitPathTitle(name: name, folder: folder),
          ),
          const SizedBox(width: CarbonSpacing.spacing03),
          CarbonDiffStat(
            additions: entry.additions,
            deletions: entry.deletions,
          ),
        ],
      ),
    );
  }
}
