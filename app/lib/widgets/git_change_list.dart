import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart'
    show RefreshIndicator, RefreshIndicatorStatus;
import 'package:flutter/widgets.dart';

import '../models/ab_message.dart' show GitFileStatusEntry;
import '../models/git_status_index.dart';
import '../util/detached.dart';
import 'carbon_diff_stat.dart';
import 'carbon_status_dot.dart';
import 'copy_path.dart';
import 'git_status_color.dart';

/// One changed path, split once rather than on every row build.
typedef _ChangeRow = ({String path, String name, String? folder});

/// Conflicts sort to the FRONT, so a top-down read reaches every one first.
/// The rest go case-insensitively by path, which keeps a folder's files
/// together now that no folder row groups them.
///
/// Each row's path is the change path VERBATIM: a row looks its entries up by
/// that string and every action hands it straight back to git, and git's own
/// `dir/` for an untracked directory it did not walk into would not survive
/// being rebuilt from segments.
List<_ChangeRow> _flattenChanges(
  Map<String, List<GitFileStatusEntry>> entriesByPath,
) {
  final conflicted = {
    for (final MapEntry(:key, :value) in entriesByPath.entries)
      if (value.any((e) => e.status == '!')) key,
  };
  final paths = entriesByPath.keys.toList()
    ..sort((a, b) {
      final byConflict =
          (conflicted.contains(a) ? 0 : 1) - (conflicted.contains(b) ? 0 : 1);
      if (byConflict != 0) return byConflict;
      final byName = a.toLowerCase().compareTo(b.toLowerCase());
      // Case-only twins: lowercase first, as the Files tab orders them, and
      // never arrival order — the sort is not stable.
      return byName != 0 ? byName : b.compareTo(a);
    });
  return [
    for (final path in paths)
      // Empty segments dropped: a leading slash, and the trailing one git puts
      // on an untracked directory it did not walk into.
      if (path.split('/').where((s) => s.isNotEmpty).toList() case [
        ...final dirs,
        final name,
      ])
        (
          path: path,
          name: name,
          folder: dirs.isEmpty ? null : dirs.join('/'),
        ),
  ];
}

/// [path]'s file name and the folder holding it, null at the root. Empty
/// segments are dropped, as [_flattenChanges] drops them.
({String name, String? folder}) gitPathParts(String path) {
  final segments = path.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return (name: path, folder: null);
  return (
    name: segments.last,
    folder: segments.length == 1
        ? null
        : segments.sublist(0, segments.length - 1).join('/'),
  );
}

/// A changed path as one line, name first and its folder dimmed after it, so
/// a path too long for the row ellipsizes the folder and never the file name.
class GitPathTitle extends StatelessWidget {
  const GitPathTitle({
    super.key,
    required this.name,
    required this.folder,
    this.folderColor,
    this.deleted = false,
  });

  final String name;
  final String? folder;

  /// Defaults to the helper colour.
  final Color? folderColor;

