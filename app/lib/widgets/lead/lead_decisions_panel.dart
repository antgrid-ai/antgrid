import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../carbon_bottom_sheet.dart';
import 'lead_decision_list.dart';
import 'lead_panel_focus.dart';
import 'lead_todos_panel.dart' show kLeadTodosColumnWidth;

/// How many decisions the Decisions panel lists, live ones only.
int leadPanelDecisionCount(LeadStateModel s) =>
    s.projectLive.length + s.leadLive.length + s.unused.length;

/// Whether the Decisions panel has anything to show, ended ones included.
bool leadHasPanelDecisions(LeadStateModel s) =>
    leadPanelDecisionCount(s) > 0 ||
    s.projectEnded.isNotEmpty ||
    s.leadEnded.isNotEmpty;

/// The decisions that are not one task's own: those for every task, how the
/// lead reports, and those not on a task yet. A task's own decisions stay in
/// its task panel. Desktop shows it over the workspace tabs; the phone
/// presents it as a sheet.
class LeadDecisionsPanel extends ConsumerStatefulWidget {
  const LeadDecisionsPanel({
    super.key,
    required this.sheet,
    required this.onClose,
  });

  /// Presented as the phone's sheet rather than a desktop column.
  final bool sheet;
  final VoidCallback onClose;

  @override
  ConsumerState<LeadDecisionsPanel> createState() =>
      _LeadDecisionsPanelState();
}

class _LeadDecisionsPanelState extends ConsumerState<LeadDecisionsPanel> {
  final FocusNode _panelFocus = FocusNode(
    debugLabel: 'lead decisions panel',
    skipTraversal: true,
  );
  late final LeadPanelFocusHandoff _handoff = LeadPanelFocusHandoff(
    _panelFocus,
  );

  @override
  void initState() {
    super.initState();
    if (widget.sheet) return;
    _handoff.enter(isMounted: () => mounted);
  }

  @override
  void dispose() {
    _handoff.leave();
    _panelFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(focusedLeadStateProvider);
    // A reconnect briefly yields no state; keeping the shell avoids closing
    // the panel under someone reading it.
    if (state == null) {
      return const Center(child: CarbonLoading(size: CarbonLoadingSize.small));
    }
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final empty = t.typography.body.copyWith(color: c.textSecondary);

    final body = Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _heading(t, leadProjectDecisionsTitle(state.projectLive.length)),
          if (state.projectLive.isEmpty && state.projectEnded.isEmpty)
            Text(kLeadProjectDecisionsEmpty, style: empty)
          else
            LeadDecisionList(
              live: state.projectLive,
              ended: state.projectEnded,
              mode: LeadDecisionListMode.project,
            ),
          const SizedBox(height: CarbonSpacing.spacing05),
          _heading(t, leadReportingDecisionsTitle(state.leadLive.length)),
          if (state.leadLive.isEmpty && state.leadEnded.isEmpty)
            Text(kLeadReportingDecisionsEmpty, style: empty)
          else
            LeadDecisionList(
              live: state.leadLive,
              ended: state.leadEnded,
              mode: LeadDecisionListMode.lead,
            ),
          if (state.unused.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            _heading(t, leadUnusedDecisionsTitle(state.unused.length)),
            LeadDecisionList(
              live: state.unused,
              mode: LeadDecisionListMode.unused,
            ),
          ],
        ],
      ),
    );

    final panel = Semantics(
      container: true,
      label: kLeadDecisionsTitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: widget.sheet ? MainAxisSize.min : MainAxisSize.max,
        children: [
          _header(t),
          Flexible(child: SingleChildScrollView(child: body)),
        ],
      ),
    );
    if (widget.sheet) return ColoredBox(color: c.layer01, child: panel);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
      },
      child: Focus(
        focusNode: _panelFocus,
        child: Align(
          alignment: AlignmentDirectional.topStart,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kLeadTodosColumnWidth),
            child: panel,
          ),
        ),
      ),
    );
  }

  Widget _heading(CarbonThemeData t, String text) => Padding(
    padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: t.typography.label.copyWith(color: t.colors.textSecondary),
      ),
    ),
  );

  Widget _header(CarbonThemeData t) => Padding(
    padding: const EdgeInsets.only(
      left: CarbonSpacing.spacing05,
      top: CarbonSpacing.spacing03,
      bottom: CarbonSpacing.spacing03,
      right: CarbonSpacing.spacing03,
    ),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              kLeadDecisionsTitle,
              style: t.typography.heading.copyWith(color: t.colors.textPrimary),
            ),
          ),
        ),
        CarbonButton.iconOnly(
          icon: const CarbonIcon(CarbonIcons.close),
          semanticLabel: kLeadCloseDecisionsAria,
          kind: CarbonButtonKind.ghost,
          onPressed: widget.onClose,
        ),
      ],
    ),
  );
}

/// Presents the decisions as the phone's sheet.
Future<void> showLeadDecisionsSheet(BuildContext context) =>
    showCarbonModal<void>(
      context,
      presentation: const CarbonBottomSheetPresentation(),
      builder: (sheetContext) => LeadDecisionsPanel(
        sheet: true,
        onClose: () => Navigator.of(sheetContext).pop(),
      ),
    );
