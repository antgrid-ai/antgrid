import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart' show KeyUpEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../../lead/lead_stepper_strings.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import 'lead_approval_card.dart' show LeadCardScroll;
import 'lead_row_press.dart';
import 'lead_selectable.dart';
import 'lead_task_review.dart' show leadButtonsFitBeside;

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

/// What the user has picked and typed for one question set. It is kept in
/// [PageStorage] under the set's draft key, so every copy of the set, on screen
/// or closed, reads and changes the same answer.
class LeadChoiceDraft extends ChangeNotifier {
  final Map<String, String?> picks = {};
  final Map<String, TextEditingController> texts = {};
  final Set<String> elseOn = {};

  /// 0-based question; equal to the question count on the review step.
  int step = 0;

  /// Whether the running request came from the set's Send: the hosting card can
  /// be busy with another button's answer.
  bool sent = false;

  /// An answer is on its way.
  bool sending = false;

  /// The bridge already has an answer, so nothing more can be sent.
  bool answered = false;

  /// The question as last shown when the bridge had its answer, which holds
  /// [sending] or [answered] until it leaves.
  Object? lockedFor;

  /// Gives no notice, so a build can call it.
  void unlock() {
    sending = false;
    answered = false;
    lockedFor = null;
  }

  static LeadChoiceDraft of(
    BuildContext context,
    PageStorageBucket bucket,
    Object key,
  ) {
    final saved = bucket.readState(context, identifier: key);
    if (saved is LeadChoiceDraft) return saved;
    final draft = LeadChoiceDraft();
    bucket.writeState(context, draft, identifier: key);
    return draft;
  }

  void changed() => notifyListeners();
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
    this.onPage = false,
  });

  /// Names this question set's [LeadChoiceDraft] in the ambient [PageStorage],
  /// so a host that closes (the phone's sheet) does not lose a half-made answer
  /// and a second copy of the set shows the same one. Null keeps nothing.
  final Object? draftKey;

  final List<LeadChoiceQuestion> questions;
  final String sendLabel;

  /// The questions are sections of a page, not the content of a card: each is
  /// its own heading, and the options line up with the page's text.
  final bool onPage;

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
  late final LeadChoiceDraft _draft;

  /// Whether [_draft] outlives this state.
  bool _kept = false;

  final FocusNode _sendFocus = FocusNode();

  Map<String, String?> get _picks => _draft.picks;
  Map<String, TextEditingController> get _texts => _draft.texts;
  Set<String> get _elseOn => _draft.elseOn;
  int get _step => _draft.step;

  bool get _wizard => widget.onSend != null && widget.questions.length > 1;

  @override
  void initState() {
    super.initState();
    final key = widget.draftKey;
    final bucket = PageStorage.maybeOf(context);
    _kept = key != null && bucket != null;
    _draft = _kept
        ? LeadChoiceDraft.of(context, bucket!, key!)
        : LeadChoiceDraft();
    _draft.addListener(_draftChanged);
    if (!widget.busy) _draft.sent = false;
    _sync();
    _notifyAfterFrame();
  }

  @override
  void didUpdateWidget(LeadQuestionChoices old) {
    super.didUpdateWidget(old);
    if (old.busy && !widget.busy) _draft.sent = false;
    // Only a changed pick is reported: a parent that rebuilds on onChanged
    // hands over a new question list each time, so reporting every update
    // would loop.
    if (_sync()) _notifyAfterFrame();
    if (_step > widget.questions.length) _draft.step = 0;
  }

  void _notifyAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _notify();
    });
  }

  void _draftChanged() {
    setState(() {});
    _notify();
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
    _sendFocus.dispose();
    _draft.removeListener(_draftChanged);
    if (!_kept) {
      for (final t in _texts.values) {
        t.dispose();
      }
      _draft.dispose();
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

  /// Leaves the typed text for a way back: arrow keys pick as they pass.
  void _pick(String questionId, String optionId) {
    _elseOn.remove(questionId);
    _picks[questionId] = optionId;
    _draft.changed();
  }

  void _pickElse(String questionId) {
    _elseOn.add(questionId);
    _picks[questionId] = null;
    _draft.changed();
  }

  void _goTo(int step) {
    _draft.step = step;
    _draft.changed();
  }

  void _send(List<LeadChoiceAnswer> answers) {
    // A click outside a field makes it drop the focus, and sending turns off
    // every control but this one. Someone typing elsewhere keeps it.
    final focus = FocusManager.instance.primaryFocus;
    if (focus is FocusScopeNode ||
        focus?.context
                ?.findAncestorStateOfType<_LeadQuestionChoicesState>() ==
            this) {
      _sendFocus.requestFocus();
    }
    _draft.sent = true;
    widget.onSend!(answers);
  }

  bool get _locked => widget.busy || _draft.answered;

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
    final onPage = widget.onPage;
    out.add(
      Semantics(
        header: onPage,
        child: LeadSelectable(
          child: Text(
            q.text,
            style: (onPage ? ty.heading : ty.body).copyWith(
              color: c.textPrimary,
            ),
          ),
        ),
      ),
    );
    out.add(
      LeadRadioGroup(
        children: [
          for (final (i, o) in q.options.indexed) ...[
            SizedBox(
              height: onPage && i == 0
                  ? CarbonSpacing.spacing03
                  : CarbonSpacing.spacing01,
            ),
            LeadRadioRow(
              bleeds: onPage,
              label: o.recommended ? leadRecommendedLabel(o.label) : o.label,
              detail: o.detail,
              selected: !elseSelected && _picks[q.id] == o.id,
              onPressed: _locked ? null : () => _pick(q.id, o.id),
            ),
          ],
          const SizedBox(height: CarbonSpacing.spacing01),
          LeadRadioRow(
            bleeds: onPage,
            label: kLeadSomethingElse,
            selected: elseSelected,
            onPressed: _locked ? null : () => _pickElse(q.id),
          ),
        ],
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
          enabled: !_locked,
          onChanged: (_) => _draft.changed(),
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
              onPressed: _locked ? null : () => _goTo(i),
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

  /// Side by side even on a phone, like a Carbon modal footer: a stacked pair
  /// takes a row of the options' room on every step, so only labels that would
  /// break stack.
  Widget _phoneButtons(List<Widget> buttons) => LayoutBuilder(
    builder: (context, box) {
      const gap = CarbonSpacing.spacing03;
      final labels = [
        for (final b in buttons.whereType<CarbonButton>()) b.label ?? '',
      ];
      if (buttons.length > 1 &&
          !leadButtonsFitBeside(
            context,
            labels,
            width: box.maxWidth,
            gap: gap,
          )) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: gap,
          // The primary on top: a wizard's is last.
          children: _wizard ? buttons.reversed.toList() : buttons,
        );
      }
      return Row(
        spacing: gap,
        children: [for (final b in buttons) Expanded(child: b)],
      );
    },
  );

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
          onPressed: _locked ? null : () => _goTo(_step - 1),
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
          onPressed: _locked || here == null
              ? null
              : () => _goTo(_step + 1),
        ),
      );
    } else if (onSend != null) {
      buttons.add(
        CarbonButton(
          label: widget.sendLabel,
          kind: CarbonButtonKind.primary,
          expand: phone,
          focusNode: _sendFocus,
          // Keeps the focus here until the answered question leaves.
          focusableWhenDisabled: _draft.answered,
          busy: widget.busy && _draft.sent,
          onPressed: (widget.busy && _draft.sent)
              ? () {}
              : _locked || answers == null
              ? null
              : () => _send(answers),
        ),
      );
    }
    if (!wizard) buttons.addAll(widget.extraButtons);
    final footer = <Widget>[];
    if (buttons.isNotEmpty) {
      footer.add(const SizedBox(height: CarbonSpacing.spacing04));
      footer.add(
        phone
            ? _phoneButtons(buttons)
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
    // An answered set says so on any step: its controls are all off.
    if (note != null &&
        note.isNotEmpty &&
        (!wizard || reviewing || _draft.answered)) {
      footer.add(const SizedBox(height: CarbonSpacing.spacing03));
      footer.add(
        Semantics(
          liveRegion: _draft.answered,
          child: Text(note, style: ty.body.copyWith(color: c.textSecondary)),
        ),
      );
    }

    return LeadCardScroll(
      content: [...widget.header, ...children],
      footer: footer,
    );
  }
}

