import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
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

/// One or more single-select questions with an own-words field each. The
/// recommended option starts picked so the common answer is one tap.
class LeadQuestionChoices extends StatefulWidget {
  const LeadQuestionChoices({
    super.key,
    required this.questions,
    required this.sendLabel,
    this.onSend,
    this.onChanged,
    this.note,
    this.busy = false,
  });

  final List<LeadChoiceQuestion> questions;
  final String sendLabel;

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
  final Map<String, String?> _picks = {};
  final Map<String, TextEditingController> _texts = {};

  @override
  void initState() {
    super.initState();
    _sync();
    _notifyAfterFrame();
  }

  @override
  void didUpdateWidget(LeadQuestionChoices old) {
    super.didUpdateWidget(old);
    // Only a changed pick is reported: a parent that rebuilds on onChanged
    // hands over a new question list each time, so reporting every update
    // would loop.
    if (_sync()) _notifyAfterFrame();
  }

  void _notifyAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _notify();
    });
  }

  /// True when any pick changed.
  bool _sync() {
    var changed = false;
    for (final q in widget.questions) {
      _texts.putIfAbsent(q.id, TextEditingController.new);
      final known = _picks.containsKey(q.id);
      final pick = _picks[q.id];
      if (known && (pick == null || q.options.any((o) => o.id == pick))) {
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

  List<LeadChoiceAnswer>? get _answers {
    final out = <LeadChoiceAnswer>[];
    for (final q in widget.questions) {
      final text = _texts[q.id]?.text.trim() ?? '';
      final pick = _picks[q.id];
      if (text.isNotEmpty) {
        out.add(LeadChoiceAnswer(questionId: q.id, text: text));
      } else if (pick != null) {
        out.add(LeadChoiceAnswer(questionId: q.id, optionId: pick));
      } else {
        return null;
      }
    }
    return out;
  }

  void _notify() => widget.onChanged?.call(_answers);

  void _pick(String questionId, String optionId) {
    _texts[questionId]?.clear();
    setState(() => _picks[questionId] = optionId);
    _notify();
  }

  void _typed(String questionId, String value) {
    setState(() {
      if (value.trim().isNotEmpty) _picks[questionId] = null;
    });
    _notify();
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final ty = theme.typography;
    final phone = leadIsPhone(context);
    final n = widget.questions.length;
    final answers = _answers;
    final onSend = widget.onSend;
    final note = widget.note;

    final children = <Widget>[];
    for (var i = 0; i < n; i++) {
      final q = widget.questions[i];
      if (i > 0) children.add(const SizedBox(height: CarbonSpacing.spacing05));
      if (n > 1) {
        children.add(
          Text(
            leadQuestionOfN(i + 1, n),
            style: ty.label.copyWith(color: c.textSecondary),
          ),
        );
        children.add(const SizedBox(height: CarbonSpacing.spacing02));
      }
      children.add(
        LeadSelectable(
          child: Text(q.text, style: ty.body.copyWith(color: c.textPrimary)),
        ),
      );
      for (final o in q.options) {
        final selected = _picks[q.id] == o.id;
        final label = o.recommended ? leadRecommendedLabel(o.label) : o.label;
        children.add(const SizedBox(height: CarbonSpacing.spacing03));
        children.add(
          // The tile has no selected state of its own; merging puts the flag
          // on its button node rather than on an unread parent.
          MergeSemantics(
            child: Semantics(
              selected: selected,
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: selected
                      ? Border.all(
                          color: c.borderInteractive,
                          width: CarbonBorders.indicator,
                        )
                      : null,
                ),
                child: CarbonClickableTile(
                  onPressed: widget.busy ? null : () => _pick(q.id, o.id),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: ty.body.copyWith(color: c.textPrimary),
                      ),
                      if (o.detail != null && o.detail!.isNotEmpty)
                        Text(
                          o.detail!,
                          style: ty.body.copyWith(color: c.textSecondary),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }
      children.add(const SizedBox(height: CarbonSpacing.spacing03));
      children.add(
        CarbonTextInput(
          controller: _texts[q.id],
          placeholder: kLeadQuestionOtherHint,
          maxLength: 1000,
          maxLines: 4,
          enabled: !widget.busy,
          onChanged: (v) => _typed(q.id, v),
        ),
      );
    }

    if (onSend != null) {
      children.add(const SizedBox(height: CarbonSpacing.spacing04));
      children.add(
        Align(
          alignment: phone ? Alignment.center : Alignment.centerRight,
          child: CarbonButton(
            label: widget.sendLabel,
            kind: CarbonButtonKind.primary,
            expand: phone,
            onPressed: widget.busy || answers == null
                ? null
                : () => onSend(answers),
          ),
        ),
      );
    }
    if (note != null && note.isNotEmpty) {
      children.add(const SizedBox(height: CarbonSpacing.spacing03));
      children.add(Text(note, style: ty.body.copyWith(color: c.textSecondary)));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
}
