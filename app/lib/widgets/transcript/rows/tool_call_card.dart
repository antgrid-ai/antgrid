import 'dart:convert';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../models/agent_event.dart';
import '../../carbon_diff_stat.dart';
import '../diff_view.dart';
import '../selection/block_source.dart';
import '../selection/transcript_selection_scope.dart';
import '../transcript_carbon_kit.dart';
import '../tool_display.dart';
import '../transcript_rows.dart';

const _kTerminalTailLines = 40;
const _kRawJsonClip = 4096;

class ToolCallCard extends StatefulWidget {
  final ToolCallRowData data;
  final int rowIndex;
  final bool expanded;

  /// Whether this item is one of the session's live background tasks, per the
  /// advertised agent:background-tasks list — the only thing that knows. It is
  /// not readable off the item: codex stamps a pid on every unified-exec
  /// command, foreground ones included, and cannot tell background from
  /// foreground until a turn ends with the process still alive.
  final bool isBackground;
  final VoidCallback onToggle;

  /// Opens a checkout-relative path (a diff block's [ToolContent.path]) in the
  /// context panel's file viewer — any type the viewer supports, images
  /// included, since it routes through the same file-open path as every other
  /// file-explorer selection. Null on a surface with no context panel to open
  /// it in.
  final void Function(String path)? onOpenPath;
  const ToolCallCard({
    super.key,
    required this.data,
    required this.rowIndex,
    required this.expanded,
    required this.isBackground,
    required this.onToggle,
    this.onOpenPath,
  });

  @override
  State<ToolCallCard> createState() => _ToolCallCardState();
}

class _ToolCallCardState extends State<ToolCallCard> {
  bool _showAllOutput = false;
  final _expandedJson = <String>{};
  // computeLineDiff is O(n·m) and the list rebuilds on every state emission;
  // cache per content object so an expanded card never re-diffs per frame.
  final _diffCache = <ToolContent, List<DiffLine>>{};
  // Same lifetime and pruning as [_diffCache]. A settled block keeps its
  // identity across state emissions, so an expanded card re-rendered by another
  // item's stream reuses its split and its encode instead of redoing them every
  // frame. JSON is keyed by label and hits only on the identical value.
  final _terminalCache =
      <ToolContent, ({bool showAll, int lineCount, bool truncated, String visible})>{};
  final _jsonCache = <String, ({Object value, String pretty})>{};
  // Keyed by the identity of the rawInput it was derived from, so a settled
  // card does not rebuild the residual map on every state emission.
  ({Object source, Map<String, Object?> residual})? _residualCache;

