import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/app_toast.dart';
import '../../lead/lead_capability.dart';
import '../../lead/lead_request_ui.dart';
import '../../lead/lead_strings.dart';
import '../../lead/open_lead.dart';
import '../../models/agent_descriptor.dart';
import '../../models/lead_state.dart';
import '../../providers/providers.dart' show warmServiceFor;
import '../../services/app_settings_service.dart';
import '../../services/lead_service.dart' show LeadActionKind;

/// Workers a new Lead may run at once until the user changes it in the chat.
const int kLeadDefaultConcurrency = 3;

/// How long a project the app just warmed may take to send its first Lead
/// state before Start reads it as having no Lead.
const Duration _kFirstStateWait = Duration(seconds: 5);

/// Starts [entryId]'s Lead with the remembered tool, with the machine's other
/// capable tools in a menu beside it, and lands in the new Lead's chat.
class LeadStartButton extends ConsumerStatefulWidget {
  const LeadStartButton({
    super.key,
    required this.entryId,
    required this.agents,
    this.kind = CarbonButtonKind.ghost,
  });

  final String entryId;

  /// What the project's machine offers; tools that cannot be a Lead are left
  /// out here.
  final List<AgentDescriptor> agents;

  /// Ghost where the action repeats on every row: Carbon keeps row actions
  /// quiet and extra row actions in an overflow menu.
  final CarbonButtonKind kind;

  @override
  ConsumerState<LeadStartButton> createState() => _LeadStartButtonState();
}

class _LeadStartButtonState extends ConsumerState<LeadStartButton> {
  bool _busy = false;

  /// Opens the project's Lead with [tool] and lands in its chat. A cold
  /// project may already have a Lead the row could not show; that one opens
  /// instead of a second.
  Future<void> _start(String tool) async {
    if (_busy) return;
    final container = ref.container;
    final entryId = widget.entryId;
    setState(() => _busy = true);
    try {
      final service = await warmServiceFor(
        container,
        entryId,
        (s) => s.leadService,
      );
      if (!mounted) return;
      if (service == null) {
        showAppToast(context, kLeadCouldNotReach, kind: ToastKind.error);
        return;
      }
      LeadStateModel? state = service.currentState;
      if (state == null) {
        try {
          state = await service.stateStream.first.timeout(
            _kFirstStateWait,
            onTimeout: () => throw TimeoutException('no lead state'),
          );
        } catch (_) {
          state = null;
        }
        if (!mounted) return;
      }
      String? sessionId;
      if (state?.isOpen == true) {
        sessionId = state!.lead!.sessionId;
      } else {
        final opened = await leadRequestOrToast(
          context,
          service,
          LeadActionKind.open,
          {'tool': tool, 'concurrency': kLeadDefaultConcurrency},
        );
        if (opened == null) return;
        sessionId = opened.result?['sessionId'] as String?;
        unawaited(
          container
              .read(appSettingsServiceProvider.notifier)
              .setLastLeadTool(tool),
        );
      }
      await openLeadChat(
        mounted ? context : null,
        container,
        entryId: entryId,
        sessionId: sessionId,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final capable = leadCapableTools(widget.agents);
    final last = ref.watch(
      appSettingsServiceProvider.select((s) => s.lastLeadTool),
    );
    final chosen =
        capable.firstWhereOrNull((d) => d.tool == last) ?? capable.firstOrNull;
    final start = CarbonButton(
      kind: widget.kind,
      size: CarbonButtonSize.small,
      label: leadsStartWith(chosen?.label ?? ''),
      maxLines: 1,
      busy: _busy,
      // Non-null while busy: the button swallows presses itself, and a null
      // handler would grey it out and drop its focus.
      onPressed: _busy
          ? () {}
          : chosen == null
          ? null
          : () => unawaited(_start(chosen.tool)),
    );
    final others = capable.where((d) => d.tool != chosen?.tool).toList();
    final picker = others.isEmpty
        ? null
        : CarbonOverflowMenu(
            size: CarbonButtonSize.small,
            icon: const CarbonIcon(CarbonIcons.overflowMenuVertical),
            semanticLabel: kLeadsMoreStartOptions,
            menuLabel: kLeadsMoreStartOptions,
            enabled: !_busy,
            entries: [
              for (final d in others)
                CarbonMenuItem(
                  label: leadsStartWith(d.label),
                  onPressed: () => unawaited(_start(d.tool)),
                ),
            ],
          );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [Flexible(child: start), ?picker],
    );
  }
}
