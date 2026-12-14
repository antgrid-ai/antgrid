import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';
import '../carbon_choice_tile.dart';
import 'transcript_carbon_kit.dart';

/// Share of the panel's available height a preview may claim before the
/// panel's own scroll takes over.
const double _previewHeightFraction = 0.25;

/// What the user has entered for one question. Lives in the panel's state, not
/// the form's, so a permission that takes the slot and later leaves does not
/// cost the user their picks.
class QuestionDraft {
  QuestionDraft({VoidCallback? onFocusChange}) {
    if (onFocusChange != null) {
      otherFocus.addListener(onFocusChange);
      notesFocus.addListener(onFocusChange);
    }
  }

  final Set<String> picks = {};
  bool otherOn = false;
  final TextEditingController other = TextEditingController();
  bool notesOpen = false;
  final TextEditingController notes = TextEditingController();
  final TextEditingController text = TextEditingController();
  bool skipped = false;

  /// The option whose preview is shown while it is hovered or focused.
  String? previewing;
  final FocusNode otherFocus = FocusNode();
  final FocusNode notesFocus = FocusNode();

  bool get fieldFocused => otherFocus.hasFocus || notesFocus.hasFocus;

  void dispose() {
    other.dispose();
    notes.dispose();
    text.dispose();
    otherFocus.dispose();
    notesFocus.dispose();
  }
}

/// One form over the questions of a group: tabs when there are several, one
/// Submit, and the escape hatches (skip, reply instead) the agent offered.
///
/// Only valid inside an `AbCarbonScope`, and inside a bounded-height parent:
/// the body scrolls while the tabs and footer stay put.
class QuestionGroupForm extends StatelessWidget {
  const QuestionGroupForm({
    super.key,
    required this.members,
    required this.drafts,
    required this.currentId,
    required this.onTab,
    required this.onChanged,
    required this.onSubmit,
    required this.replying,
    required this.onReplyMode,
    required this.replyController,
    required this.stacked,
    this.onReply,
    this.onStop,
    this.focusNode,
    this.availableHeight,
  });

  /// Sorted by group index.
  final List<AgentQuestion> members;
  final Map<String, QuestionDraft> drafts;
  final String currentId;
  final ValueChanged<String> onTab;

  /// A draft changed; the owner rebuilds.
  final VoidCallback onChanged;
  final ValueChanged<List<AgentQuestionAnswer>> onSubmit;
  final ValueChanged<String>? onReply;

  /// Cancels the turn. The composer, and its Stop key, is hidden while a
  /// group is open, so the form carries its own.
  final VoidCallback? onStop;
  final bool replying;
  final ValueChanged<bool> onReplyMode;
  final TextEditingController replyController;
  final bool stacked;

  /// Attached to the first focusable control of the current tab so a transcript
  /// marker can pull focus into the form.
  final FocusNode? focusNode;

  /// The panel's height budget, which previews are capped against.
  final double? availableHeight;

  static bool isComplete(AgentQuestion q, QuestionDraft d) {
    if (d.skipped) return true;
    final otherFilled = d.otherOn && d.other.text.trim().isNotEmpty;
    return switch (q.kind) {
      'single_select' || 'multi_select' => d.picks.isNotEmpty || otherFilled,
      _ => d.text.text.trim().isNotEmpty,
    };
  }

  /// Maps a draft onto the wire, sending only the keys the question advertised.
  static AgentQuestionAnswer answerFor(AgentQuestion q, QuestionDraft d) {
    final multi = q.kind == 'multi_select';
    final notes = d.notes.text.trim();
    final note = q.allowNotes && notes.isNotEmpty ? notes : null;
    if (d.skipped && q.allowSkip) {
      return AgentQuestionAnswer(
        questionId: q.questionId,
        answer: multi ? const <String>[] : '',
        notes: note,
        skipped: true,
      );
    }
    final other = d.other.text.trim();
    final otherText = q.allowOther && d.otherOn && other.isNotEmpty
        ? other
        : null;
    final Object answer = switch (q.kind) {
      'single_select' => d.picks.firstOrNull ?? '',
      'multi_select' => [
        for (final o in q.options)
          if (d.picks.contains(o.id)) o.id,
      ],
      _ => d.text.text.trim(),
    };
    final selectable = q.kind == 'single_select' || multi;
    return AgentQuestionAnswer(
      questionId: q.questionId,
      answer: answer,
      other: selectable ? otherText : null,
      notes: note,
    );
  }

