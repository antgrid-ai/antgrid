import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:re_editor/re_editor.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/file_tree_models.dart';
import '../providers/providers.dart';
import '../util/ab_log.dart';
import '../util/detached.dart';
import 'carbon_code_style.dart';
import 'carbon_empty_state.dart';
import 'carbon_send_to_agent_button.dart';
import 'code_syntax.dart';
import 'file_download.dart';
import 'send_capture_to_agent.dart';
import 'send_to_agent_comment.dart';
import 'viewer_header.dart';
import 'viewer_support.dart';
import 'wheel_scroll.dart';

/// A widget that displays file content with syntax highlighting,
/// loading states, and error handling.
class FileContentViewer extends ConsumerStatefulWidget {
  final FileContent? fileContent;
  final bool isLoading;
  final String? selectedFilePath;
  final bool fileWasModified;
  final VoidCallback? onRefreshContent;
  final VoidCallback? onClose;
  final int? searchLine;
  final String? searchQuery;

  /// When non-null, the header shows a button to return to a rendered preview
  /// (used by markdown/svg viewers in source mode).
  final VoidCallback? onShowPreview;

  const FileContentViewer({
    super.key,
    this.fileContent,
    this.isLoading = false,
    this.selectedFilePath,
    this.fileWasModified = false,
    this.onRefreshContent,
    this.onClose,
    this.searchLine,
    this.searchQuery,
    this.onShowPreview,
  });

  @override
  ConsumerState<FileContentViewer> createState() => _FileContentViewerState();
}

