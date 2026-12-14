import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';
import 'question_group_form.dart';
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

/// Share of the free screen height a question group may fill when the parent
/// gives no budget of its own.
const double _groupMaxHeightFraction = 0.6;

/// Always-visible panel pinned above the composer that surfaces the single
/// oldest pending permission or question. Permissions/questions are
/// transport-level asks, not transcript content, so they get their own fixed
/// slot here instead of scrolling away as inline rows.
///
/// Only valid inside an `AbCarbonScope`.
class PendingPromptPanel extends StatefulWidget {
  final List<AgentPermissionRequest> permissions;
  final List<AgentQuestion> questions;
  final void Function(AgentPermissionRequest request, String optionId)
  onPermission;
  final void Function(AgentQuestion question, Object answer) onQuestion;

  /// Submits a whole question group at once, in group order. Without it a
  /// group falls back to answering its members one by one through
  /// [onQuestion].
  final void Function(List<AgentQuestionAnswer> answers)? onQuestionGroup;

  /// Replaces a group's answers with a freeform reply.
  final void Function(String text)? onQuestionReply;

  /// Cancels the running turn from a question group's footer.
  final VoidCallback? onStop;

  /// Height budget for the whole panel. A question group scrolls its body to
  /// stay inside it, so the composer below is never pushed off screen.
  final double? maxHeight;

  /// Focus node for the first focusable control of the shown question, owned
  /// by the parent so a chronological prompt marker can pull focus here on tap.
  final FocusNode? inputFocusNode;

  const PendingPromptPanel({
    super.key,
    required this.permissions,
    required this.questions,
    required this.onPermission,
    required this.onQuestion,
    this.onQuestionGroup,
    this.onQuestionReply,
    this.onStop,
    this.maxHeight,
    this.inputFocusNode,
  });

  @override
  State<PendingPromptPanel> createState() => _PendingPromptPanelState();
}

class _PendingPromptPanelState extends State<PendingPromptPanel> {
  final Map<String, TextEditingController> _textControllers = {};
  final Map<String, Set<String>> _multiSelectPicks = {};

  // Group drafts live here, not in the form, so a permission that takes the
  // slot and then leaves does not cost the user their picks.
  final Map<String, QuestionDraft> _drafts = {};
  final Map<String, String> _tab = {};
  final Set<String> _replying = {};
  final Map<String, TextEditingController> _replyText = {};

  @override
  void didUpdateWidget(PendingPromptPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Drop per-question bookkeeping once a question is resolved or retracted
    // (no longer in the pending list). Otherwise every question ever asked
    // leaves an undisposed TextEditingController behind for the panel's life.
    final live = {for (final q in widget.questions) q.questionId};
    _textControllers.removeWhere((id, controller) {
      if (live.contains(id)) return false;
      controller.dispose();
      return true;
    });
    _multiSelectPicks.removeWhere((id, _) => !live.contains(id));
    _drafts.removeWhere((id, draft) {
      if (live.contains(id)) return false;
      draft.dispose();
      return true;
    });
    final groups = {
      for (final q in widget.questions)
        if (q.group case final g?) g.id,
    };
    _tab.removeWhere((id, _) => !groups.contains(id));
    _replying.removeWhere((id) => !groups.contains(id));
    _replyText.removeWhere((id, controller) {
      if (groups.contains(id)) return false;
      controller.dispose();
      return true;
    });
  }