  /// Strikes the name through, as a deleted file reads in the Changes list.
  final bool deleted;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final type = theme.typography;
    final folder = this.folder;
    return Text.rich(
      TextSpan(
        text: name,
        style: type.body.copyWith(
          color: colors.textPrimary,
          decoration: deleted ? TextDecoration.lineThrough : null,
        ),
        children: [
          if (folder != null)
            TextSpan(
              text: '  $folder',
              style: type.helper.copyWith(
                color: folderColor ?? colors.textHelper,
              ),
            ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// Closes whichever row's swipe tray is open. The panel calls this when the
/// list scrolls: the row a tray belongs to slides away under the finger
/// otherwise.
void closeOpenGitSwipeTray() => _openTray.value = null;

/// The header of a foldable section: a chevron, the name and an optional
/// plain count, then the section's bulk actions as ghost icon buttons on the
/// right.
class GitSectionHeader extends StatelessWidget {
  const GitSectionHeader({
    super.key,
    required this.label,
    required this.expanded,
    required this.onToggle,
    this.count,
    this.actions = const <Widget>[],
  });

  final String label;
  final bool expanded;
  final VoidCallback onToggle;

  /// Rendered verbatim, so a paginated list can say `50+`.
  final String? count;

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final type = theme.typography;
    final count = this.count;
    final title = Flexible(
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: type.helper.copyWith(
          color: colors.textSecondary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    final countText = count == null
        ? null
        : Padding(
            padding: const EdgeInsetsDirectional.only(
              start: CarbonSpacing.spacing03,
            ),
            child: Text(
              count,
              maxLines: 1,
              style: type.helper.copyWith(color: colors.textHelper),
            ),
          );
    final spoken = count == null ? label : '$label, $count';
    final toggle = CarbonInteraction(
      onPressed: onToggle,
      button: true,
      label: spoken,
      excludeChildSemantics: true,
      builder: (context, state, _) => CarbonFocusRing(
        visible: state.focusVisible,
        child: ColoredBox(
          color: state.pressed
              ? colors.backgroundActive
              : state.hovered
              ? colors.backgroundHover
              : colors.background.withValues(alpha: 0),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: theme.minTarget),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: CarbonSpacing.spacing05,
              ),
              child: Row(
                children: [
                  CarbonIcon(
                    expanded
                        ? CarbonIcons.chevronDown
                        : CarbonIcons.chevronRight,
                    color: colors.textHelper,
                  ),
                  const SizedBox(width: CarbonSpacing.spacing03),
                  title,
                  ?countText,
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return Semantics(
      expanded: expanded,
      container: true,
      child: Row(
        children: [
          Expanded(child: toggle),
          for (final action in actions) action,
          if (actions.isNotEmpty)
            const SizedBox(width: CarbonSpacing.spacing02),
        ],
      ),
    );
  }
}

/// A ghost icon button for a section header or row.
class GitIconAction extends StatelessWidget {
  const GitIconAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final CarbonIcons icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return CarbonButton.iconOnly(
      icon: CarbonIcon(icon),
      semanticLabel: label,
      onPressed: onPressed,
      size: CarbonButtonSize.small,
    );
  }
}

/// The rows of one change group (Staged or Changes) as a headless sliver list,
/// so the panel's own header sits above it and the whole
/// column scrolls as one sliver list.
class GitChangeGroupSliver extends StatelessWidget {
  const GitChangeGroupSliver({
    super.key,
    required this.index,
    required this.selectedPath,
    required this.onOpen,
    required this.onStage,
    required this.onUnstage,
    required this.onDiscard,
    required this.onResolve,
    this.peekFirstRow = false,
    this.onPeeked,
  });

  /// This group's half of the status — see [GitStatusIndex.staged].
  final GitStatusIndex index;
  final String? selectedPath;
  final ValueChanged<String> onOpen;
  final ValueChanged<String> onStage;
  final ValueChanged<String> onUnstage;
  final ValueChanged<String> onDiscard;
  final ValueChanged<String> onResolve;

  /// Teaches the swipe gesture by opening the first row's tray once; only the
  /// row at index 0 ever receives it, and only a touch row has a tray.
  final bool peekFirstRow;

  /// Called when the first row's peek has actually run.
  final VoidCallback? onPeeked;

  @override
  Widget build(BuildContext context) {
    final rows = _flattenChanges(index.byPath);
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (context, i) {
        final row = rows[i];
        return _GitChangeRow(
          key: ValueKey(row.path),
          path: row.path,
          name: row.name,
          folder: row.folder,
          entries: index.byPath[row.path] ?? const [],
          selected: row.path == selectedPath,
          onOpen: onOpen,
          onStage: onStage,
          onUnstage: onUnstage,
          onDiscard: onDiscard,
          onResolve: onResolve,
          peek: i == 0 && peekFirstRow,
          onPeeked: i == 0 ? onPeeked : null,
        );
      },
    );
  }
}

/// The one-letter git status of a file, in its status colour.
class GitStatusLetter extends StatelessWidget {
  const GitStatusLetter(this.status, {super.key});

  final String status;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    return SizedBox(
      width: theme.iconSize,
      child: Text(
        status,
        textAlign: TextAlign.center,
        style: theme.typography.code.copyWith(
          color: gitStatusColor(theme.colors, status),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// One file in a change list or an expanded commit: a status letter, the path
/// title and a trailing mark, with [hoverActions] taking the mark's place while
/// the pointer or keyboard focus is on the row, or a persistent [menu] after it.
///
/// Hand-rolled instead of a contained-list row because that row always draws a
/// hairline, and this list is separated by space alone. The actions are a
/// sibling of the press target, never inside it, so the target can exclude its
/// own semantics while the actions stay readable to a screen reader.
class GitFileRow extends StatefulWidget {
  const GitFileRow({
    super.key,
    required this.status,
    required this.name,
    this.folder,
    this.subtitle,
    required this.additions,
    required this.deletions,
    this.conflict = false,
    this.selected = false,
    this.onPressed,
    this.hoverActions = const <Widget>[],
    this.menu,
    this.tooltip,
    this.indent = 0,
  });

  final String status;
  final String name;
  final String? folder;

  /// A second line under the title, such as the path a rename came from.
  final String? subtitle;
  final int additions;
  final int deletions;
  final bool conflict;
  final bool selected;
  final VoidCallback? onPressed;
  final List<Widget> hoverActions;

  /// An always-visible control at the trailing edge, for touch rows, which have
  /// no hover to reveal [hoverActions].
  final Widget? menu;
  final String? tooltip;
  final double indent;

  @override
  State<GitFileRow> createState() => _GitFileRowState();
}

/// The width a row's menu button takes. Its end inset puts the dots under the
/// section header's action icons.
double _menuSlotWidth(CarbonThemeData theme) =>
    theme.minTarget + CarbonSpacing.spacing02;

/// Text scale past which a row with a menu moves its diff stat under the name:
/// beside it, the two would leave each other no legible width on a phone.
const double _stackedStatTextScale = 1.3;

/// The most of a menu row its diff stat may take before it scales down.
const double _maxMarkFraction = 0.4;

class _GitFileRowState extends State<GitFileRow> {
  bool _hovered = false;
  bool _focusWithin = false;
  bool _pressed = false;

  void _set(VoidCallback change) {
    if (mounted) setState(change);
  }

  /// Everything the row draws, since its content is excluded from semantics.
  String _spokenName() {
    final folder = widget.folder ?? '';
    return [
      widget.name,
      if (folder.isNotEmpty) folder,
      ?widget.subtitle,
      if (widget.conflict)
        gitStatusWord('!')
      else if (widget.status.isNotEmpty)
        gitStatusWord(widget.status),
      if (_hasStat)
        CarbonDiffStat.describe(widget.additions, widget.deletions),
    ].join(', ');
  }

  /// Whether [_mark] is a line count rather than a dot.
  bool get _hasStat =>
      !widget.conflict && (widget.additions > 0 || widget.deletions > 0);

  Widget _mark(CarbonThemeData theme) {
    final colors = theme.colors;
    if (widget.conflict) {
      return CarbonStatusDot(
        color: colors.supportError,
        size: theme.iconSize / 2,
      );
    }
    if (widget.additions == 0 && widget.deletions == 0) {
      // A pure rename or a mode-only change: nothing to count in lines.
      return CarbonStatusDot(
        color: colors.supportWarning,
        size: theme.iconSize / 2,
      );
    }
    return CarbonDiffStat(
      additions: widget.additions,
      deletions: widget.deletions,
      size: theme.isTouch
          ? CarbonDiffStatSize.medium
          : CarbonDiffStatSize.small,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.menu == null) return _buildRow(context, double.infinity);
    return LayoutBuilder(
      builder: (context, constraints) =>
          _buildRow(context, constraints.maxWidth * _maxMarkFraction),
    );
  }

  Widget _buildRow(BuildContext context, double maxMarkWidth) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final type = theme.typography;
    final touch = theme.isTouch;
    final menu = widget.menu;
    final stacked =
        menu != null &&
        _hasStat &&
        MediaQuery.textScalerOf(context).scale(1) > _stackedStatTextScale;
    final hasActions = !touch && widget.hoverActions.isNotEmpty;
    final show = hasActions && (_hovered || _focusWithin);
    final subtitle = widget.subtitle;
    final tooltip = widget.tooltip;

    Widget target = CarbonInteraction(
      onPressed: widget.onPressed,
      onPressedChange: (v) => _set(() => _pressed = v),
      button: true,
      selected: widget.selected,
      label: _spokenName(),
      excludeChildSemantics: true,
      // The size and start inset live in the builder so the press target is
      // the whole row, not just the text.
      builder: (context, state, _) => ConstrainedBox(
        constraints: BoxConstraints(minHeight: theme.minTarget),
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: CarbonSpacing.spacing05 + widget.indent,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: CarbonFocusRing(
              visible: state.focusVisible,
              child: Row(
          children: [
            GitStatusLetter(widget.status),
            const SizedBox(width: CarbonSpacing.spacing03),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  GitPathTitle(
                    name: widget.name,
                    folder: widget.folder,
                    deleted: widget.status == 'D',
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.helper.copyWith(color: colors.textHelper),
                    ),
                  if (stacked)
                    FittedBox(fit: BoxFit.scaleDown, child: _mark(theme)),
                ],
              ),
            ),
            const SizedBox(width: CarbonSpacing.spacing03),
          ],
        ),
            ),
          ),
        ),
      ),
    );
    if (!touch && tooltip != null) {
      target = CarbonTooltip(message: tooltip, child: target);
    }

    Widget mark = _mark(theme);
    if (menu != null) {
      mark = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxMarkWidth),
        child: FittedBox(fit: BoxFit.scaleDown, child: mark),
      );
    }
    final restMark = ExcludeSemantics(
      child: Visibility(
        visible: !show,
        maintainSize: true,
        maintainState: true,
        maintainAnimation: true,
        child: mark,
      ),
    );

    final fill = _pressed
        ? colors.backgroundActive
        : _hovered
        ? (widget.selected
              ? colors.backgroundSelectedHover
              : colors.backgroundHover)
        : widget.selected
        ? colors.backgroundSelected
        : colors.background.withValues(alpha: 0);

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (v) => _set(() => _focusWithin = v),
      child: MouseRegion(
        onEnter: (_) => _set(() => _hovered = true),
        onExit: (_) => _set(() => _hovered = false),
        child: ColoredBox(
          color: fill,
          child: Row(
            children: [
              Expanded(child: target),
              // Marks are part of the row: a tap on the trailing cell, its end
              // inset included, is a tap on the row.
              if (!stacked) GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: widget.onPressed,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: theme.minTarget),
                  child: Padding(
                    padding: EdgeInsetsDirectional.only(
                      end: menu == null ? CarbonSpacing.spacing05 : 0,
                    ),
                    child: Stack(
                      alignment: AlignmentDirectional.centerEnd,
                      children: [
                        restMark,
                        if (hasActions)
                          Visibility(
                            visible: show,
                            maintainSize: true,
                            maintainState: true,
                            maintainAnimation: true,
                            maintainSemantics: true,
                            maintainFocusability: true,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: widget.hoverActions,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              if (menu != null)
                SizedBox(
                  width: _menuSlotWidth(theme),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: menu,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GitChangeRow extends StatefulWidget {
  const _GitChangeRow({
    super.key,
    required this.path,
    required this.name,
    required this.folder,
    required this.entries,
    required this.selected,
    required this.onOpen,
    required this.onStage,
    required this.onUnstage,
    required this.onDiscard,
    required this.onResolve,
    this.peek = false,
    this.onPeeked,
  });

  final String path;
  final String name;
  final String? folder;
  final List<GitFileStatusEntry> entries;
  final bool selected;
  final ValueChanged<String> onOpen;
  final ValueChanged<String> onStage;
  final ValueChanged<String> onUnstage;
  final ValueChanged<String> onDiscard;
  final ValueChanged<String> onResolve;
  final bool peek;
  final VoidCallback? onPeeked;

  @override
  State<_GitChangeRow> createState() => _GitChangeRowState();
}

class _GitChangeRowState extends State<_GitChangeRow> {
  bool _menuOpen = false;

  @override
  Widget build(BuildContext context) {
    final _GitChangeRow(
      :path,
      :name,
      :folder,
      :entries,
      :selected,
      :onOpen,
      :onStage,
      :onUnstage,
      :onDiscard,
      :onResolve,
      :peek,
      :onPeeked,
    ) = widget;
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final touch = theme.isTouch;
    final isConflict = entries.any((e) => e.status == '!');
    final isStaged = entries.any((e) => e.staged);
    final isUnstaged = entries.any((e) => !e.staged);

    // A conflict has nothing safe to stage/unstage/discard — resolving it
    // isn't a "restore to HEAD".
    final onStagePath = (isUnstaged && !isConflict)
        ? () => onStage(path)
        : null;
    final onUnstagePath = isStaged ? () => onUnstage(path) : null;
    // Offered on a STAGED-only row too: Discard means "back to HEAD", and a
    // file whose only change sits in the index is exactly the case where
    // making the user unstage first buys nothing.
    final onDiscardPath = ((isUnstaged || isStaged) && !isConflict)
        ? () => onDiscard(path)
        : null;
    // The only action a conflicted row offers, and the only path out of the
    // state: without it the panel can show a conflict but never clear one.
    final onResolvePath = isConflict ? () => onResolve(path) : null;

    final entry = entries.isEmpty ? null : entries.first;
    final status = entry?.status ?? '';
    final hoverActions = [
      if (onResolvePath != null)
        GitIconAction(
          icon: CarbonIcons.checkmark,
          label: 'Mark resolved',
          onPressed: onResolvePath,
        ),
      if (onDiscardPath != null)
        GitIconAction(
          icon: CarbonIcons.undo,
          label: 'Discard changes',
          onPressed: onDiscardPath,
        ),
      if (onStagePath != null)
        GitIconAction(
          icon: CarbonIcons.add,
          label: 'Stage changes',
          onPressed: onStagePath,
        ),
      if (onUnstagePath != null)
        GitIconAction(
          icon: CarbonIcons.subtract,
          label: 'Unstage changes',
          onPressed: onUnstagePath,
        ),
    ];

    final menuEntries = <CarbonMenuEntry>[
      if (onResolvePath != null)
        CarbonMenuItem(
          label: 'Mark resolved',
          icon: const CarbonIcon(CarbonIcons.checkmark),
          onPressed: onResolvePath,
        ),
      if (onStagePath != null)
        CarbonMenuItem(
          label: 'Stage changes',
          icon: const CarbonIcon(CarbonIcons.add),
          onPressed: onStagePath,
        ),
      if (onUnstagePath != null)
        CarbonMenuItem(
          label: 'Unstage changes',
          icon: const CarbonIcon(CarbonIcons.subtract),
          onPressed: onUnstagePath,
        ),
      if (onDiscardPath != null)
        CarbonMenuItem(
          label: 'Discard changes',
          icon: const CarbonIcon(CarbonIcons.undo),
          kind: CarbonMenuItemKind.danger,
          onPressed: onDiscardPath,
        ),
      if (onResolvePath != null ||
          onStagePath != null ||
          onUnstagePath != null ||
          onDiscardPath != null)
        const CarbonMenuDivider(),
      CarbonMenuItem(
        label: 'Copy path',
        icon: const CarbonIcon(CarbonIcons.copy),
        // The path is project-relative — what an agent prompt or a terminal
        // in the checkout wants, and the one form a remote project can
        // answer too. A void callback discards the future it starts.
        onPressed: () => detached('GitChangeRow', 'copy path failed', () async {
          if (!context.mounted) return;
          await copyPathWithToast(context, path);
        }),
      ),
    ];

    Widget row = GitFileRow(
      status: status,
      name: name,
      folder: folder,
      additions: entry?.additions ?? 0,
      deletions: entry?.deletions ?? 0,
      conflict: isConflict,
      selected: selected,
      tooltip: path,
      hoverActions: hoverActions,
      menu: touch
          ? CarbonOverflowMenu(
              semanticLabel: 'Actions for $name',
              entries: menuEntries,
              onOpenChanged: (open) {
                if (open) closeOpenGitSwipeTray();
                if (mounted) setState(() => _menuOpen = open);
              },
            )
          : null,
      onPressed: () {
        closeOpenGitSwipeTray();
        onOpen(path);
      },
    );

    if (touch) {
      final stageAction = onStagePath ?? onUnstagePath;
      row = _SwipeTray(
        peek: peek,
        onPeeked: onPeeked,
        coveredWidth: _menuSlotWidth(theme),
        menuOpen: _menuOpen,
        actions: [
          // First is the trailing-edge cell and the full-swipe action — the
          // reversible one, never Discard. A conflicted row has only Resolve to
          // put there, and it is NOT reversible from this app: `git reset` on a
          // resolved path leaves a plain " M", it does not restore the unmerged
          // index stages. That is why it confirms before firing.
          if (onResolvePath != null)
            _TrayAction(
              icon: CarbonIcons.checkmark,
              label: 'Resolve',
              color: colors.buttonPrimary,
              onInvoke: onResolvePath,
            ),
          if (stageAction != null)
            _TrayAction(
              icon: onStagePath != null ? CarbonIcons.add : CarbonIcons.subtract,
              label: onStagePath != null ? 'Stage' : 'Unstage',
              color: colors.buttonPrimary,
              onInvoke: stageAction,
            ),
          if (onDiscardPath != null)
            _TrayAction(
              icon: CarbonIcons.undo,
              label: 'Discard',
              color: colors.supportError,
              onInvoke: onDiscardPath,
              destructive: true,
            ),
        ],
        child: row,
      );
    }

    return CarbonContextMenu(entries: menuEntries, child: row);
  }
}

/// A pull-to-refresh whose indicator is a Carbon spinner. The gesture and
/// refresh bookkeeping stay [RefreshIndicator]'s; only its painted spinner is
/// replaced.
class CarbonPullToRefresh extends StatefulWidget {
  const CarbonPullToRefresh({
    super.key,
    required this.onRefresh,
    required this.child,
  });

  final Future<void> Function() onRefresh;
  final Widget child;

  @override
  State<CarbonPullToRefresh> createState() => _CarbonPullToRefreshState();
}

class _CarbonPullToRefreshState extends State<CarbonPullToRefresh> {
  RefreshIndicatorStatus? _status;

  bool get _showing =>
      _status == RefreshIndicatorStatus.armed ||
      _status == RefreshIndicatorStatus.snap ||
      _status == RefreshIndicatorStatus.refresh;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        RefreshIndicator.noSpinner(
          onRefresh: widget.onRefresh,
          onStatusChange: (status) {
            if (mounted) setState(() => _status = status);
          },
          child: widget.child,
        ),
        if (_showing)
          Positioned(
            top: CarbonSpacing.spacing04,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: CarbonSpinner(semanticLabel: 'Refreshing'),
              ),
            ),
          ),
      ],
    );
  }
}

/// One cell of the swipe tray.
class _TrayAction {
  const _TrayAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onInvoke,
    this.destructive = false,
  });

  final CarbonIcons icon;

  /// Painted beside the glyph, and the cell's accessible name. Always
  /// required: a revealed action the user cannot read is a guess.
  final String label;
  final Color color;
  final VoidCallback onInvoke;

  /// Excluded from the full-swipe shortcut. A gesture that runs to the end of
  /// the row is easy to produce by accident — the tray, and whatever
  /// confirmation the action itself raises, stay the only way to reach one.
  final bool destructive;
}

/// The single open tray, app-wide. Two open trays would mean two rows showing
/// actions with only one of them under the thumb.
final ValueNotifier<Object?> _openTray = ValueNotifier<Object?>(null);

/// Fraction of the tray that must be revealed for a release to open it rather
/// than snap back; below it the gesture reads as a slip, not a reach.
const double _openFraction = 0.3;

/// The tray may never take more than this much of the row: what is left has to
/// keep saying which row the actions belong to.
const double _maxTrayFraction = 0.5;

/// Fraction of the ROW a finger must travel for a release to run the first
/// action outright — measured on the raw drag, not the row's displacement,
/// which [_overshootResistance] deliberately holds back.
const double _fullSwipeFraction = 0.6;

/// …and never less than this multiple of the tray, so revealing the actions
/// can never by itself arm the shortcut.
const double _fullSwipeTrayMultiple = 1.35;

/// A row that cannot separate the two gestures by at least this much of itself
/// gets no full-swipe shortcut at all.
const double _fullSwipeHeadroom = 0.9;

/// Leftward velocity (px/s) that opens the tray regardless of distance.
const double _flingVelocity = 700;

/// Past the tray's own width the row keeps moving at this fraction of the
/// finger, so reaching the full-swipe threshold takes real travel.
const double _overshootResistance = 0.5;

/// Reveals [actions] on a LEFTWARD swipe, and only leftward: a rightward swipe
/// dismisses a surface everywhere in this app (the mobile drawer, the agent
/// page's back fling), so a row may not claim it.
///
/// A partial swipe latches the tray open for a tap; a swipe that runs most of
/// the row performs the first action. A release short of [_openFraction]
/// snaps back, a destructive first action never gets the full-swipe shortcut,
/// and an open tray owns the rightward gesture so it can be dismissed.
class _SwipeTray extends StatefulWidget {
  const _SwipeTray({
    required this.actions,
    required this.child,
    required this.coveredWidth,
    required this.menuOpen,
    this.peek = false,
    this.onPeeked,
  });

  /// Width at [child]'s trailing edge, its menu button, that the tray slides
  /// over before it narrows the row: the tray shows the same actions, and the
  /// name needs the room.
  final double coveredWidth;

  /// Whether [child]'s menu is open. A swipe is then swallowed: the tray would
  /// repeat the menu's actions over its button. It is still claimed, so the
  /// pane behind does not page away under the menu.
  final bool menuOpen;

  /// In priority order. The first is rendered at the trailing edge.
  final List<_TrayAction> actions;
  final Widget child;

  /// Opens the tray briefly, once, to show that the row can be swiped.
  final bool peek;

  /// Called after the peek has opened the tray; not called when it was skipped.
  final VoidCallback? onPeeked;

  @override
  State<_SwipeTray> createState() => _SwipeTrayState();
}

class _SwipeTrayState extends State<_SwipeTray>
    with SingleTickerProviderStateMixin {
  final Object _id = Object();

  // Built in initState, never lazily: a `late final` initializer would run for
  // the first time inside dispose() on a row that was never swiped.
  late final AnimationController _settle;

  /// Pixels the row is displaced to the left; never negative.
  double _offset = 0;
  double _settleFrom = 0;
  double _settleTo = 0;

  /// Raw leftward finger travel for the gesture in flight, which the
  /// full-swipe threshold is judged on since [_offset] is held back past the
  /// tray.
  double _travel = 0;

  /// Latched at the start, so a menu that closes mid-drag cannot let the rest
  /// of that drag move the tray.
  bool _dragSwallowed = false;

  /// Last tray width the layout produced, which a post-frame peek needs
  /// because it runs outside the LayoutBuilder.
  double? _extent;
  bool _peeked = false;
  Timer? _peekTimer;

  bool get _isOpen => _offset > 0;

  double _cellWidth(double rowWidth, double nominal) => math.min(
    nominal,
    rowWidth * _maxTrayFraction / widget.actions.length,
  );

  double _trayExtent(double rowWidth, double nominal) =>
      _cellWidth(rowWidth, nominal) * widget.actions.length;

  /// Finger travel that arms the full-swipe shortcut, or null where the row is
  /// too narrow to hold it clear of the tray.
  double? _fullSwipeAt(double rowWidth, double nominal) {
    if (widget.actions.first.destructive) return null;
    final at = math.max(
      rowWidth * _fullSwipeFraction,
      _trayExtent(rowWidth, nominal) * _fullSwipeTrayMultiple,
    );
    return at <= rowWidth * _fullSwipeHeadroom ? at : null;
  }

  @override
  void initState() {
    super.initState();
    _settle = AnimationController(
      vsync: this,
      duration: CarbonMotion.moderate01,
    )..addListener(_onSettleTick);
    _openTray.addListener(_onOpenTrayChanged);
    if (widget.peek) _schedulePeek();
  }

  @override
  void dispose() {
    _peekTimer?.cancel();
    _openTray.removeListener(_onOpenTrayChanged);
    // A row torn down mid-gesture never gets the pointer-up that would release
    // these.
    if (_openTray.value == _id) _openTray.value = null;
    _settle.dispose();
    super.dispose();
  }

  // The row's actions can empty under an open tray (a file turning conflicted
  // drops stage/unstage/discard while its key keeps this State alive); the bare
  // child then has no gesture to close it.
  @override
  void didUpdateWidget(_SwipeTray oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.peek && !oldWidget.peek) _schedulePeek();
    if (widget.actions.isNotEmpty || !_isOpen) return;
    if (_openTray.value == _id) _openTray.value = null;
    _settle.stop();
    _offset = 0;
    _travel = 0;
  }

  void _schedulePeek() {
    if (_peeked) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _runPeek());
  }

  // Through _open/_close rather than a raw animation so the shared open-tray
  // notifier and scroll-to-close still own this tray while it shows.
  void _runPeek() {
    final extent = _extent;
    // Reduced motion skips it unmarked: the hint is an animation, and a
    // person who turned animation off should still get it if they turn it on.
    if (_peeked ||
        !mounted ||
        widget.actions.isEmpty ||
        widget.menuOpen ||
        extent == null ||
        CarbonMotion.reduced(context)) {
      return;
    }
    _peeked = true;
    _open(extent);
    widget.onPeeked?.call();
    _peekTimer = Timer(CarbonMotion.slow02 * 2, _close);
  }

  void _onSettleTick() {
    final t = Curves.easeOutCubic.transform(_settle.value);
    setState(() => _offset = lerpDouble(_settleFrom, _settleTo, t)!);
  }

  void _onOpenTrayChanged() {
    if (_openTray.value == _id) return;
    _peekTimer?.cancel();
    if (_isOpen) _animateTo(0);
  }

  void _animateTo(double target) {
    _settleFrom = _offset;
    _settleTo = target;
    if (CarbonMotion.reduced(context)) {
      _settle.stop();
      setState(() => _offset = target);
      return;
    }
    _settle.forward(from: 0);
  }

  void _close() {
    _peekTimer?.cancel();
    if (_openTray.value == _id) _openTray.value = null;
    _animateTo(0);
  }

  void _open(double extent) {
    _openTray.value = _id;
    _animateTo(extent);
  }

  void _invoke(_TrayAction action) {
    _close();
    action.onInvoke();
  }

  void _onDragStart(DragStartDetails _) {
    _dragSwallowed = widget.menuOpen;
    if (_dragSwallowed) return;
    _peekTimer?.cancel();
    _settle.stop();
    _travel = _offset;
    // Another row's tray is a stale affordance the moment this row is grabbed.
    if (_openTray.value != _id) _openTray.value = null;
  }

  void _onDragUpdate(DragUpdateDetails details, double rowWidth, double cell) {
    if (_dragSwallowed) return;
    final delta = -details.primaryDelta!;
    final tray = _trayExtent(rowWidth, cell);
    final next = _offset > tray && delta > 0
        ? _offset + delta * _overshootResistance
        : _offset + delta;
    setState(() {
      _travel = (_travel + delta).clamp(0.0, rowWidth);
      _offset = next.clamp(0.0, rowWidth);
    });
  }

  void _onDragEnd(DragEndDetails details, double rowWidth, double cell) {
    if (_dragSwallowed) return;
    final velocity = -(details.primaryVelocity ?? 0);
    final fullSwipeAt = _fullSwipeAt(rowWidth, cell);
    if (fullSwipeAt != null && _travel >= fullSwipeAt) {
      _invoke(widget.actions.first);
      return;
    }
    final extent = _trayExtent(rowWidth, cell);
    if (_offset >= extent * _openFraction || velocity >= _flingVelocity) {
      _open(extent);
      return;
    }
    _close();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.actions.isEmpty) return widget.child;
    final theme = CarbonTheme.of(context);
    final nominal = theme.minTarget * 2;

    return LayoutBuilder(
      builder: (context, constraints) {
        final rowWidth = constraints.maxWidth;
        final cellWidth = _cellWidth(rowWidth, nominal);
        final extent = _trayExtent(rowWidth, nominal);
        _extent = extent;
        final fullSwipeAt = _fullSwipeAt(rowWidth, nominal);
        // Armed, so the tray collapses into that one cell: the row has to say
        // which of the two things it is about to do before the finger lifts.
        final fullSwipeArmed = fullSwipeAt != null && _travel >= fullSwipeAt;

        return RawGestureDetector(
          gestures: {
            _LeftwardDragRecognizer:
                GestureRecognizerFactoryWithHandlers<_LeftwardDragRecognizer>(
                  _LeftwardDragRecognizer.new,
                  (r) => r
                    // The device's slop, as GestureDetector and the PageView's
                    // Scrollable both read it. Without it this row waits out
                    // the framework's 18px default while the page accepts at
                    // the device's, so every leftward swipe became a page drag.
                    ..gestureSettings = MediaQuery.maybeGestureSettingsOf(
                      context,
                    )
                    // From the touch, not from where the slop was crossed, so
                    // the row follows the whole of the finger's travel.
                    ..dragStartBehavior = DragStartBehavior.down
                    ..claimsRightward = (() => _isOpen)
                    ..onStart = _onDragStart
                    ..onUpdate = ((d) => _onDragUpdate(d, rowWidth, nominal))
                    ..onEnd = ((d) => _onDragEnd(d, rowWidth, nominal))
                    ..onCancel = _close,
                ),
          },
          child: Stack(
            children: [
              // The tray narrows the row rather than pushing it: a row's name
              // leads it, so sliding the row by a tray that may take half its
              // width pushed the name off screen and left the actions saying
              // nothing about which file they act on. Only past the tray, where
              // a full swipe is committing, does the row itself travel.
              Transform.translate(
                offset: Offset(-math.max(0.0, _offset - extent), 0),
                child: Padding(
                  padding: EdgeInsets.only(
                    right: math.max(
                      0.0,
                      math.min(_offset, extent) - widget.coveredWidth,
                    ),
                  ),
                  child: Stack(
                    children: [
                      widget.child,
                      // An open tray takes the row's own tap: the first tap
                      // after a swipe means "never mind", not "open this file".
                      if (_isOpen)
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _close,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (_offset > 0)
                Positioned(
                  top: 0,
                  bottom: 0,
                  right: 0,
                  width: _offset,
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.centerRight,
                      minWidth: 0,
                      maxWidth: fullSwipeArmed ? _offset : extent,
                      child: Row(
                        children: [
                          for (final action
                              in fullSwipeArmed
                                  ? [widget.actions.first]
                                  : widget.actions.reversed)
                            _TrayCell(
                              action: action,
                              width: fullSwipeArmed ? _offset : cellWidth,
                              onTap: () => _invoke(action),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// A horizontal drag that walks away from a RIGHTWARD start instead of winning
/// it. A plain drag recognizer claims both directions, so a rightward swipe
/// that began on a row was swallowed by a tray that can only open leftward, and
/// the pane swipe that should have taken it never saw it.
class _LeftwardDragRecognizer extends HorizontalDragGestureRecognizer {
  /// Whether a rightward drag is this row's: true only while its tray is open,
  /// where rightward is how the tray is dismissed.
  bool Function() claimsRightward = () => false;

  final Map<int, double> _downX = {};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _downX[event.pointer] = event.position.dx;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent && !claimsRightward()) {
      final startX = _downX[event.pointer];
      // Under the touch slop, so the row gives way before it could ever accept.
      final giveWayAt = computeHitSlop(event.kind, gestureSettings) / 2;
      if (startX != null && event.position.dx - startX > giveWayAt) {
        _downX.remove(event.pointer);
        resolvePointer(event.pointer, GestureDisposition.rejected);
        return;
      }
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _downX.clear();
    super.didStopTrackingLastPointer(pointer);
  }
}

class _TrayCell extends StatelessWidget {
  const _TrayCell({
    required this.action,
    required this.width,
    required this.onTap,
  });

  final _TrayAction action;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    // A cell squeezed by a narrow pane drops to the glyph alone rather than
    // painting a word cut in half. Semantics keeps the name either way.
    final showLabel = width >= theme.minTarget * 1.5;
    return Semantics(
      button: true,
      label: action.label,
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: width,
          color: action.color,
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CarbonIcon(action.icon, color: colors.textOnColor),
              if (showLabel) ...[
                const SizedBox(width: CarbonSpacing.spacing02),
                Flexible(
                  child: Text(
                    action.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.label.copyWith(
                      color: colors.textOnColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
