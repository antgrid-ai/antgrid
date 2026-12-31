import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/memory.dart' show MemoryTarget;
import '../carbon_disclosure_button.dart';
import 'lead_decision_row.dart'
    show
        leadDecisionInstructionsTarget,
        openLeadDecisionInstructions,
        showLeadDecisionTaskMenu;

/// What a list of decisions can do. [readOnly] shows them on a draft card,
/// where nothing is approved or changed by the list.
enum LeadDecisionListMode { task, project, unused, readOnly, lead }

/// Decisions as a block of items: the words, the quote they rest on and why,
/// with a menu per live item and a fold for the ones that ended.
class LeadDecisionList extends ConsumerStatefulWidget {
  const LeadDecisionList({
    super.key,
    required this.live,
    this.ended = const [],
    required this.mode,
  });

  final List<LeadDecisionModel> live;
  final List<LeadDecisionModel> ended;
  final LeadDecisionListMode mode;

  @override
  ConsumerState<LeadDecisionList> createState() => _LeadDecisionListState();
}

class _LeadDecisionListState extends ConsumerState<LeadDecisionList> {
  bool _earlierOpen = false;
  final Map<String, GlobalKey> _keys = {};

  GlobalKey _keyFor(String id) => _keys.putIfAbsent(id, GlobalKey.new);

  void _reveal(String id) {
    final target = _keys[id]?.currentContext;
    if (target != null) Scrollable.ensureVisible(target);
  }

  @override
  Widget build(BuildContext context) {
    final liveById = {for (final d in widget.live) d.id: d};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final d in widget.live)
          _Item(
            key: _keyFor(d.id),
            decision: d,
            mode: widget.mode,
            replacement: null,
            onReveal: null,
          ),
        if (widget.ended.isNotEmpty) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: CarbonDisclosureButton(
              label: leadDecisionsEarlier(widget.ended.length),
              size: CarbonButtonSize.small,
              open: _earlierOpen,
              onPressed: () => setState(() => _earlierOpen = !_earlierOpen),
            ),
          ),
          if (_earlierOpen)
            for (final d in widget.ended)
              _Item(
                key: ValueKey('ended-${d.id}'),
                decision: d,
                mode: LeadDecisionListMode.readOnly,
                replacement: d.replacedBy == null
                    ? null
                    : liveById[d.replacedBy],
                onReveal: _reveal,
              ),
        ],
      ],
    );
  }
}

class _Item extends ConsumerStatefulWidget {
  const _Item({
    super.key,
    required this.decision,
    required this.mode,
    required this.replacement,
    required this.onReveal,
  });

  final LeadDecisionModel decision;
  final LeadDecisionListMode mode;
  final LeadDecisionModel? replacement;
  final void Function(String id)? onReveal;

  @override
  ConsumerState<_Item> createState() => _ItemState();
}

class _ItemState extends ConsumerState<_Item> {
  final GlobalKey _menuKey = GlobalKey();

  String? _tag() => switch (widget.decision.state) {
    LeadDecisionState.replaced => kLeadDecisionReplacedTag,
    LeadDecisionState.undone => kLeadDecisionUndoneTag,
    LeadDecisionState.dropped => kLeadDecisionRemovedTag,
    _ => null,
  };

  void _openMenu(MemoryTarget? everyProject) {
    final box = _menuKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final at = box.localToGlobal(Offset(0, box.size.height));
    final actions = LeadActions.of(context, ref);
    final state = ref.read(focusedLeadStateProvider);
    final d = widget.decision;
    final taskScoped = widget.mode == LeadDecisionListMode.task;
    final flipLabel = switch (widget.mode) {
      LeadDecisionListMode.task => kLeadDecisionMakeProject,
      LeadDecisionListMode.project => kLeadDecisionPickTask,
      _ => kLeadDecisionMoveToTask,
    };
    showCarbonMenuAt(context, at, [
      // A decision about how the lead reports belongs to no task and is never
      // sent to an agent, so it has nowhere to move to.
      if (widget.mode != LeadDecisionListMode.lead)
        CarbonMenuItem(
          label: flipLabel,
          onPressed: () {
            if (taskScoped) {
              unawaited(actions.setDecisionScope(d.id, 'project'));
            } else if (mounted) {
              showLeadDecisionTaskMenu(context, at, actions, state, d.id);
            }
          },
        ),
      if (everyProject != null)
        CarbonMenuItem(
          label: kLeadDecisionEveryProject,
          onPressed: () {
            if (mounted) openLeadDecisionInstructions(context, everyProject, d);
          },
        ),
      CarbonMenuItem(
        label: kLeadDecisionUndo,
        onPressed: () => unawaited(actions.undoDecision(d.id)),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final d = widget.decision;
    final ended = !d.isLive;
    final strike = ended ? TextDecoration.lineThrough : null;
    final tag = _tag();
    final replacement = widget.replacement;
    final reveal = widget.onReveal;
    final menu = !ended && widget.mode != LeadDecisionListMode.readOnly;
    final everyProject = menu ? leadDecisionInstructionsTarget(ref, d) : null;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing02),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  d.text,
                  style: t.typography.body.copyWith(
                    color: ended ? c.textSecondary : c.textPrimary,
                    decoration: strike,
                  ),
                ),
                if (d.quote.isNotEmpty)
                  Text(
                    d.quoteClipped ? '“${d.quote}…”' : '“${d.quote}”',
                    style: t.typography.body.copyWith(
                      color: c.textSecondary,
                      decoration: strike,
                    ),
                  ),
                if (d.why != null && d.why!.isNotEmpty)
                  Text(
                    leadDecisionWhy(d.why!),
                    style: t.typography.helper.copyWith(color: c.textHelper),
                  ),
                if (tag != null)
                  Text(
                    tag,
                    style: t.typography.helper.copyWith(color: c.textHelper),
                  ),
                if (replacement != null && reveal != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: CarbonLink(
                      label: leadDecisionReplacedBy(replacement.text),
                      size: CarbonLinkSize.small,
                      button: true,
                      onPressed: () => reveal(replacement.id),
                    ),
                  ),
              ],
            ),
          ),
          if (menu)
            KeyedSubtree(
              key: _menuKey,
              child: CarbonButton.iconOnly(
                icon: const CarbonIcon(CarbonIcons.overflowMenuVertical),
                semanticLabel: kLeadDecisionMenuAria,
                kind: CarbonButtonKind.ghost,
                onPressed: () => _openMenu(everyProject),
              ),
            ),
        ],
      ),
    );
  }
}