/// Arrow keys move within one question's options and pick as they go, as in a
/// radio group.
class LeadRadioGroup extends StatelessWidget {
  const LeadRadioGroup({super.key, required this.children});

  final List<Widget> children;

  KeyEventResult _onKey(FocusNode group, KeyEvent event) {
    final by = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.arrowRight => 1,
      LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowLeft => -1,
      _ => 0,
    };
    if (by == 0 || event is KeyUpEvent) return KeyEventResult.ignored;
    final rows = group.traversalDescendants.toList()
      ..sort((a, b) => a.rect.top.compareTo(b.rect.top));
    final at = rows.indexWhere((r) => r.hasPrimaryFocus);
    if (at < 0) return KeyEventResult.ignored;
    final next = rows[(at + by) % rows.length];
    next.requestFocus();
    Scrollable.ensureVisible(
      next.context!,
      alignmentPolicy: by > 0
          ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
          : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
    Actions.maybeInvoke(next.context!, const ActivateIntent());
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    onKeyEvent: _onKey,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    ),
  );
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
    this.bleeds = false,
  });

  final String label;
  final String? detail;
  final bool selected;
  final VoidCallback? onPressed;

  /// As on [LeadLinkRow]. Only the mark then shows a pick at rest.
  final bool bleeds;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final ty = theme.typography;
    final enabled = onPressed != null;
    final detail = this.detail;
    final hasDetail = detail != null && detail.isNotEmpty;
    final content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: theme.controlHeight),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: bleeds ? 0 : CarbonSpacing.spacing03,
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
                      style: ty.helper.copyWith(
                        color: enabled ? c.textSecondary : c.textDisabled,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return CarbonInteraction(
      // The arrow keys go on from the option last picked, clicked or not.
      requestFocusOnTap: true,
      label: hasDetail ? '$label. $detail' : label,
      selected: selected,
      checked: selected,
      inMutuallyExclusiveGroup: true,
      excludeChildSemantics: true,
      onPressed: onPressed,
      child: content,
      builder: (context, s, child) => bleeds
          ? LeadRowSurface(
              fill: leadRowFill(context, s),
              focusVisible: s.focusVisible,
              child: child!,
            )
          : CarbonFocusRing(
              visible: s.focusVisible,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: s.pressed
                      ? c.layerActive01
                      : s.hovered
                      ? selected
                            ? c.layerSelectedHover01
                            : c.layerHover01
                      : selected
                      ? c.layerSelected01
                      : null,
                ),
                child: child,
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
