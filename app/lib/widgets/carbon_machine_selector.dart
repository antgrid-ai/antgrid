import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// Header button that names the machine a Carbon surface is showing and opens
/// a radio menu to switch. Provider-free so Scheduler and Memory share it:
/// callers own the demo guard, the same-id no-op and their own `mounted`
/// check. Only valid under an `AbCarbonScope`.
class CarbonMachineSelector extends StatelessWidget {
  const CarbonMachineSelector({
    super.key,
    required this.machines,
    required this.currentId,
    required this.name,
    required this.connected,
    required this.wide,
    required this.onPicked,
  });

  final Map<String, String> machines;
  final String currentId;
  final String name;
  final bool connected;
  final bool wide;
  final ValueChanged<String> onPicked;

  @override
  Widget build(BuildContext context) {
    final colors = CarbonTheme.of(context).colors;
    final dot = colors.iconSecondary;
    return ConstrainedBox(
      // Capped only where the row has room to spare. A narrow header already
      // bounds the selector to what is left beside the title, and a cap on
      // top of that cuts a machine name to a few letters on a phone.
      constraints: wide
          ? const BoxConstraints(maxWidth: CarbonSpacing.spacing05 * 15)
          : const BoxConstraints(),
      // The dot appears only when the machine is offline, inside the trigger
      // beside the name it qualifies, so the two read and click as one
      // control. Connected is the unremarkable state and shows nothing.
      child: CarbonMenuButton(
        kind: CarbonButtonKind.ghost,
        // The name is a value, not a link.
        neutral: true,
        label: name,
        maxLines: 1,
        leading: connected
            ? null
            : DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: dot),
                ),
                child: const SizedBox.square(
                  dimension: CarbonSpacing.spacing03,
                ),
              ),
        triggerSemanticLabel:
            'Machine: $name${connected ? '' : ', offline'}, change',
        semanticLabel: 'Machines',
        entries: [
          CarbonMenuRadioGroup<String>(
            value: currentId,
            options: [
              for (final e in machines.entries)
                CarbonOption<String>(value: e.key, label: e.value),
            ],
            onChanged: onPicked,
          ),
        ],
      ),
    );
  }
}