  QuestionDraft _draft(AgentQuestion q) => drafts[q.questionId]!;

  AgentQuestion get _current =>
      members.firstWhere((m) => m.questionId == currentId);

  bool get _allComplete => members.every((m) => isComplete(m, _draft(m)));

  bool _hasPreviews(AgentQuestion q) =>
      q.options.any((o) => (o.preview ?? '').isNotEmpty);

  void _submitAll() =>
      onSubmit([for (final m in members) answerFor(m, _draft(m))]);

  void _skipAll() => onSubmit([
    for (final m in members)
      AgentQuestionAnswer(
        questionId: m.questionId,
        answer: m.kind == 'multi_select' ? const <String>[] : '',
        skipped: true,
      ),
  ]);

  /// Moves to the next member still unanswered after [from], wrapping around.
  void _advance(AgentQuestion from) {
    final start = members.indexOf(from);
    for (var step = 1; step < members.length; step++) {
      final m = members[(start + step) % members.length];
      if (!isComplete(m, _draft(m))) {
        onTab(m.questionId);
        return;
      }
    }
  }

  void _enter(AgentQuestion q) {
    if (_allComplete) {
      _submitAll();
    } else {
      _advance(q);
    }
  }

  void _setPreviewing(QuestionDraft d, String id, bool on) {
    final next = on ? id : (d.previewing == id ? null : d.previewing);
    if (next == d.previewing) return;
    d.previewing = next;
    onChanged();
  }

