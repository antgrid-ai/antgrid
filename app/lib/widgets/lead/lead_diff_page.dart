import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_tasks_tab.dart';
import '../../models/lead_state.dart';
import '../../providers/lead_changes.dart';
import '../carbon_diff_stat.dart';
import '../diff_viewer.dart';
import 'lead_changed_files.dart';

/// How far one press of an arrow key scrolls the diff.
const double _kLineScroll = CarbonSpacing.spacing09;

/// One changed file's diff, over the task's page in the Tasks tab.
class LeadDiffPage extends ConsumerStatefulWidget {
  const LeadDiffPage({
    super.key,
    required this.sessionId,
    required this.taskId,
    required this.fileId,
    required this.focusNode,
  });

  final String sessionId;
  final String taskId;
  final String fileId;

  /// Lets the tab move keyboard focus onto the page.
  final FocusNode focusNode;

  @override
  ConsumerState<LeadDiffPage> createState() => _LeadDiffPageState();
}

class _LeadDiffPageState extends ConsumerState<LeadDiffPage> {
  final ScrollController _vertical = ScrollController();
  final ScrollController _horizontal = ScrollController();

  @override
  void dispose() {
    _vertical.dispose();
    _horizontal.dispose();
    super.dispose();
  }

  VoidCallback _scroll(
    ScrollController controller,
    double Function(ScrollPosition p) to,
  ) => () {
    if (!controller.hasClients) return;
    final p = controller.position;
    controller.jumpTo(to(p).clamp(p.minScrollExtent, p.maxScrollExtent));
  };

  @override
  Widget build(BuildContext context) {
    final LeadDiffPage(:sessionId, :taskId, :fileId, :focusNode) = widget;
    final t = CarbonTheme.of(context);
    final key = (taskId: taskId, fileId: fileId);
    final list = ref.watch(leadChangesProvider(taskId)).value;
    final files = list?.files ?? const <LeadChangedFile>[];
    final diff = ref.watch(leadChangeDiffProvider(key));
    final index = files.indexWhere((f) => f.id == fileId);
    final file = index < 0 ? null : files[index];
    final read = diff.value;
    final path = file?.path ?? read?.path ?? '';
    final (:name, :folder) = leadPathParts(path);
    final old = file?.oldPath ?? read?.oldPath;
    final tab = ref.read(leadTasksTabProvider(sessionId).notifier);
    final quiet = t.typography.helper.copyWith(color: t.colors.textSecondary);
    final rule = BorderSide(color: t.borderSubtle(CarbonLayer.of(context)));
    const inset = EdgeInsets.symmetric(horizontal: CarbonSpacing.spacing05);

    Widget body() {
      final retry = diff.hasError
          ? LeadChangesFailureView(
              error: diff.error,
              fileLeft: list != null && file == null,
              onRetry: () => ref.invalidate(leadChangeDiffProvider(key)),
            )
          : null;
      final busy = diff.isLoading && (read == null || diff.hasError);
      const loading = CarbonInlineLoading(
        status: CarbonInlineLoadingStatus.active,
        description: kLeadDiffLoading,
      );
      if (read == null) {
        return Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.all(CarbonSpacing.spacing05),
            child: busy ? loading : retry,
          ),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A failed re-read keeps the diff already on screen.
          if (busy || retry != null)
            Padding(padding: inset, child: busy ? loading : retry),
          if (read.truncated)
            Padding(
              padding: inset.copyWith(
                top: CarbonSpacing.spacing03,
                bottom: CarbonSpacing.spacing03,
              ),
              child: Text(kLeadDiffCut, style: quiet),
            ),
          Expanded(
            child: DiffViewer(
              vertical: _vertical,
              horizontal: _horizontal,
              path: path,
              diff: read.diff,
              additions: file?.additions ?? 0,
              deletions: file?.deletions ?? 0,
              emptyHeading: old == null
                  ? kLeadDiffNoLines
                  : kLeadDiffRenamedOnly,
            ),
          ),
        ],
      );
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): tab.closeFile,
        const SingleActivator(LogicalKeyboardKey.arrowDown): _scroll(
          _vertical,
          (p) => p.pixels + _kLineScroll,
        ),
        const SingleActivator(LogicalKeyboardKey.arrowUp): _scroll(
          _vertical,
          (p) => p.pixels - _kLineScroll,
        ),
        const SingleActivator(LogicalKeyboardKey.pageDown): _scroll(
          _vertical,
          (p) => p.pixels + p.viewportDimension * 0.8,
        ),
        const SingleActivator(LogicalKeyboardKey.pageUp): _scroll(
          _vertical,
          (p) => p.pixels - p.viewportDimension * 0.8,
        ),
        const SingleActivator(LogicalKeyboardKey.home): _scroll(
          _vertical,
          (p) => p.minScrollExtent,
        ),
        const SingleActivator(LogicalKeyboardKey.end): _scroll(
          _vertical,
          (p) => p.maxScrollExtent,
        ),
        const SingleActivator(LogicalKeyboardKey.arrowRight): _scroll(
          _horizontal,
          (p) => p.pixels + _kLineScroll,
        ),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): _scroll(
          _horizontal,
          (p) => p.pixels - _kLineScroll,
        ),
      },
      child: Focus(
        focusNode: focusNode,
        skipTraversal: true,
        child: Semantics(
          container: true,
          label: leadDiffAria(name),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(border: Border(bottom: rule)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(
                        left: CarbonSpacing.spacing05,
                        right: CarbonSpacing.spacing03,
                        top: CarbonSpacing.spacing03,
                      ),
                      child: Row(
                        children: [
                          CarbonButton.iconOnly(
                            icon: const CarbonIcon(CarbonIcons.arrowLeft),
                            semanticLabel: kLeadBackToTask,
                            kind: CarbonButtonKind.ghost,
                            onPressed: tab.closeFile,
                          ),
                          const SizedBox(width: CarbonSpacing.spacing02),
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: t.typography.headingLarge.copyWith(
                                  color: t.colors.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: inset.copyWith(
                        top: CarbonSpacing.spacing02,
                        bottom: CarbonSpacing.spacing03,
                      ),
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        spacing: CarbonSpacing.spacing03,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // The header does not scroll, so no path may
                              // push the diff off a small screen.
                              for (final line in [
                                ?folder,
                                if (old != null) leadRenamedFrom(old),
                              ])
                                Text(
                                  line,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: quiet,
                                ),
                            ],
                          ),
                          if (file != null)
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: CarbonDiffStat(
                                additions: file.additions,
                                deletions: file.deletions,
                                size: CarbonDiffStatSize.medium,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(child: body()),
              if (file != null)
                DecoratedBox(
                  decoration: BoxDecoration(border: Border(top: rule)),
                  child: Padding(
                    padding: const EdgeInsets.only(
                      left: CarbonSpacing.spacing05,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            leadFileOf(index + 1, files.length),
                            style: t.typography.body.copyWith(
                              color: t.colors.textSecondary,
                            ),
                          ),
                        ),
                        CarbonButton(
                          label: kLeadNextFile,
                          kind: CarbonButtonKind.ghost,
                          icon: const CarbonIcon(CarbonIcons.arrowRight),
                          // On the last file focus would fall to Back, where
                          // the next Enter closes the diff.
                          focusableWhenDisabled: true,
                          onPressed: index + 1 < files.length
                              ? () => tab.openFile(files[index + 1].id)
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
