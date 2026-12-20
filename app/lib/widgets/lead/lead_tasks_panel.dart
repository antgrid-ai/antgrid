import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../carbon_bottom_sheet.dart';
import 'lead_decisions_panel.dart' show LeadDecisionsBody;
import 'lead_panel_focus.dart';
import 'lead_tasks_body.dart';
import 'lead_todos_panel.dart' show kLeadTodosColumnWidth;

/// The orchestrator's Tasks panel: a Tasks tab and a Decisions tab. Desktop
/// shows it over the workspace tabs; the phone presents it as a sheet.
class LeadTasksPanel extends ConsumerStatefulWidget {
  const LeadTasksPanel({
    super.key,
    required this.sessionId,
    required this.tab,
    required this.sheet,
    required this.onClose,
  });

  final String sessionId;

  /// The tab to show when the panel opens or is asked for another one.
  final LeadTasksTab tab;

  /// Presented as the phone's sheet rather than a desktop column.
  final bool sheet;
  final VoidCallback onClose;

  @override
  ConsumerState<LeadTasksPanel> createState() => _LeadTasksPanelState();
}

class _LeadTasksPanelState extends ConsumerState<LeadTasksPanel> {
  final FocusNode _panelFocus = FocusNode(
    debugLabel: 'lead tasks panel',
    skipTraversal: true,
  );
  late final LeadPanelFocusHandoff _handoff = LeadPanelFocusHandoff(
    _panelFocus,
  );
  late LeadTasksTab _tab = widget.tab;

  @override
  void initState() {
    super.initState();
    if (widget.sheet) return;
    _handoff.enter(isMounted: () => mounted);
  }

  @override
  void didUpdateWidget(LeadTasksPanel old) {
    super.didUpdateWidget(old);
    if (widget.tab != old.tab) _tab = widget.tab;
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
    final c = CarbonTheme.of(context).colors;
    final body = switch (_tab) {
      LeadTasksTab.tasks => LeadTasksBody(
        state: state,
        sessionId: widget.sessionId,
        sheet: widget.sheet,
      ),
      LeadTasksTab.decisions => LeadDecisionsBody(
        state: state,
        sessionId: widget.sessionId,
        sheet: widget.sheet,
      ),
    };

    final panel = Semantics(
      container: true,
      label: kLeadTasksAria,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: widget.sheet ? MainAxisSize.min : MainAxisSize.max,
        children: [
          _header(),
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

  Widget _header() => Padding(
    padding: const EdgeInsets.only(
      left: CarbonSpacing.spacing05,
      top: CarbonSpacing.spacing03,
      bottom: CarbonSpacing.spacing03,
      right: CarbonSpacing.spacing03,
    ),
    child: Row(
      children: [
        Expanded(
          child: CarbonContentSwitcher<LeadTasksTab>(
            size: CarbonContentSwitcherSize.small,
            expand: true,
            semanticLabel: kLeadTasksAria,
            options: const [
              CarbonOption(value: LeadTasksTab.tasks, label: kLeadTasksAria),
              CarbonOption(
                value: LeadTasksTab.decisions,
                label: kLeadDecisionsTitle,
              ),
            ],
            value: _tab,
            onChanged: (value) => setState(() => _tab = value),
          ),
        ),
        CarbonButton.iconOnly(
          icon: const CarbonIcon(CarbonIcons.close),
          semanticLabel: widget.sheet
              ? kLeadClosePanelAriaPhone
              : kLeadClosePanelAria,
          kind: CarbonButtonKind.ghost,
          onPressed: widget.onClose,
        ),
      ],
    ),
  );
}

/// Presents the Tasks panel as the phone's sheet.
Future<void> showLeadTasksSheet(
  BuildContext context, {
  required String sessionId,
  LeadTasksTab tab = LeadTasksTab.tasks,
}) => showCarbonModal<void>(
  context,
  presentation: const CarbonBottomSheetPresentation(),
  builder: (sheetContext) => LeadTasksPanel(
    sessionId: sessionId,
    tab: tab,
    sheet: true,
    onClose: () => Navigator.of(sheetContext).pop(),
  ),
);
