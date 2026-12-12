import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../format.dart';
import '../transcript_carbon_kit.dart';
import '../transcript_rows.dart';

class WorkingRow extends StatefulWidget {
  final WorkingRowData data;
  final VoidCallback onStop;
  const WorkingRow({super.key, required this.data, required this.onStop});

  @override
  State<WorkingRow> createState() => _WorkingRowState();
}

class _WorkingRowState extends State<WorkingRow> {
  Timer? _timer;
  // Elapsed accumulates via ticks (seeded once from the receipt stamp) rather
  // than re-reading DateTime.now() in build — FakeAsync advances timers but
  // not the wall clock, so a now()-derived label would freeze in widget tests.
  late Duration _elapsed = widget.data.startedAt == null
      ? Duration.zero
      : DateTime.now().difference(widget.data.startedAt!);

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsed += const Duration(seconds: 1));
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final label = widget.data.waitingOnUser
        ? 'Waiting for you'
        : 'Working for ${formatDuration(_elapsed)}';
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: CarbonSpacing.spacing03,
        vertical: CarbonSpacing.spacing02,
      ),
      child: Row(
        children: [
          const CarbonSpinner(size: TranscriptDisclosureRow.iconSlot),
          const SizedBox(width: CarbonSpacing.spacing03),
          Expanded(
            child: Text(
              label,
              style: theme.typography.label.copyWith(
                color: theme.colors.textSecondary,
              ),
            ),
          ),
          // A phone's composer swaps its send key for Stop while a turn runs,
          // a thumb's reach from here, so a second Stop would only compete.
          if (!theme.isTouch)
            CarbonButton(
              label: 'Stop',
              kind: CarbonButtonKind.dangerGhost,
              size: CarbonButtonSize.small,
              onPressed: widget.onStop,
            ),
        ],
      ),
    );
  }
}