  void _pickSingle(AgentQuestion q, QuestionDraft d, String id) {
    final wasOther = d.otherOn;
    d.picks
      ..clear()
      ..add(id);
    d.otherOn = false;
    d.skipped = false;
    // A lone question with nothing to review behaves like a plain choice: the
    // tap is the answer.
    if (members.length == 1 && !_hasPreviews(q) && !d.notesOpen && !wasOther) {
      onSubmit([answerFor(q, d)]);
      return;
    }
    onChanged();
    if (!_hasPreviews(q)) _advance(q);
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    if (replying) return _reply(context, theme);

    final q = _current;
    final d = _draft(q);
    final done = members.where((m) => isComplete(m, _draft(m))).length;
    final complete = done == members.length;

    final submit = CarbonButton(
      label: members.length > 1 ? 'Submit answers' : 'Submit',
      expand: stacked,
      onPressed: complete ? _submitAll : null,
    );
    final links = [
      if (members.length > 1 && members.every((m) => m.allowSkip))
        CarbonLink(label: 'Skip all', button: true, onPressed: _skipAll),
      if (onReply != null && members.first.group?.reply == true)
        CarbonLink(
          label: 'Reply instead',
          button: true,
          onPressed: () => onReplyMode(true),
        ),
      if (onStop != null)
        CarbonButton(
          label: 'Stop',
          kind: CarbonButtonKind.dangerGhost,
          flushStart: true,
          onPressed: onStop,
        ),
    ];

    return _scrollable(
      scrollKey: ValueKey(currentId),
      top: [
        if (members.length > 1) ...[
          CarbonTabs<String>(
            semanticLabel: 'Questions',
            value: currentId,
            onChanged: onTab,
            tabs: [
              for (final (i, m) in members.indexed)
                CarbonOption<String>(
                  value: m.questionId,
                  label: (m.header ?? '').isNotEmpty
                      ? m.header!
                      : 'Question ${i + 1}',
                  icon: isComplete(m, _draft(m))
                      ? const CarbonIcon(CarbonIcons.checkmarkFilled, size: 16)
                      : null,
                ),
            ],
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
        ],
      ],
      body: _body(context, theme, q, d),
      bottom: [
        const SizedBox(height: CarbonSpacing.spacing04),
        if (members.length > 1 && !complete) ...[
          Text(
            '$done of ${members.length} answered',
            style: transcriptHelperStyle(context),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
        ],
        if (stacked) ...[
          submit,
          if (links.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing03),
            Wrap(spacing: CarbonSpacing.spacing05, children: links),
          ],
        ] else
          Row(
            children: [
              Expanded(
                child: Wrap(spacing: CarbonSpacing.spacing05, children: links),
              ),
              submit,
            ],
          ),
      ],
    );
  }

  /// Below this height (a small phone with the keyboard up) the fixed parts
  /// alone would overflow, so the footer scrolls with the body instead of
  /// staying pinned.
  static const double _scrollAllBelow = 360;

  Widget _scrollable({
    required Key scrollKey,
    required List<Widget> top,
    required Widget body,
    required List<Widget> bottom,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight < _scrollAllBelow) {
          return SingleChildScrollView(
            key: scrollKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [...top, body, ...bottom],
            ),
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...top,
            Flexible(
              child: SingleChildScrollView(key: scrollKey, child: body),
            ),
            ...bottom,
          ],
        );
      },
    );
  }

  Widget _reply(BuildContext context, CarbonThemeData theme) {
    final blank = replyController.text.trim().isEmpty;
    return _scrollable(
      scrollKey: const ValueKey('reply'),
      top: const [],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Claude reads this instead of your answers',
            style: transcriptHelperStyle(context),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          CarbonTextInput(
            controller: replyController,
            variant: CarbonTextInputVariant.multiline,
            autofocus: true,
            semanticLabel: 'Reply',
            onChanged: (_) => onChanged(),
          ),
        ],
      ),
      bottom: [
        const SizedBox(height: CarbonSpacing.spacing04),
        CarbonButton(
          label: 'Send reply',
          expand: stacked,
          onPressed: blank
              ? null
              : () => onReply?.call(replyController.text.trim()),
        ),
        const SizedBox(height: CarbonSpacing.spacing03),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: CarbonLink(
            label: 'Back to questions',
            button: true,
            onPressed: () => onReplyMode(false),
          ),
        ),
      ],
    );
  }

  Widget _body(
    BuildContext context,
    CarbonThemeData theme,
    AgentQuestion q,
    QuestionDraft d,
  ) {
    final first = q.options.firstOrNull;
    final preview = _preview(context, theme, q, d);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (members.length == 1 && (q.header ?? '').isNotEmpty) ...[
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CarbonTag(label: q.header!, size: CarbonTagSize.small),
          ),
          const SizedBox(height: CarbonSpacing.spacing02),
        ],
        Text(q.prompt, style: transcriptTitleStyle(context)),
        const SizedBox(height: CarbonSpacing.spacing04),
        switch (q.kind) {
          'single_select' => _single(q, d),
          'multi_select' => _multi(q, d, first),
          _ => _text(q, d),
        },
        ?preview,
        if (d.notesOpen) ...[
          const SizedBox(height: CarbonSpacing.spacing03),
          CarbonTextInput(
            controller: d.notes,
            focusNode: d.notesFocus,
            autofocus: true,
            placeholder: 'Note for Claude',
            semanticLabel: 'Note for Claude',
            onChanged: (_) => onChanged(),
            onSubmitted: (_) => _enter(q),
          ),
        ],
        if (q.allowNotes || q.allowSkip) ...[
          const SizedBox(height: CarbonSpacing.spacing03),
          Wrap(
            spacing: CarbonSpacing.spacing05,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (q.allowNotes)
                CarbonLink(
                  label: d.notesOpen ? 'Hide note' : 'Add note',
                  button: true,
                  onPressed: () {
                    d.notesOpen = !d.notesOpen;
                    onChanged();
                  },
                ),
              if (q.allowSkip)
                CarbonLink(
                  label: d.skipped ? 'Undo skip' : 'Skip',
                  button: true,
                  onPressed: () {
                    d.skipped = !d.skipped;
                    if (d.skipped) _advance(q);
                    onChanged();
                  },
                ),
              if (d.skipped)
                const CarbonTag(label: 'Skipped', size: CarbonTagSize.small),
            ],
          ),
        ],
      ],
    );
  }

  Widget _single(AgentQuestion q, QuestionDraft d) {
    final disabled = d.skipped;
    Widget gap() => const SizedBox(height: CarbonSpacing.spacing02);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, o) in q.options.indexed) ...[
          if (i > 0) gap(),
          CarbonChoiceTile(
            expand: true,
            layerRelative: true,
            label: o.label,
            description: (o.description ?? '').isEmpty ? null : o.description,
            selected: d.picks.contains(o.id),
            focusNode: i == 0 ? focusNode : null,
            onHoverChange: (on) => _setPreviewing(d, o.id, on),
            onFocusChange: (on) => _setPreviewing(d, o.id, on),
            onPressed: disabled ? null : () => _pickSingle(q, d, o.id),
          ),
        ],
        if (q.allowOther) ...[
          if (q.options.isNotEmpty) gap(),
          CarbonChoiceTile(
            expand: true,
            layerRelative: true,
            label: 'Other',
            selected: d.otherOn,
            focusNode: q.options.isEmpty ? focusNode : null,
            onPressed: disabled
                ? null
                : () {
                    d.otherOn = true;
                    d.picks.clear();
                    d.skipped = false;
                    onChanged();
                  },
          ),
          if (d.otherOn) _otherField(q, d),
        ],
      ],
    );
  }

  Widget _multi(AgentQuestion q, QuestionDraft d, AgentQuestionOption? first) {
    final disabled = d.skipped;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final o in q.options)
          CarbonCheckbox(
            labelText: o.label,
            helperText: (o.description ?? '').isEmpty ? null : o.description,
            focusNode: identical(o, first) ? focusNode : null,
            value: d.picks.contains(o.id),
            onChanged: disabled
                ? null
                : (_) {
                    if (!d.picks.remove(o.id)) d.picks.add(o.id);
                    onChanged();
                  },
          ),
        if (q.allowOther) ...[
          CarbonCheckbox(
            labelText: 'Other',
            value: d.otherOn,
            onChanged: disabled
                ? null
                : (_) {
                    d.otherOn = !d.otherOn;
                    onChanged();
                  },
          ),
          if (d.otherOn) _otherField(q, d),
        ],
      ],
    );
  }

  Widget _otherField(AgentQuestion q, QuestionDraft d) => Padding(
    padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
    child: CarbonTextInput(
      controller: d.other,
      focusNode: d.otherFocus,
      autofocus: true,
      placeholder: 'Type your answer',
      semanticLabel: 'Other answer',
      onChanged: (_) => onChanged(),
      onSubmitted: (_) => _enter(q),
    ),
  );

  Widget _text(AgentQuestion q, QuestionDraft d) => CarbonTextInput(
    controller: d.text,
    focusNode: focusNode,
    variant: q.isSecret
        ? CarbonTextInputVariant.password
        : CarbonTextInputVariant.text,
    enabled: !d.skipped,
    semanticLabel: q.prompt,
    onChanged: (_) => onChanged(),
    onSubmitted: (_) => _enter(q),
  );

  /// The mockup of the hovered or focused option, else the picked one, else
  /// the first that has one. Its height is fixed by the question's tallest
  /// preview so moving across options never resizes the panel.
  Widget? _preview(
    BuildContext context,
    CarbonThemeData theme,
    AgentQuestion q,
    QuestionDraft d,
  ) {
    if (q.kind != 'single_select' || !_hasPreviews(q)) return null;
    // A phone keyboard leaves little room; the field being typed in matters
    // more than the mockup.
    if (theme.isTouch && d.fieldFocused) return null;

    AgentQuestionOption? byId(String? id) =>
        q.options.firstWhereOrNull((o) => o.id == id);
    bool has(AgentQuestionOption? o) => (o?.preview ?? '').isNotEmpty;
    final shown = [
      byId(d.previewing),
      byId(d.picks.firstOrNull),
      q.options.firstWhereOrNull(has),
    ].firstWhereOrNull(has);
    if (shown == null) return null;

    final style = transcriptDataStyle(context);
    final painter = TextPainter(
      text: TextSpan(text: 'M', style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final lineHeight = painter.height;
    painter.dispose();
    final tallest = q.options
        .map((o) => (o.preview ?? '').split('\n').length)
        .fold(0, (a, b) => a > b ? a : b);
    final budget = availableHeight ?? MediaQuery.sizeOf(context).height;
    final minHeight = (tallest * lineHeight).clamp(
      0.0,
      budget * _previewHeightFraction,
    );

    return Padding(
      padding: const EdgeInsets.only(top: CarbonSpacing.spacing04),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Preview · ${shown.label}',
            style: transcriptHelperStyle(context),
          ),
          const SizedBox(height: CarbonSpacing.spacing02),
          DecoratedBox(
            decoration: BoxDecoration(color: theme.layer(2)),
            child: Padding(
              padding: const EdgeInsets.all(CarbonSpacing.spacing03),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: minHeight),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Text(shown.preview!, style: style, softWrap: false),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