class _FileContentViewerState extends ConsumerState<FileContentViewer>
    with SingleTickerProviderStateMixin {
  /// The build that shows an error runs again; the log wants it once.
  String? _loggedError;
  CodeLineEditingController? _controller;
  CodeScrollController? _scrollController;
  CodeFindController? _findController;
  String? _loadedContent;
  bool _hasSelection = false;
  int? _lastScrolledLine;

  /// The line a jump landed on, tinted so the eye finds it after the scroll;
  /// the next pointer press in the editor clears it.
  int? _markedLine;

  /// The gutter's feed of where each visible line is drawn, captured from
  /// `indicatorBuilder` — the only place re_editor hands it out.
  CodeIndicatorValueNotifier? _lineLayout;
  bool _editorReady = false;
  bool _editorReadyScheduled = false;
  int _syncGeneration = 0;
  Timer? _editorReadyTimer;
  bool _showSearch = false;
  // Escape closes the bar even with a query typed; CarbonSearch alone would
  // spend the first Escape clearing it and ignore the second.
  late final FocusNode _searchFocusNode = FocusNode(onKeyEvent: _onSearchKey);

  /// Anchors the follow-up comment popover under [CarbonSendToAgentButton] instead
  /// of the window's centre — see [showSendToAgentComment]'s `anchorLink`.
  final LayerLink _sendToAgentLink = LayerLink();

  // Edge auto-scroll
  late final Ticker _scrollTicker;
  Duration _lastTick = Duration.zero;
  Offset? _dragPosition;
  CodeLineSelection? _dragStartSelection;
  Size _editorSize = Size.zero;
  static const _edgeZone = 40.0;
  static const _maxSpeed = 1200.0; // px/s at edge

  /// Detects when re_editor's highlight isolate finishes by checking for
  /// colored child spans. Only schedules one callback per layout pass.
  TextSpan _onSpanBuild({
    required BuildContext context,
    required int index,
    required CodeLine codeLine,
    required TextSpan textSpan,
    required TextStyle style,
  }) {
    if (!_editorReady &&
        !_editorReadyScheduled &&
        textSpan.children != null &&
        textSpan.children!.isNotEmpty) {
      _editorReadyScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_editorReady) setState(() => _editorReady = true);
      });
    }
    return textSpan;
  }

  void _onSelectionChanged() {
    final hasSelection =
        _controller != null && !_controller!.selection.isCollapsed;
    if (hasSelection != _hasSelection) {
      setState(() => _hasSelection = hasSelection);
    }
  }

  void _syncController() {
    final text = widget.fileContent?.content;
    if (text == _loadedContent) return;
    _loadedContent = text;
    _controller?.removeListener(_onSelectionChanged);
    _findController?.dispose();
    _controller?.dispose();
    _scrollController?.dispose();
    if (text != null) {
      _controller = CodeLineEditingController(
        codeLines: text.codeLines,
        spanBuilder: _onSpanBuild,
      );
      _controller!.addListener(_onSelectionChanged);
      _findController = CodeFindController(_controller!);
    } else {
      _controller = null;
      _findController = null;
    }
    _scrollController = text != null ? CodeScrollController() : null;
    _hasSelection = false;
    _lastScrolledLine = null;
    _markedLine = null;
    // Keep editor hidden until the highlight isolate finishes (detected via
    // _onSpanBuild). For files without a known language, show immediately.
    // Fallback timeout ensures the editor is always revealed even if the
    // spanBuilder never sees highlighted children (e.g. empty files).
    _editorReady =
        text == null || codeLanguageForPath(widget.fileContent?.path) == null;
    _editorReadyScheduled = false;
    if (!_editorReady) {
      final generation = ++_syncGeneration;
      _editorReadyTimer?.cancel();
      _editorReadyTimer = Timer(const Duration(seconds: 2), () {
        if (mounted && generation == _syncGeneration && !_editorReady) {
          setState(() => _editorReady = true);
        }
      });
    }
    final line = widget.searchLine;
    if (text != null && line != null) {
      _lastScrolledLine = line;
      _scrollToSearchLine(line);
    }
    _applySearchHighlight();
  }

  void _applySearchHighlight() {
    final query = widget.searchQuery;
    if (_findController == null || query == null || query.isEmpty) {
      // Clear any existing highlights.
      if (_findController?.value != null) {
        _findController!.close();
      }
      return;
    }
    // Programmatically trigger the find. We must set a non-null value first
    // so that _onFindPatternChanged (the listener) doesn't bail out.
    _findController!.value = CodeFindValue(
      option: CodeFindOption(
        pattern: query,
        caseSensitive: false,
        regex: false,
      ),
      replaceMode: false,
    );
    _findController!.findInputController.text = query;
  }

  void _scrollToSearchLine(int line) {
    _markedLine = line;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final sc = _scrollController?.verticalScroller;
      if (!mounted || sc == null || !sc.hasClients) return;
      final viewportHeight = sc.position.viewportDimension;
      final lineHeight = CarbonCodeStyle.of(
        context,
      ).lineHeight(MediaQuery.textScalerOf(context));
      final offset = (line - 1) * lineHeight - (viewportHeight / 2) + lineHeight;
      sc.animateTo(
        offset.clamp(sc.position.minScrollExtent, sc.position.maxScrollExtent),
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    });
  }

  /// Routed through [sendCaptureToAgent] — see the same doc on
  /// `TerminalViewWrapper._onSendToAgent` for why this no longer resolves a
  /// terminal service and sends by hand.
  Future<void> _onSendToAgent() async {
    final controller = _controller;
    if (controller == null) return;
    final text = controller.selectedText;
    if (text.isEmpty) return;

    final fileName = viewerBasename(widget.fileContent?.path ?? 'unknown');
    final sourceLabel = '[from file: $fileName]';
    final message = await showSendToAgentComment(
      context: context,
      selectedText: text,
      sourceLabel: sourceLabel,
      anchorLink: _sendToAgentLink,
    );

    if (message == null || !mounted) return;
    final sent = await sendCaptureToAgent(
      context: context,
      container: ref.container,
      text: message,
    );
    if (!sent || !mounted) return;
    controller.cancelSelection();
    setState(() => _hasSelection = false);
  }

  @override
  void initState() {
    super.initState();
    _scrollTicker = createTicker(_onScrollTick);
    _syncController();
  }

  @override
  void didUpdateWidget(covariant FileContentViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncController();
    // Scroll when searchLine changes and content is already loaded.
    final line = widget.searchLine;
    if (line != null && line != _lastScrolledLine && _loadedContent != null) {
      _lastScrolledLine = line;
      _scrollToSearchLine(line);
    }
    // Update highlight when searchQuery changes.
    if (widget.searchQuery != oldWidget.searchQuery) {
      _applySearchHighlight();
    }
  }

  KeyEventResult _onSearchKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent && _showSearch) _toggleSearch();
    return KeyEventResult.handled;
  }

  void _toggleSearch() {
    setState(() {
      _showSearch = !_showSearch;
      if (_showSearch) {
        // findMode() seeds a non-null CodeFindValue (and autofills from a
        // single-line selection); without it, CodeFindController.value stays
        // null and its findInputController listener no-ops on every
        // keystroke, so typing into the field never actually searched.
        _findController?.findMode();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _searchFocusNode.requestFocus();
        });
      } else {
        _findController?.close();
      }
    });
  }

  @override
  void dispose() {
    _editorReadyTimer?.cancel();
    _searchFocusNode.dispose();
    _scrollTicker.dispose();
    _controller?.removeListener(_onSelectionChanged);
    _findController?.dispose();
    _controller?.dispose();
    _scrollController?.dispose();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent event) {
    _dragStartSelection = _controller?.selection;
    if (_markedLine != null) setState(() => _markedLine = null);
  }

  /// A band over [_markedLine], placed from re_editor's own record of where
  /// that line is drawn, so it sits exactly on the text and follows scrolling
  /// with no line-height arithmetic of its own to drift.
  Widget _buildLineMark(int line, CodeIndicatorValueNotifier layout) {
    return Positioned.fill(
      child: IgnorePointer(
        child: CustomPaint(
          painter: _LineMarkPainter(
            layout: layout,
            lineIndex: line - 1,
            color: CarbonTheme.of(
              context,
            ).colors.interactive.withValues(alpha: 0.18),
          ),
        ),
      ),
    );
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!event.down || event.buttons == 0) return;
    // Edge auto-scroll is for a SELECTION drag reaching past the viewport —
    // never for a plain pan. Reading a long line means dragging sideways
    // across it, and near the top or bottom that put the drag inside the edge
    // zone: the file scrolled vertically under a gesture that asked to go
    // sideways. A selection drag is the one that CHANGES the selection, so
    // that (not merely having one, which survives from an earlier select) is
    // what arms this.
    if (!_isSelectionDrag) {
      _onPointerUp(event);
      return;
    }
    _dragPosition = event.localPosition;
    if (!_scrollTicker.isActive) {
      _lastTick = Duration.zero;
      _scrollTicker.start();
    }
  }

  bool get _isSelectionDrag {
    final selection = _controller?.selection;
    return selection != null &&
        !selection.isCollapsed &&
        selection != _dragStartSelection;
  }

  void _onPointerUp(PointerEvent event) {
    _dragPosition = null;
    if (_scrollTicker.isActive) _scrollTicker.stop();
  }

  void _onScrollTick(Duration elapsed) {
    final pos = _dragPosition;
    final sc = _scrollController;
    if (pos == null || sc == null) return;

    final dt = _lastTick == Duration.zero
        ? 1 / 60
        : (elapsed - _lastTick).inMicroseconds / Duration.microsecondsPerSecond;
    _lastTick = elapsed;

    final vy = _edgeSpeed(pos.dy, _editorSize.height);
    final vx = _edgeSpeed(pos.dx, _editorSize.width);

    if (vy == 0 && vx == 0) {
      _scrollTicker.stop();
      return;
    }

    if (vy != 0) {
      _jumpScroller(sc.verticalScroller, vy * dt);
    }
    if (vx != 0) {
      _jumpScroller(sc.horizontalScroller, vx * dt);
    }
  }

  static void _jumpScroller(ScrollController sc, double delta) {
    if (!sc.hasClients) return;
    final pos = sc.position;
    sc.jumpTo(
      (pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent),
    );
  }

  /// Returns scroll speed in px/s. Negative = toward start, positive = toward end.
  /// Quadratic ramp: speed grows with square of penetration into edge zone.
  static double _edgeSpeed(double pos, double extent) {
    if (pos < _edgeZone) {
      final t = ((_edgeZone - pos) / _edgeZone).clamp(0.0, 1.0);
      return -_maxSpeed * t * t;
    }
    final far = extent - _edgeZone;
    if (pos > far) {
      final t = ((pos - far) / _edgeZone).clamp(0.0, 1.0);
      return _maxSpeed * t * t;
    }
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isLoading) {
      return const ViewerLoadingState();
    }

    if (widget.fileContent == null) {
      return const CarbonEmptyState(
        icon: CarbonIcons.document,
        heading: 'Select a file to view',
      );
    }

    final content = widget.fileContent!;

    if (content.error != null) {
      return _buildError(content.error!);
    }

    final theme = CarbonTheme.of(context);
    final colors = theme.colors;

    if (_controller == null) {
      return Center(
        child: Text(
          'No content',
          style: theme.typography.body.copyWith(color: colors.textSecondary),
        ),
      );
    }

    final lang = codeLanguageForPath(content.path);
    final codeStyle = CarbonCodeStyle.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(content),
        if (_showSearch) _buildSearchBar(),
        if (widget.fileWasModified)
          ViewerModifiedBanner(onRefresh: widget.onRefreshContent),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              _editorSize = constraints.biggest;
              final agentTab = ref.watch(agentTerminalProvider);
              final showSendButton = _hasSelection && agentTab != null;
              return Stack(
                children: [
                  Visibility(
                    visible: _editorReady,
                    maintainState: true,
                    maintainAnimation: true,
                    maintainSize: true,
                    child: Listener(
                      onPointerDown: _onPointerDown,
                      onPointerMove: _onPointerMove,
                      onPointerUp: _onPointerUp,
                      onPointerCancel: _onPointerUp,
                      child: CodeEditor(
                        controller: _controller,
                        scrollController: _scrollController,
                        findController: _findController,
                        readOnly: true,
                        wordWrap: false,
                        showCursorWhenReadOnly: true,
                        // re_editor's default keeps only the vertical thumb
                        // pinned; its horizontal one fades out, hiding that a
                        // long line runs off screen.
                        scrollbarBuilder: (context, child, details) {
                          final horizontal =
                              details.direction == AxisDirection.right;
                          return RawScrollbar(
                            controller: horizontal
                                ? _scrollController!.horizontalScroller
                                : _scrollController!.verticalScroller,
                            scrollbarOrientation: horizontal
                                ? ScrollbarOrientation.bottom
                                : ScrollbarOrientation.right,
                            thumbVisibility: true,
                            thickness: CarbonSpacing.spacing03,
                            crossAxisMargin: CarbonSpacing.spacing01,
                            thumbColor: colors.borderStrong01,
                            child: child,
                          );
                        },
                        style: CodeEditorStyle(
                          fontSize: codeStyle.text.fontSize,
                          fontFamily: codeStyle.text.fontFamily,
                          fontFamilyFallback: codeStyle.text.fontFamilyFallback,
                          fontHeight: codeStyle.text.height,
                          textColor: colors.textPrimary,
                          hintTextColor: colors.textPlaceholder,
                          backgroundColor: colors.background,
                          selectionColor: colors.highlight,
                          cursorColor: colors.textPrimary,
                          codeTheme: lang != null
                              ? CodeHighlightTheme(
                                  languages: {
                                    lang.key: CodeHighlightThemeMode(
                                      mode: lang.mode,
                                    ),
                                  },
                                  theme: codeStyle.highlightTheme,
                                )
                              : null,
                        ),
                        indicatorBuilder:
                            (
                              context,
                              editingController,
                              chunkController,
                              notifier,
                            ) {
                              if (!identical(notifier, _lineLayout)) {
                                _lineLayout = notifier;
                                WidgetsBinding.instance.addPostFrameCallback((
                                  _,
                                ) {
                                  if (mounted) setState(() {});
                                });
                              }
                              // The gutter is built inside the editor's
                              // VERTICAL scrollable but outside its
                              // horizontal one, so a sideways scroll landing
                              // on it has only the vertical axis to go to
                              // and drags the file up or down instead. This
                              // listener is a descendant of that scrollable,
                              // which is the only place a pointer signal can
                              // be taken from it — see [claimSidewaysScroll].
                              return Listener(
                                onPointerSignal: (e) => claimSidewaysScroll(
                                  e,
                                  _scrollController?.horizontalScroller,
                                ),
                                child: DefaultCodeLineNumber(
                                  controller: editingController,
                                  notifier: notifier,
                                ),
                              );
                            },
                        chunkAnalyzer: const DefaultCodeChunkAnalyzer(),
                      ),
                    ),
                  ),
                  if (_editorReady &&
                      _markedLine != null &&
                      _lineLayout != null)
                    _buildLineMark(_markedLine!, _lineLayout!),
                  if (!_editorReady)
                    ColoredBox(
                      color: colors.background,
                      child: const ViewerLoadingState(),
                    ),
                  if (showSendButton)
                    CarbonSendToAgentButton(
                      link: _sendToAgentLink,
                      onPressed: () => detached(
                        'FileContentViewer',
                        'send to agent failed',
                        _onSendToAgent,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildHeader(FileContent content) {
    final embedded = ViewerChrome.embeddedIn(context);
    return ViewerToolbar(
      children: [
        if (embedded)
          const Spacer()
        else
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: ViewerPathBreadcrumb(path: content.path),
            ),
          ),
        ViewerIconButton(
          icon: CarbonIcons.search,
          label: 'Search in file',
          selected: _showSearch,
          onPressed: _toggleSearch,
        ),
        if (widget.onShowPreview != null)
          ViewerIconButton(
            icon: CarbonIcons.view,
            label: 'Show preview',
            onPressed: widget.onShowPreview,
          ),
        if (!embedded) FileDownloadButton(content: content),
        if (!embedded)
          ViewerIconButton(
            icon: CarbonIcons.close,
            label: 'Close file',
            onPressed: widget.onClose,
          ),
      ],
    );
  }

  Widget _buildSearchBar() {
    final fc = _findController;
    if (fc == null) return const SizedBox.shrink();

    return ViewerToolbar(
      children: [
        Expanded(
          child: CarbonSearch(
            controller: fc.findInputController,
            focusNode: _searchFocusNode,
            placeholder: 'Find…',
            semanticLabel: 'Find in file',
            // No onChanged needed — CodeFindController already listens
            // to its own findInputController and triggers search internally.
            onSubmitted: (_) => fc.nextMatch(),
          ),
        ),
        ValueListenableBuilder<CodeFindValue?>(
          valueListenable: fc,
          builder: (context, value, _) {
            final theme = CarbonTheme.of(context);
            final result = value?.result;
            final hasQuery = (value?.option.pattern ?? '').isNotEmpty;
            final matches = result?.matches.length ?? 0;
            final empty = matches == 0;
            final text = !empty
                ? '${result!.index + 1}/$matches'
                : hasQuery
                ? '0/0'
                : '';
            return ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: CarbonSpacing.spacing09 + CarbonSpacing.spacing03,
              ),
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: theme.typography.helper.copyWith(
                  color: empty && hasQuery
                      ? theme.colors.textError
                      : theme.colors.textSecondary,
                ),
              ),
            );
          },
        ),
        ViewerIconButton(
          icon: CarbonIcons.chevronUp,
          label: 'Previous match',
          onPressed: () => fc.previousMatch(),
        ),
        ViewerIconButton(
          icon: CarbonIcons.chevronDown,
          label: 'Next match',
          onPressed: () => fc.nextMatch(),
        ),
        ViewerIconButton(
          icon: CarbonIcons.close,
          label: 'Close search',
          onPressed: _toggleSearch,
        ),
      ],
    );
  }

  Widget _buildError(String error) {
    final errorLower = error.toLowerCase();
    if (errorLower.contains('not found') || errorLower.contains('deleted')) {
      return ViewerDeletedState(onClose: widget.onClose);
    }
    if (_loggedError != error) {
      _loggedError = error;
      AbLog.warn('FileContentViewer', 'read failed', fields: {'error': error});
    }
    return ViewerErrorNotice(message: _readFailureCopy(error));
  }
}

