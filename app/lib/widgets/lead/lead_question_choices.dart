import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../lead/lead_stepper_strings.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import 'lead_approval_card.dart' show LeadCardScroll;
import 'lead_selectable.dart';

@immutable
class LeadChoiceOption {
  const LeadChoiceOption({
    required this.id,
    required this.label,
    this.detail,
    this.recommended = false,
  });

  final String id;
  final String label;
  final String? detail;
  final bool recommended;
}

@immutable
class LeadChoiceQuestion {
  const LeadChoiceQuestion({
    required this.id,
    required this.text,
    required this.options,
  });

  final String id;
  final String text;
  final List<LeadChoiceOption> options;
}

/// Exactly one of [optionId] and [text] is set.
@immutable
class LeadChoiceAnswer {
  const LeadChoiceAnswer({required this.questionId, this.optionId, this.text});

  final String questionId;
  final String? optionId;
  final String? text;
}

/// Single-select questions, each with a "Something else" typed answer. With
/// [onSend] and several questions they are a wizard: one question a step, then
/// a review step that sends. Otherwise they stack, so a parent that confirms
/// elsewhere sees every question at once. The recommended option starts picked
/// so the common answer is one tap.
class LeadQuestionChoices extends StatefulWidget {
  const LeadQuestionChoices({
    super.key,
    required this.questions,
    required this.sendLabel,
    this.onSend,
    this.onChanged,
    this.note,
    this.busy = false,
    this.header = const [],
    this.trailing = const [],
    this.extraButtons = const [],
    this.draftKey,
  });

  /// Names this question set in the ambient [PageStorage]: its picks, typed
  /// text and step are kept there and restored on remount, so a host that
  /// closes (the phone's sheet) does not lose a half-made answer. Null keeps
  /// nothing.
  final Object? draftKey;

  final List<LeadChoiceQuestion> questions;
  final String sendLabel;

  /// Scroll with the questions, above and below them, so a card that hosts
  /// these keeps only the buttons fixed.
  final List<Widget> header;
  final List<Widget> trailing;

  /// The hosting card's own buttons: after Send, or before a wizard's Back and
  /// Next.
  final List<Widget> extraButtons;

  /// Null hides the Send button, for a parent that sends with its own control.
  final ValueChanged<List<LeadChoiceAnswer>>? onSend;

  /// Null while any question is unanswered.
  final ValueChanged<List<LeadChoiceAnswer>?>? onChanged;
  final String? note;
  final bool busy;

  @override
  State<LeadQuestionChoices> createState() => _LeadQuestionChoicesState();
}

class _LeadQuestionChoicesState extends State<LeadQuestionChoices> {
  /// Whether the running request came from this form's Send: the card can be
  /// busy with another button's answer.
  bool _sent = false;

  final Map<String, String?> _picks = {};
  final Map<String, TextEditingController> _texts = {};
  final Set<String> _elseOn = {};

  /// 0-based question; equal to the question count on the review step.
  int _step = 0;

  bool get _wizard => widget.onSend != null && widget.questions.length > 1;

  @override
  void initState() {
    super.initState();
    _restoreDraft();
    _sync();
    _notifyAfterFrame();
  }

  @override
  void didUpdateWidget(LeadQuestionChoices old) {
    super.didUpdateWidget(old);
    if (old.busy && !widget.busy) _sent = false;
    // Only a changed pick is reported: a parent that rebuilds on onChanged
    // hands over a new question list each time, so reporting every update
    // would loop.
    if (_sync()) _notifyAfterFrame();
    if (_step > widget.questions.length) _step = 0;
  }

