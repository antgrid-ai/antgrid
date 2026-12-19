import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart' show leadIsPhone, leadWaitingOnText;
import '../carbon_bottom_sheet.dart';

/// What the user chose in [showLeadPauseTaskDialog]: [waitingOn] is the reason
/// they typed, null when they left it empty.
typedef LeadPauseChoice = ({String? waitingOn});

/// Asks whether to pause [taskTitle] and, optionally, what it is waiting on.
/// Null when the user backed out; nothing is sent from here.
Future<LeadPauseChoice?> showLeadPauseTaskDialog(
  BuildContext context, {
  required String taskTitle,
}) => showCarbonModal<LeadPauseChoice>(
  context,
  presentation: leadIsPhone(context)
      ? const CarbonBottomSheetPresentation()
      : const CarbonModalPresentation.centered(),
  builder: (_) => _PauseBody(taskTitle: taskTitle),
);

// A widget of its own so the controller outlives the route builder, which
// reruns whenever the modal rebuilds.
class _PauseBody extends StatefulWidget {
  const _PauseBody({required this.taskTitle});

  final String taskTitle;

  @override
  State<_PauseBody> createState() => _PauseBodyState();
}

class _PauseBodyState extends State<_PauseBody> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(
    context,
  ).pop<LeadPauseChoice>((waitingOn: leadWaitingOnText(_controller.text)));

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return CarbonModal(
      title: widget.taskTitle,
      size: CarbonModalSize.sm,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            kLeadPauseTaskHelp,
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
          ),
          const SizedBox(height: CarbonSpacing.spacing04),
          CarbonTextInput(
            controller: _controller,
            label: kLeadWaitingOnOptional,
            placeholder: kLeadWaitingOnHint,
            maxLength: kLeadWaitingOnMax,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        CarbonModalAction(
          label: kLeadCancel,
          kind: CarbonButtonKind.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
        CarbonModalAction(label: kLeadPause, onPressed: _submit),
      ],
    );
  }
}