/// A read failure arrives as text alone, so the known ones are matched on it
/// (`readFile` in `bridge/src/file-tree.ts`).
String _readFailureCopy(String error) {
  if (error.startsWith('File too large')) {
    return 'This file is too large to show here. Open it on the machine that '
        'has it.';
  }
  return switch (error) {
    'Path traversal denied' =>
      "This file is outside the project, so it can't be opened here.",
    'Symbolic links are not followed' =>
      'This is a symbolic link. Open the file it points to instead.',
    'Not a file' => "This isn't a file, so there's nothing to show.",
    'Permission denied' =>
      "Antgrid isn't allowed to read this file. Change its permissions, then "
          'open it again.',
    _ => "Couldn't open this file. Try opening it again.",
  };
}

/// Paints rather than rebuilds on a layout change: re_editor publishes line
/// positions from inside its own layout pass, where scheduling a build is an
/// error, while a repaint is not.
class _LineMarkPainter extends CustomPainter {
  _LineMarkPainter({
    required this.layout,
    required this.lineIndex,
    required this.color,
  }) : super(repaint: layout);

  final CodeIndicatorValueNotifier layout;
  final int lineIndex;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paragraph = layout.value?.paragraphs
        .where((p) => p.index == lineIndex)
        .firstOrNull;
    if (paragraph == null) return;
    canvas.drawRect(
      Rect.fromLTWH(0, paragraph.top, size.width, paragraph.height),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_LineMarkPainter old) =>
      old.layout != layout || old.lineIndex != lineIndex || old.color != color;
}