  void _notifyAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _notify();
    });
  }

  void _restoreDraft() {
    final key = widget.draftKey;
    if (key == null) return;
    final saved = PageStorage.maybeOf(context)?.readState(
      context,
      identifier: key,
    );
    if (saved is! Map) return;
    final picks = saved['picks'];
    if (picks is Map) {
      for (final e in picks.entries) {
        _picks[e.key as String] = e.value as String?;
      }
    }
    final elseOn = saved['elseOn'];
    if (elseOn is List) _elseOn.addAll(elseOn.cast<String>());
    final texts = saved['texts'];
    if (texts is Map) {
      for (final e in texts.entries) {
        _texts[e.key as String] = TextEditingController(
          text: e.value as String,
        );
      }
    }
    final step = saved['step'];
    if (step is int) _step = step;
  }

  void _saveDraft() {
    final key = widget.draftKey;
    if (key == null) return;
    PageStorage.maybeOf(context)?.writeState(context, <String, Object?>{
      'picks': Map<String, String?>.of(_picks),
      'elseOn': _elseOn.toList(),
      'texts': {for (final e in _texts.entries) e.key: e.value.text},
      'step': _step,
    }, identifier: key);
  }

  /// True when any pick changed.
  bool _sync() {
    var changed = false;
    for (final q in widget.questions) {
      _texts.putIfAbsent(q.id, TextEditingController.new);
      final known = _picks.containsKey(q.id);
      final pick = _picks[q.id];
      if (known &&
          (pick == null ||
              _elseOn.contains(q.id) ||
              q.options.any((o) => o.id == pick))) {
        continue;
      }
      final rec = q.options.where((o) => o.recommended);
      final next = rec.isEmpty ? null : rec.first.id;
      if (!known || next != pick) changed = true;
      _picks[q.id] = next;
    }
    return changed;
  }

  @override
  void dispose() {
    for (final t in _texts.values) {
      t.dispose();
    }
    super.dispose();
  }

  LeadChoiceAnswer? _answerFor(LeadChoiceQuestion q) {
    if (_elseOn.contains(q.id)) {
      final text = _texts[q.id]?.text.trim() ?? '';
      return text.isEmpty ? null : LeadChoiceAnswer(questionId: q.id, text: text);
    }
    final pick = _picks[q.id];
    return pick == null
        ? null
        : LeadChoiceAnswer(questionId: q.id, optionId: pick);
  }

  List<LeadChoiceAnswer>? get _answers {
    final out = <LeadChoiceAnswer>[];
    for (final q in widget.questions) {
      final a = _answerFor(q);
      if (a == null) return null;
      out.add(a);
    }
    return out;
  }

  void _notify() => widget.onChanged?.call(_answers);

  void _pick(String questionId, String optionId) {
    _texts[questionId]?.clear();
    setState(() {
      _elseOn.remove(questionId);
      _picks[questionId] = optionId;
    });
    _notify();
  }

  void _pickElse(String questionId) {
    setState(() {
      _elseOn.add(questionId);
      _picks[questionId] = null;
    });
    _notify();
  }

  void _typed() {
    setState(() {});
    _notify();
  }

  List<Widget> _questionBlock(CarbonThemeData theme, int i) {
    final c = theme.colors;
    final ty = theme.typography;
    final n = widget.questions.length;
    final q = widget.questions[i];
    final elseSelected = _elseOn.contains(q.id);
    final out = <Widget>[];
    if (n > 1) {
      out.add(
        Text(
          leadQuestionOfN(i + 1, n),
          style: ty.label.copyWith(color: c.textSecondary),
        ),
      );
      out.add(const SizedBox(height: CarbonSpacing.spacing02));
    }
    out.add(
      LeadSelectable(
        child: Text(q.text, style: ty.body.copyWith(color: c.textPrimary)),
      ),
    );
    for (final o in q.options) {
      out.add(const SizedBox(height: CarbonSpacing.spacing01));
      out.add(
        LeadRadioRow(
          label: o.recommended ? leadRecommendedLabel(o.label) : o.label,
          detail: o.detail,
          selected: !elseSelected && _picks[q.id] == o.id,
          onPressed: widget.busy ? null : () => _pick(q.id, o.id),
        ),
      );
    }
    out.add(const SizedBox(height: CarbonSpacing.spacing01));
    out.add(
      LeadRadioRow(
        label: kLeadSomethingElse,
        selected: elseSelected,
        onPressed: widget.busy ? null : () => _pickElse(q.id),
      ),
    );
    if (elseSelected) {
      out.add(const SizedBox(height: CarbonSpacing.spacing03));
      out.add(
        CarbonTextInput(
          controller: _texts[q.id],
          label: kLeadSomethingElseHint,
          maxLength: 1000,
          maxLines: 4,
          enabled: !widget.busy,
          onChanged: (_) => _typed(),
        ),
      );
    }
    return out;
  }

  Widget _dots(CarbonThemeData theme) {
    final c = theme.colors;
    final n = widget.questions.length;
    return Row(
      children: [
        for (var i = 0; i <= n; i++) ...[
          if (i > 0) const SizedBox(width: CarbonSpacing.spacing03),
          Semantics(
            label: i == n
                ? leadWizardReviewAria(n)
                : leadWizardStepAria(i + 1, n),
            selected: i == _step,
            child: SizedBox(
              width: CarbonSpacing.spacing03,
              height: CarbonSpacing.spacing03,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i == _step
                      ? c.borderInteractive
                      : i < _step
                      ? c.textSecondary
                      : c.borderSubtle01,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _review(CarbonThemeData theme) {
    final c = theme.colors;
    final ty = theme.typography;
    final rows = <Widget>[
      Text(
        kLeadWizardReviewTitle,
        style: ty.heading.copyWith(color: c.textPrimary),
      ),
    ];
    for (var i = 0; i < widget.questions.length; i++) {
      final q = widget.questions[i];
      final a = _answerFor(q);
      String? shown = a?.text;
      if (a?.optionId != null) {
        for (final o in q.options) {
          if (o.id == a!.optionId) shown = o.label;
        }
      }
      rows.add(const SizedBox(height: CarbonSpacing.spacing03));
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    q.text,
                    style: ty.label.copyWith(color: c.textSecondary),
                  ),
                  Text(
                    shown ?? '',
                    style: ty.body.copyWith(color: c.textPrimary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: CarbonSpacing.spacing04),
            CarbonLink(
              button: true,
              label: kLeadWizardChange,
              semanticLabel: '$kLeadWizardChange: ${q.text}',
              onPressed: () => setState(() => _step = i),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: rows,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Every pick, keystroke and step ends in a rebuild, so saving here covers
    // them all, including a sheet closing mid-edit.
    _saveDraft();
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final ty = theme.typography;
    final phone = leadIsPhone(context);
    final n = widget.questions.length;
    final answers = _answers;
    final onSend = widget.onSend;
    final note = widget.note;
    final wizard = _wizard;
    final reviewing = wizard && _step >= n;

    final children = <Widget>[];
    if (wizard) {
      children.add(_dots(theme));
      children.add(const SizedBox(height: CarbonSpacing.spacing03));
    }
    if (reviewing) {
      children.add(_review(theme));
    } else if (wizard) {
      children.addAll(_questionBlock(theme, _step));
    } else {
      for (var i = 0; i < n; i++) {
        if (i > 0) {
          children.add(const SizedBox(height: CarbonSpacing.spacing05));
        }
        children.addAll(_questionBlock(theme, i));
      }
    }

    children.addAll(widget.trailing);

    final buttons = <Widget>[if (wizard) ...widget.extraButtons];
    if (wizard && _step > 0) {
      buttons.add(
        CarbonButton(
          label: kLeadWizardBack,
          kind: CarbonButtonKind.secondary,
          expand: phone,
          onPressed: widget.busy ? null : () => setState(() => _step--),
        ),
      );
    }
    if (wizard && !reviewing) {
      final here = _answerFor(widget.questions[_step]);
      buttons.add(
        CarbonButton(
          label: _step == n - 1 ? kLeadWizardReviewButton : kLeadWizardNext,
          kind: CarbonButtonKind.primary,
          expand: phone,
          onPressed: widget.busy || here == null
              ? null
              : () => setState(() => _step++),
        ),
      );
    } else if (onSend != null) {
      buttons.add(
        CarbonButton(
          label: widget.sendLabel,
          kind: CarbonButtonKind.primary,
          expand: phone,
          busy: widget.busy && _sent,
          onPressed: (widget.busy && _sent)
              ? () {}
              : widget.busy || answers == null
              ? null
              : () {
                  _sent = true;
                  onSend(answers);
                },
        ),
      );
    }
    if (!wizard) buttons.addAll(widget.extraButtons);
    final footer = <Widget>[];
    if (buttons.isNotEmpty) {
      footer.add(const SizedBox(height: CarbonSpacing.spacing04));
      footer.add(
        // Side by side even on a phone, like a Carbon modal footer: a stacked
        // pair would take a row of the options' room on every step.
        phone
            ? Row(
                children: [
                  for (var i = 0; i < buttons.length; i++) ...[
                    if (i > 0) const SizedBox(width: CarbonSpacing.spacing03),
                    Expanded(child: buttons[i]),
                  ],
                ],
              )
            : Align(
                // Stepping through questions is a wizard, where Carbon puts the
                // primary last, on the right.
                alignment: wizard
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: Wrap(
                  spacing: CarbonSpacing.spacing03,
                  runSpacing: CarbonSpacing.spacing03,
                  children: buttons,
                ),
              ),
      );
    }
    if (note != null && note.isNotEmpty && (!wizard || reviewing)) {
      footer.add(const SizedBox(height: CarbonSpacing.spacing03));
      footer.add(Text(note, style: ty.body.copyWith(color: c.textSecondary)));
    }

    return LeadCardScroll(
      content: [...widget.header, ...children],
      footer: footer,
    );
  }
}

/// A radio row rather than a clickable tile: a tile's arrow says a tap moves
/// on, and a pick here only selects until Next or Send.
class LeadRadioRow extends StatelessWidget {
  const LeadRadioRow({
    super.key,
    required this.label,
    this.detail,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final String? detail;
  final bool selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final ty = theme.typography;
    final enabled = onPressed != null;
    final detail = this.detail;
    final hasDetail = detail != null && detail.isNotEmpty;
    return CarbonInteraction(
      label: hasDetail ? '$label. $detail' : label,
      selected: selected,
      checked: selected,
      inMutuallyExclusiveGroup: true,
      excludeChildSemantics: true,
      onPressed: onPressed,
      builder: (context, s, _) => CarbonFocusRing(
        visible: s.focusVisible,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: theme.controlHeight),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: s.pressed
                  ? c.layerActive01
                  : s.hovered
                  ? c.layerHover01
                  : selected
                  ? c.layerSelected01
                  : null,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: CarbonSpacing.spacing03,
                vertical: CarbonSpacing.spacing02,
              ),
              child: Row(
                children: [
                  _RadioMark(
                    selected: selected,
                    color: enabled ? c.iconPrimary : c.iconDisabled,
                  ),
                  const SizedBox(width: CarbonSpacing.spacing03),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          label,
                          style: ty.body.copyWith(
                            color: enabled ? c.textPrimary : c.textDisabled,
                          ),
                        ),
                        if (hasDetail)
                          Text(
                            detail,
                            style: ty.helper.copyWith(color: c.textSecondary),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Carbon's radio button mark: a 16 px ring, filled with a dot when selected.
class _RadioMark extends StatelessWidget {
  const _RadioMark({required this.selected, required this.color});

  final bool selected;
  final Color color;

  static const double _size = 16;
  static const double _dot = 8;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: _size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: color),
        ),
        child: selected
            ? Center(
                child: SizedBox.square(
                  dimension: _dot,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color,
                    ),
                  ),
                ),
              )
            : null,
      ),
    );
  }
}
