import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';
import 'deny_reason_form.dart';
import 'transcript_carbon_kit.dart';

/// Orders permission options by kind so the "safe" action (allow once) always
/// leads and the destructive one (reject) always trails, regardless of the
/// order the agent sent them in.
const Map<String, int> _kindOrder = {
  'allow_once': 0,
  'allow_always': 1,
  'reject': 2,
};

/// Below this width the buttons stack full width even on a mouse desktop, so a
/// narrow docked agent pane never wraps a row of labels.
const double _stackBelowWidth = 480;

/// Share of the screen height a prompt's text may fill before it scrolls. The
/// panel sits above the transcript's flex child, so an unbounded prompt (a
/// command that writes a whole file) would push the answer buttons and the
/// composer off screen with nothing left to scroll them back.
const double _promptMaxHeightFraction = 0.3;

/// Always-visible panel pinned above the composer that surfaces the single
/// oldest pending permission or question. Permissions/questions are
/// transport-level asks, not transcript content, so they get their own fixed
/// slot here instead of scrolling away as inline rows.
///
/// Only valid inside an `AbCarbonScope`.
class PendingPromptPanel extends StatefulWidget {
  final List<AgentPermissionRequest> permissions;
  final List<AgentQuestion> questions;
  /// [note] is the user's reason, given only with a reject option.
  final void Function(
    AgentPermissionRequest request,
    String optionId, {
    String? note,
  })
  onPermission;
  final void Function(AgentQuestion question, Object answer) onQuestion;

  /// Focus node for the text-question field, owned by the parent so a
  /// chronological prompt marker can pull focus here on tap.
  final FocusNode? inputFocusNode;

  const PendingPromptPanel({
    super.key,
    required this.permissions,
    required this.questions,
    required this.onPermission,
    required this.onQuestion,
    this.inputFocusNode,
  });

  @override
  State<PendingPromptPanel> createState() => _PendingPromptPanelState();
}

class _PendingPromptPanelState extends State<PendingPromptPanel> {
  final Map<String, TextEditingController> _textControllers = {};
  final Map<String, Set<String>> _multiSelectPicks = {};

  /// The permission whose Deny was tapped, now asking for a reason.
  String? _denying;