  @override
  Widget build(BuildContext context) {
    final colors = CarbonTheme.of(context).colors;
    final item = widget.data.item;
    final hasBody = _hasBody(item);
    final failed = item.error != null || item.status == 'error';
    final showBody = (widget.expanded && hasBody) || item.error != null;
    final status = failed ? 'error' : (item.status ?? '');
    final headerSpan = toolHeaderSpan(context, item, failed: failed);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TranscriptDisclosureRow(
          expanded: hasBody ? showBody : null,
          onTap: hasBody && item.error == null ? widget.onToggle : null,
          leading: CarbonIcon(_icon(item)),
          title: headerSpan != null
              ? Text.rich(
                  headerSpan,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                )
              : Text(
                  item.title ?? item.toolKind ?? 'tool',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: transcriptToolDataStyle(
                    context,
                  ).copyWith(color: failed ? colors.textError : null),
                ),
          trailing: [
            if (widget.isBackground)
              const CarbonTag(label: 'Background', size: CarbonTagSize.small),
            if (TranscriptStatusIcon.wordOf(status) != null)
              TranscriptStatusIcon(status),
          ],
        ),
        if (showBody) _body(context, item),
      ],
    );
  }

  bool _hasBody(AgentItem item) =>
      (item.content?.isNotEmpty ?? false) ||
      item.rawInput != null ||
      item.rawOutput != null;

  Widget _body(BuildContext context, AgentItem item) {
    final theme = CarbonTheme.of(context);
    final children = <Widget>[];

    // The service replaces ToolContent objects per delta, so cache entries keyed
    // by an old block's identity would never be reused and never freed. Drop any
    // that aren't in the current content list to bound the cache to live blocks.
    final live = item.content ?? const <ToolContent>[];
    _diffCache.removeWhere((block, _) => !live.contains(block));
    _terminalCache.removeWhere((block, _) => !live.contains(block));

    var blockIndex = 0;
    SelectableBlock wrap(BlockSource Function() src, Widget child) =>
        SelectableBlock(
          order: widget.rowIndex * 1000 + blockIndex++,
          sourceBuilder: src,
          child: child,
        );

    final command = _shellCommand(item);
    if (command != null) {
      final input = item.rawInput as Map;
      final description = input['description'];
      final cwd = input['cwd'];
      if (description is String && description.isNotEmpty) {
        children.add(
          wrap(
            () => plainTextSource(description),
            Text(description, style: transcriptHelperStyle(context)),
          ),
        );
      }
      children.add(
        wrap(
          () => codeSource(
            _jsonVisible('command', command, raw: true),
            language: 'sh',
          ),
          _json(
            context,
            'command',
            command,
            raw: true,
            note: cwd is String && cwd.isNotEmpty ? cwd : null,
          ),
        ),
      );
    }

    // Wrapped like every other body block so a cross-block copy carries the
    // error text in Markdown/HTML too, not just the plain-text native path.
    if (item.error != null) {
      final message = item.error!.message;
      children.add(
        wrap(
          () => plainTextSource(message),
          Text(
            message,
            style: transcriptDataStyle(
              context,
            ).copyWith(color: theme.colors.textError),
          ),
        ),
      );
    }

    for (final block in item.content ?? const <ToolContent>[]) {
      switch (block.type) {
        case 'terminal':
          // Source = the visible tail (recomputed at copy time, so expanding
          // "Show all" widens the copy too); the widget renders that same tail.
          children.add(
            wrap(
              () => codeSource(_terminalTail(block).visible),
              _terminal(context, block),
            ),
          );
        case 'diff':
          children.add(
            wrap(
              () => diffSource(
                _diffCache.putIfAbsent(block, () => diffLinesFor(block)),
              ),
              _diff(context, block),
            ),
          );
        case 'text':
          final txt = block.text ?? '';
          children.add(
            wrap(
              () => codeSource(txt),
              Text(txt, style: transcriptDataStyle(context)),
            ),
          );
      }
    }
    final input = command != null ? _residualInput(item) : item.rawInput;
    if (input != null) {
      children.add(
        wrap(
          () => codeSource(_jsonVisible('input', input), language: 'json'),
          _json(context, 'input', input),
        ),
      );
    }
    if (item.rawOutput != null) {
      children.add(
        wrap(
          () => codeSource(
            _jsonVisible('output', item.rawOutput!),
            language: 'json',
          ),
          _json(context, 'output', item.rawOutput!),
        ),
      );
    }

    // Starts at the title's left edge: row padding, the kind icon and its gap.
    return Padding(
      padding: const EdgeInsetsDirectional.only(
        start: CarbonSpacing.spacing03 * 2 + TranscriptDisclosureRow.iconSlot,
      ),
      child: TranscriptBand(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(height: CarbonSpacing.spacing03),
              children[i],
            ],
          ],
        ),
      ),
    );
  }

  // Gated on toolKind so an MCP tool that happens to take a `command` argument
  // keeps rendering as JSON.
  String? _shellCommand(AgentItem item) {
    if (item.toolKind != 'shell') return null;
    final input = item.rawInput;
    if (input is! Map) return null;
    final command = input['command'];
    return command is String && command.isNotEmpty ? command : null;
  }

  // What the command block does not already show; null when nothing is left.
  Map<String, Object?>? _residualInput(AgentItem item) {
    final source = item.rawInput;
    if (source is! Map) return null;
    var hit = _residualCache;
    if (hit == null || !identical(hit.source, source)) {
      hit = (
        source: source,
        residual: {
          for (final e in source.entries)
            if (e.key != 'command' &&
                e.key != 'cwd' &&
                e.key != 'description')
              e.key as String: e.value,
        },
      );
      _residualCache = hit;
    }
    return hit.residual.isEmpty ? null : hit.residual;
  }

  // Visible tail = exactly what the widget renders; drives both the on-screen
  // Text and the copy source so selection copy and the screen stay in lockstep.
  ({bool showAll, int lineCount, bool truncated, String visible}) _terminalTail(
    ToolContent block,
  ) {
    final hit = _terminalCache[block];
    if (hit != null && hit.showAll == _showAllOutput) return hit;
    final data = block.data ?? '';
    final lines = data.split('\n');
    final truncated = !_showAllOutput && lines.length > _kTerminalTailLines;
    return _terminalCache[block] = (
      showAll: _showAllOutput,
      lineCount: lines.length,
      truncated: truncated,
      visible: truncated
          ? lines.sublist(lines.length - _kTerminalTailLines).join('\n')
          : data,
    );
  }

  Widget _showAllLink(String label, VoidCallback onPressed) =>
      SelectionContainer.disabled(
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: CarbonLink(
            label: label,
            size: CarbonLinkSize.small,
            onPressed: onPressed,
          ),
        ),
      );

  Widget _terminal(BuildContext context, ToolContent block) {
    final tail = _terminalTail(block);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (tail.truncated)
          _showAllLink(
            'Show all (${tail.lineCount} lines)',
            () => setState(() => _showAllOutput = true),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Text(tail.visible, style: transcriptDataStyle(context)),
        ),
      ],
    );
  }

  Widget _diff(BuildContext context, ToolContent block) {
    final lines = _diffCache.putIfAbsent(block, () => diffLinesFor(block));
    var adds = 0, dels = 0;
    for (final l in lines) {
      if (l.op == DiffOp.add) adds++;
      if (l.op == DiffOp.del) dels++;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectionContainer.disabled(
          child: Row(
            spacing: CarbonSpacing.spacing03,
            children: [
              if (block.path != null)
                Expanded(child: _diffPathLabel(context, block.path!))
              else
                const Spacer(),
              CarbonDiffStat(additions: adds, deletions: dels),
            ],
          ),
        ),
        const SizedBox(height: CarbonSpacing.spacing02),
        DiffView(lines: lines),
      ],
    );
  }

  // Plain secondary text when nothing above wired [ToolCallCard.onOpenPath]
  // (no context panel on this surface): a link that goes nowhere would only
  // promise an action.
  Widget _diffPathLabel(BuildContext context, String path) {
    final onOpenPath = widget.onOpenPath;
    if (onOpenPath == null) {
      final theme = CarbonTheme.of(context);
      return Text(
        path,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.typography.helper.copyWith(
          color: theme.colors.textSecondary,
        ),
      );
    }
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: CarbonLink(
        label: path,
        size: CarbonLinkSize.small,
        onPressed: () => onOpenPath(path),
      ),
    );
  }

  String _prettyJson(String label, Object value, {bool raw = false}) {
    if (raw && value is String) return value;
    final hit = _jsonCache[label];
    if (hit != null && identical(hit.value, value)) return hit.pretty;
    String pretty;
    try {
      pretty = const JsonEncoder.withIndent('  ').convert(value);
    } catch (_) {
      pretty = value.toString();
    }
    _jsonCache[label] = (value: value, pretty: pretty);
    return pretty;
  }

  // Visible (possibly clipped) JSON = what the widget renders; drives the copy
  // source so selection copy matches the screen. Reads _expandedJson so a
  // "Show all" expansion widens the copy at copy time.
  String _jsonVisible(String label, Object value, {bool raw = false}) =>
      _clipJson(label, _prettyJson(label, value, raw: raw));

  String _clipJson(String label, String pretty) {
    final clipped =
        pretty.length > _kRawJsonClip && !_expandedJson.contains(label);
    return clipped ? pretty.substring(0, _kRawJsonClip) : pretty;
  }

  Widget _json(
    BuildContext context,
    String label,
    Object value, {
    bool raw = false,
    String? note,
  }) {
    final pretty = _prettyJson(label, value, raw: raw);
    final visible = _clipJson(label, pretty);
    final clipped = visible.length < pretty.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectionContainer.disabled(
          child: Row(
            children: [
              Text(label, style: transcriptHelperStyle(context)),
              if (note != null)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: CarbonSpacing.spacing03,
                    ),
                    child: Text(
                      'in $note',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: transcriptHelperStyle(context),
                    ),
                  ),
                )
              else
                const Spacer(),
              CarbonButton.iconOnly(
                icon: const CarbonIcon(CarbonIcons.copy),
                semanticLabel: 'Copy',
                kind: CarbonButtonKind.ghost,
                size: CarbonButtonSize.small,
                onPressed: () => Clipboard.setData(ClipboardData(text: pretty)),
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Text(visible, style: transcriptDataStyle(context)),
        ),
        if (clipped)
          _showAllLink(
            'Show all (${pretty.length} chars)',
            () => setState(() => _expandedJson.add(label)),
          ),
      ],
    );
  }

  // The action first, so the same action reads the same whichever backend's
  // toolKind it arrived under (a codex `cat` is a read, not a terminal).
  CarbonIcons _icon(AgentItem item) => switch (item.display?.action) {
    'read' ||
    'edit' ||
    'write' ||
    'create' ||
    'delete' ||
    'move' ||
    'view' => CarbonIcons.document,
    'list' || 'search' => CarbonIcons.search,
    'call' => CarbonIcons.serverDns,
    'run' => CarbonIcons.terminal,
    _ => _kindIcon(item.toolKind),
  };

  CarbonIcons _kindIcon(String? toolKind) => switch (toolKind) {
    'edit' => CarbonIcons.document,
    'read' => CarbonIcons.document,
    'mcp' => CarbonIcons.serverDns,
    'search' => CarbonIcons.search,
    _ => CarbonIcons.terminal,
  };
}