  @override
  void dispose() {
    for (final c in _textControllers.values) {
      c.dispose();
    }
    for (final d in _drafts.values) {
      d.dispose();
    }
    for (final c in _replyText.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  QuestionDraft _draftFor(String questionId) => _drafts.putIfAbsent(
    questionId,
    () => QuestionDraft(onFocusChange: _redraw),
  );

  /// Permissions first, then questions; the members of one group form a single
  /// unit, placed where its first member appears.
  List<Object> _units() {
    final units = <Object>[...widget.permissions];
    final groups = <String, List<AgentQuestion>>{};
    for (final q in widget.questions) {
      final g = q.group;
      if (g == null) {
        units.add(q);
      } else if (groups[g.id] case final members?) {
        members.add(q);
      } else {
        final members = groups[g.id] = [q];
        units.add(members);
      }
    }
    for (final members in groups.values) {
      members.sort((a, b) => a.group!.index.compareTo(b.group!.index));
    }
    return units;
  }

  TextEditingController _textControllerFor(String questionId) =>
      _textControllers.putIfAbsent(questionId, TextEditingController.new);

  Set<String> _picksFor(String questionId) =>
      _multiSelectPicks.putIfAbsent(questionId, () => <String>{});

  @override
  Widget build(BuildContext context) {
    final prompts = _units();
    if (prompts.isEmpty) return const SizedBox.shrink();

    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final first = prompts.first;
    final group = first is List<AgentQuestion> ? first : null;

    // Only a group scrolls inside a budget; the legacy prompts size to their
    // content exactly as before.
    final budget = group == null
        ? double.infinity
        : widget.maxHeight ??
              (MediaQuery.sizeOf(context).height -
                      MediaQuery.viewInsetsOf(context).bottom) *
                  _groupMaxHeightFraction;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: budget),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: theme.layer(1),
          border: Border(top: BorderSide(color: theme.borderSubtle(1))),
        ),
        child: Padding(
          padding: const EdgeInsets.all(CarbonSpacing.spacing05),
          // The panel is layer 01, so the field and checkboxes inside it
          // belong on layer 02.
          child: CarbonLayer(
            level: 2,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final stacked =
                    theme.isTouch || constraints.maxWidth < _stackBelowWidth;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            first is AgentPermissionRequest
                                ? 'Permission'
                                : group != null && group.length > 1
                                ? 'Questions'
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
                    const SizedBox(height: CarbonSpacing.spacing03),
                    if (first is AgentPermissionRequest)
                      _buildPermission(context, first, stacked),
                    if (first is AgentQuestion)
                      _buildQuestion(context, first, stacked),
                    if (group != null)
                      Flexible(
                        child: _buildGroup(context, group, stacked, budget),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGroup(
    BuildContext context,
    List<AgentQuestion> members,
    bool stacked,
    double budget,
  ) {
    final groupId = members.first.group!.id;
    for (final m in members) {
      _draftFor(m.questionId);
    }
    final stored = _tab[groupId];
    final currentId = members.any((m) => m.questionId == stored)
        ? stored!
        : members.first.questionId;
    final replyController = _replyText.putIfAbsent(
      groupId,
      TextEditingController.new,
    );

    void submit(List<AgentQuestionAnswer> answers) {
      final onGroup = widget.onQuestionGroup;
      if (onGroup != null) {
        onGroup(answers);
        return;
      }
      for (final a in answers) {
        final q = members.firstWhere((m) => m.questionId == a.questionId);
        widget.onQuestion(q, a.answer);
      }
    }

    return QuestionGroupForm(
      members: members,
      drafts: _drafts,
      currentId: currentId,
      stacked: stacked,
      focusNode: widget.inputFocusNode,
      availableHeight: budget.isFinite ? budget : null,
      replying: _replying.contains(groupId),
      replyController: replyController,
      onTab: (id) => setState(() => _tab[groupId] = id),
      onChanged: _redraw,
      onSubmit: submit,
      onReply: widget.onQuestionReply,
      onStop: widget.onStop,
      onReplyMode: (on) => setState(() {
        if (on) {
          _replying.add(groupId);
        } else {
          _replying.remove(groupId);
        }
      }),
    );
  }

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
              onPressed: () =>
                  widget.onPermission(request, options[i].optionId),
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
    return switch (question.kind) {
      'single_select' => _buildSingleSelect(context, question, stacked),
      'multi_select' => _buildMultiSelect(context, question, stacked),
      _ => _buildTextQuestion(context, question, stacked),
    };
  }

  Widget _buildTextQuestion(
    BuildContext context,
    AgentQuestion question,
    bool stacked,
  ) {
    final controller = _textControllerFor(question.questionId);
    void submit() {
      final text = controller.text.trim();
      if (text.isEmpty) return;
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

  Widget _buildSingleSelect(
    BuildContext context,
    AgentQuestion question,
    bool stacked,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _questionPrompt(context, question),
        const SizedBox(height: CarbonSpacing.spacing05),
        _buttons([
          for (var i = 0; i < question.options.length; i++)
            CarbonButton(
              label: question.options[i].label,
              kind: CarbonButtonKind.tertiary,
              expand: stacked,
              onPressed: () =>
                  widget.onQuestion(question, question.options[i].id),
            ),
        ], stacked),
      ],
    );
  }

  Widget _buildMultiSelect(
    BuildContext context,
    AgentQuestion question,
    bool stacked,
  ) {
    final picks = _picksFor(question.questionId);
    final submit = CarbonButton(
      label: 'Submit',
      expand: stacked,
      onPressed: () => widget.onQuestion(question, picks.toList()),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _questionPrompt(context, question),
        const SizedBox(height: CarbonSpacing.spacing03),
        for (final option in question.options)
          CarbonCheckbox(
            labelText: option.label,
            helperText: (option.description ?? '').isEmpty
                ? null
                : option.description,
            value: picks.contains(option.id),
            onChanged: (_) => setState(() {
              if (!picks.remove(option.id)) picks.add(option.id);
            }),
          ),
        const SizedBox(height: CarbonSpacing.spacing05),
        if (stacked)
          submit
        else
          Align(alignment: AlignmentDirectional.centerEnd, child: submit),
      ],
    );
  }
}