  @override
  void didUpdateWidget(PendingPromptPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_denying != null &&
        !widget.permissions.any((p) => p.permissionId == _denying)) {
      _denying = null;
    }
    // Drop per-question bookkeeping once a question is resolved or retracted
    // (no longer in the pending list). Otherwise every question ever asked
    // leaves an undisposed TextEditingController behind for the panel's life.
    final live = {for (final q in widget.questions) q.questionId};
    _unanswered.removeWhere((id) => !live.contains(id));
    _textControllers.removeWhere((id, controller) {
      if (live.contains(id)) return false;
      controller.dispose();
      return true;
    });
    _multiSelectPicks.removeWhere((id, _) => !live.contains(id));
  }

  @override
  void dispose() {
    for (final c in _textControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Questions whose Answer was pressed with nothing to send.
  final Set<String> _unanswered = <String>{};

  TextEditingController _textControllerFor(String questionId) =>
      _textControllers.putIfAbsent(questionId, TextEditingController.new);

  Set<String> _picksFor(String questionId) =>
      _multiSelectPicks.putIfAbsent(questionId, () => <String>{});

  @override
  Widget build(BuildContext context) {
    final prompts = <Object>[...widget.permissions, ...widget.questions];
    if (prompts.isEmpty) return const SizedBox.shrink();

    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final first = prompts.first;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.layer(1),
        border: Border(top: BorderSide(color: theme.borderSubtle(1))),
      ),
      child: Padding(
        // Vertical only: a single-select list spans the panel edge to edge, so
        // everything else takes its side inset from [_inset].
        padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing05),
        // The panel is layer 01, so the field and checkboxes inside it
        // belong on layer 02.
        child: CarbonLayer(
          level: 2,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stacked =
                  theme.isTouch ||
                  constraints.maxWidth - _inset.horizontal < _stackBelowWidth;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: _inset,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            first is AgentPermissionRequest
                                ? 'Permission'
                                : 'Question',
                            style: theme.typography.label.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                        if (prompts.length > 1)
                          Text(
                            '1 of ${prompts.length}',
                            style: transcriptHelperStyle(context),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: CarbonSpacing.spacing03),
                  if (first is AgentPermissionRequest)
                    Padding(
                      padding: _inset,
                      child: _buildPermission(context, first, stacked),
                    ),
                  if (first is AgentQuestion)
                    _buildQuestion(context, first, stacked),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  static const _inset = EdgeInsets.symmetric(
    horizontal: CarbonSpacing.spacing05,
  );

  /// Buttons in a row with [CarbonSpacing.spacing03] gaps, or one full-width
  /// button per line when [stacked].
  Widget _buttons(List<CarbonButton> buttons, bool stacked) {
    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < buttons.length; i++) ...[
            if (i > 0) const SizedBox(height: CarbonSpacing.spacing03),
            buttons[i],
          ],
        ],
      );
    }
    return Wrap(
      spacing: CarbonSpacing.spacing03,
      runSpacing: CarbonSpacing.spacing03,
      children: buttons,
    );
  }

  Widget _prompt(BuildContext context, String text) =>
      Text(text, style: transcriptTitleStyle(context));

  /// Caps [child] at [_promptMaxHeightFraction] of the screen and scrolls the
  /// rest; keyed by [promptId] so the next prompt starts at its top.
  Widget _bounded(BuildContext context, String promptId, Widget child) =>
      ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight:
              MediaQuery.sizeOf(context).height * _promptMaxHeightFraction,
        ),
        child: SingleChildScrollView(key: ValueKey(promptId), child: child),
      );

  Widget _questionPrompt(BuildContext context, AgentQuestion question) =>
      _bounded(
        context,
        question.questionId,
        _prompt(context, question.prompt),
      );

  Widget _detail(BuildContext context, String text) => DecoratedBox(
    decoration: BoxDecoration(color: CarbonTheme.of(context).layer(2)),
    child: Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing03),
      child: Text(text, style: transcriptDataStyle(context)),
    ),
  );

  Widget _buildPermission(
    BuildContext context,
    AgentPermissionRequest request,
    bool stacked,
  ) {
    // mergeSort is stable (List.sort is not), so options sharing a kind keep
    // the agent's order: "Allow for session" before "Always allow".
    final options = [...request.options];
    mergeSort(
      options,
      compare: (a, b) =>
          (_kindOrder[a.kind] ?? 99).compareTo(_kindOrder[b.kind] ?? 99),
    );
    // Allow-once leads after sorting; with no affirmative option at all
    // nothing is primary rather than promoting a reject.
    final primaryIndex = options.indexWhere((o) => o.kind != 'reject');

    final detail = request.detail;
    final denying = _denying == request.permissionId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _bounded(
          context,
          request.permissionId,
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _prompt(context, request.title),
              if (request.reason != null) ...[
                const SizedBox(height: CarbonSpacing.spacing02),
                Text(request.reason!, style: transcriptHelperStyle(context)),
              ],
              if (detail != null && detail.isNotEmpty) ...[
                const SizedBox(height: CarbonSpacing.spacing03),
                _detail(context, detail),
              ],
            ],
          ),
        ),
        const SizedBox(height: CarbonSpacing.spacing05),
        if (denying)
          DenyReasonForm(
            key: ValueKey('deny:${request.permissionId}'),
            stacked: stacked,
            onCancel: () => setState(() => _denying = null),
            onDeny: (note) => widget.onPermission(
              request,
              options.firstWhere((o) => o.kind == 'reject').optionId,
              note: note,
            ),
          )
        else
          _buttons([
            for (var i = 0; i < options.length; i++)
              CarbonButton(
                label: options[i].label,
                kind: options[i].kind == 'reject'
                    ? CarbonButtonKind.dangerTertiary
                    : i == primaryIndex
                    ? CarbonButtonKind.primary
                    : CarbonButtonKind.tertiary,
                expand: stacked,
                onPressed: options[i].kind == 'reject'
                    ? () => setState(() => _denying = request.permissionId)
                    : () => widget.onPermission(request, options[i].optionId),
              ),
          ], stacked),
      ],
    );
  }

  Widget _buildQuestion(
    BuildContext context,
    AgentQuestion question,
    bool stacked,
  ) {
    if (question.kind == 'single_select') {
      return _buildSingleSelect(context, question);
    }
    return Padding(
      padding: _inset,
      child: switch (question.kind) {
        'multi_select' => _buildMultiSelect(context, question, stacked),
        _ => _buildTextQuestion(context, question, stacked),
      },
    );
  }

  Widget _buildTextQuestion(
    BuildContext context,
    AgentQuestion question,
    bool stacked,
  ) {
    final controller = _textControllerFor(question.questionId);
    void submit() {
      final text = controller.text.trim();
      if (text.isEmpty) {
        setState(() => _unanswered.add(question.questionId));
        return;
      }
      widget.onQuestion(question, text);
    }

    // Stacked and inline layouts parent the field differently; a stable key
    // reparents it on a width change instead of remounting and dropping focus.
    final field = CarbonTextInput(
      key: GlobalObjectKey(controller),
      controller: controller,
      focusNode: widget.inputFocusNode,
      variant: question.isSecret
          ? CarbonTextInputVariant.password
          : CarbonTextInputVariant.text,
      semanticLabel: question.prompt,
      errorText: _unanswered.contains(question.questionId)
          ? 'Type an answer'
          : null,
      announceError: true,
      onChanged: (_) {
        if (_unanswered.contains(question.questionId)) {
          setState(() => _unanswered.remove(question.questionId));
        }
      },
      onSubmitted: (_) => submit(),
    );
    final answer = CarbonButton(
      label: 'Answer',
      expand: stacked,
      onPressed: submit,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _questionPrompt(context, question),
        const SizedBox(height: CarbonSpacing.spacing05),
        if (stacked) ...[
          field,
          const SizedBox(height: CarbonSpacing.spacing03),
          answer,
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: field),
              const SizedBox(width: CarbonSpacing.spacing03),
              answer,
            ],
          ),
      ],
    );
  }

  /// An agent may send an empty description, which would leave a blank line.
  String? _optionDetail(AgentQuestionOption option) {
    final text = option.description?.trim() ?? '';
    return text.isEmpty ? null : text;
  }

  Widget _buildSingleSelect(BuildContext context, AgentQuestion question) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: _inset, child: _questionPrompt(context, question)),
        const SizedBox(height: CarbonSpacing.spacing05),
        // A list of clickable rows, not a button per option: the options are
        // equals with no primary among them, there can be more than a Carbon
        // button set holds, and one tap still answers. It spans the panel's
        // full width, so a row's text (inset by the row itself) lines up with
        // the question above; no trailing arrow, which would suggest
        // navigation.
        CarbonContainedList(
          label: null,
          children: [
            for (final option in question.options)
              CarbonContainedListRow(
                title: option.label,
                secondary: _optionDetail(option),
                onPressed: () => widget.onQuestion(question, option.id),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildMultiSelect(
    BuildContext context,
    AgentQuestion question,
    bool stacked,
  ) {
    final picks = _picksFor(question.questionId);
    final theme = CarbonTheme.of(context);
    final answer = CarbonButton(
      label: 'Answer',
      expand: stacked,
      onPressed: () {
        if (picks.isEmpty && question.required) {
          setState(() => _unanswered.add(question.questionId));
          return;
        }
        widget.onQuestion(question, picks.toList());
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _questionPrompt(context, question),
        const SizedBox(height: CarbonSpacing.spacing03),
        for (final option in question.options)
          CarbonCheckbox(
            labelText: option.label,
            helperText: _optionDetail(option),
            value: picks.contains(option.id),
            onChanged: (_) => setState(() {
              if (!picks.remove(option.id)) picks.add(option.id);
              _unanswered.remove(question.questionId);
            }),
          ),
        if (_unanswered.contains(question.questionId))
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
              child: Text(
                'Pick at least one option',
                style: theme.typography.helper.copyWith(
                  color: theme.colors.textError,
                ),
              ),
            ),
          ),
        const SizedBox(height: CarbonSpacing.spacing05),
        if (stacked)
          answer
        else
          Align(alignment: AlignmentDirectional.centerStart, child: answer),
      ],
    );
  }
}
