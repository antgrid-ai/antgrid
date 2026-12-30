import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_tasks_tab.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../providers/lead_changes.dart';
import '../carbon_diff_stat.dart';
import '../carbon_disclosure_button.dart';
import '../git_change_list.dart' show GitPathTitle, GitStatusLetter;
import '../git_status_color.dart';
import 'lead_answer_section.dart' show LeadSectionHeading;
import 'lead_row_press.dart';

/// How many files show before the rest are asked for.
const int _kShown = 4;

/// A file's name and the folder it is in, null at the root.
({String name, String? folder}) leadPathParts(String path) {
  final slash = path.lastIndexOf('/');
  return slash < 0
      ? (name: path, folder: null)
      : (name: path.substring(slash + 1), folder: path.substring(0, slash));
}

/// The files a task's agents changed; pressing one opens its diff over the
/// page. Shown only for a task known to have changed something.
class LeadChangedFiles extends ConsumerStatefulWidget {
  const LeadChangedFiles({
    super.key,
    required this.sessionId,
    required this.taskId,
    required this.changes,
    this.openFileId,
    this.rowFocus,
  });

  final String sessionId;
  final String taskId;

  /// The counts the task carries, which head the section before the list is in.
  final LeadTaskChanges changes;

  /// The file whose diff covers the page.
  final String? openFileId;

  /// Kept on the row of the file opened last, so focus can return to it.
  final FocusNode? rowFocus;

  @override
  ConsumerState<LeadChangedFiles> createState() => _LeadChangedFilesState();
}

class _LeadChangedFilesState extends ConsumerState<LeadChangedFiles> {
  bool _all = false;
  late String? _opened = widget.openFileId;

  @override
  void didUpdateWidget(LeadChangedFiles oldWidget) {
    super.didUpdateWidget(oldWidget);
    _opened = widget.openFileId ?? _opened;
    if (oldWidget.openFileId == null || widget.openFileId != null) return;
    // The diff's Next file can end on a row that is still folded away.
    final files = ref.read(leadChangesProvider(widget.taskId)).value?.files;
    final index = files?.indexWhere((f) => f.id == _opened) ?? -1;
    if (index >= _kShown) _all = true;
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final quiet = t.typography.body.copyWith(color: t.colors.textSecondary);
    final list = ref.watch(leadChangesProvider(widget.taskId));
    final found = list.value;
    final files = found?.files ?? const <LeadChangedFile>[];
    final more = files.length - _kShown;
    final shown = _all || more <= 0 ? files : files.sublist(0, _kShown);
    final error = list.error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: CarbonSpacing.spacing03,
          children: [
            const LeadSectionHeading(kLeadChangedFilesHeading),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: CarbonDiffStat(
                additions: found?.additions ?? widget.changes.additions,
                deletions: found?.deletions ?? widget.changes.deletions,
                size: CarbonDiffStatSize.medium,
              ),
            ),
          ],
        ),
        const SizedBox(height: CarbonSpacing.spacing02),
        for (final f in shown)
          _FileRow(
            key: ValueKey(f.id),
            file: f,
            focusNode: f.id == _opened ? widget.rowFocus : null,
            onPressed: () => ref
                .read(leadTasksTabProvider(widget.sessionId).notifier)
                .openFile(f.id),
          ),
        if (more > 0)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CarbonDisclosureButton(
              label: _all ? kLeadShowLess : leadShowMoreFiles(more),
              open: _all,
              onPressed: () => setState(() => _all = !_all),
            ),
          ),
        if (found != null && found.notListed > 0)
          Text(leadFilesNotListed(found.notListed), style: quiet),
        // A reload behind a list already shown stays quiet unless the last one
        // failed.
        if (list.isLoading && (found == null || list.hasError))
          const CarbonInlineLoading(
            status: CarbonInlineLoadingStatus.active,
            description: kLeadChangesLoading,
          )
        else if (list.hasError)
          LeadChangesFailureView(
            error: error,
            onRetry: () => ref.invalidate(leadChangesProvider(widget.taskId)),
          ),
      ],
    );
  }
}

/// Why changes did not load, with a retry where asking again can help.
class LeadChangesFailureView extends StatelessWidget {
  const LeadChangesFailureView({
    super.key,
    required this.error,
    required this.onRetry,
    this.fileLeft = false,
  });

  final Object? error;

  /// The task's list is there and only this file is not in it.
  final bool fileLeft;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final error = this.error;
    final outcome = error is LeadChangesFailure ? error.outcome : null;
    final text = fileLeft && error is LeadChangesFailure && error.notFound
        ? kLeadFileLeftChanges
        : leadOutcomeErrorText(outcome);
    if (error is LeadChangesFailure && error.gone) {
      return Text(
        text,
        style: t.typography.body.copyWith(color: t.colors.textSecondary),
      );
    }
    return CarbonInlineLoading(
      status: CarbonInlineLoadingStatus.error,
      description: text,
      retryLabel: kLeadRetry,
      onRetry: onRetry,
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    super.key,
    required this.file,
    required this.focusNode,
    required this.onPressed,
  });

  final LeadChangedFile file;
  final FocusNode? focusNode;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final (:name, :folder) = leadPathParts(file.path);
    final old = file.oldPath;
    final renamed = old == null ? null : leadRenamedFrom(old);
    final counts = CarbonDiffStat.describe(file.additions, file.deletions);
    // The helper colour is too faint on the row's hover and pressed fills.
    final helper = t.typography.helper.copyWith(color: t.colors.textSecondary);
    return CarbonInteraction(
      focusNode: focusNode,
      onPressed: onPressed,
      label: [
        name,
        ?folder,
        ?renamed,
        gitStatusWord(file.status),
        if (file.binary) kLeadFileBinary else if (counts.isNotEmpty) counts,
      ].join(', '),
      excludeChildSemantics: true,
      builder: (context, s, child) => LeadRowSurface(
        fill: leadRowFill(context, s),
        focusVisible: s.focusVisible,
        child: child!,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: t.controlHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: CarbonSpacing.spacing02,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                GitStatusLetter(file.status),
                const SizedBox(width: CarbonSpacing.spacing03),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GitPathTitle(
                        name: name,
                        folder: folder,
                        folderColor: t.colors.textSecondary,
                        deleted: file.status == 'D',
                      ),
                      if (renamed != null)
                        Text(
                          renamed,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: helper,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
                // Long counts at large text must not take the name's room.
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * 0.4,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: file.binary
                        ? Text(kLeadFileBinary, style: helper)
                        : CarbonDiffStat(
                            additions: file.additions,
                            deletions: file.deletions,
                            size: t.isTouch
                                ? CarbonDiffStatSize.medium
                                : CarbonDiffStatSize.small,
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
