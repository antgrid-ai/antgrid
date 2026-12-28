import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// = the bridge's PERMISSION_NOTE_MAX: a longer reason is refused there.
const int kDenyReasonMax = 2000;

const String kDenyReasonLabel = 'What should it do instead?';
const String kDenyReasonDeny = 'Deny';
const String kDenyReasonCancel = 'Cancel';

/// What a Deny button opens: an optional reason the agent reads with the
/// refusal. Left empty, Deny refuses as it always did.
class DenyReasonForm extends StatefulWidget {
  const DenyReasonForm({
    super.key,
    required this.onDeny,
    required this.onCancel,
    this.stacked = false,
    this.busy = false,
  });

  /// Called with the trimmed reason, or null when the field is empty.
  final void Function(String? note) onDeny;
  final VoidCallback onCancel;

  /// One full-width button per line, for a phone or a narrow pane.
  final bool stacked;

  /// The refusal is being sent: Deny spins and neither button acts again.
  final bool busy;

  @override
  State<DenyReasonForm> createState() => _DenyReasonFormState();
}

class _DenyReasonFormState extends State<DenyReasonForm> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _deny() {
    if (widget.busy) return;
    final note = _controller.text.trim();
    widget.onDeny(note.isEmpty ? null : note);
  }

  @override
  Widget build(BuildContext context) {
    final cancel = CarbonButton(
      label: kDenyReasonCancel,
      kind: CarbonButtonKind.ghost,
      expand: widget.stacked,
      onPressed: widget.busy ? null : widget.onCancel,
    );
    final deny = CarbonButton(
      label: kDenyReasonDeny,
      kind: CarbonButtonKind.danger,
      expand: widget.stacked,
      busy: widget.busy,
      onPressed: _deny,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        CarbonTextInput(
          controller: _controller,
          label: kDenyReasonLabel,
          showOptional: true,
          autofocus: true,
          maxLength: kDenyReasonMax,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _deny(),
        ),
        const SizedBox(height: CarbonSpacing.spacing03),
        if (widget.stacked) ...[
          deny,
          const SizedBox(height: CarbonSpacing.spacing03),
          cancel,
        ] else
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                deny,
                const SizedBox(width: CarbonSpacing.spacing03),
                cancel,
              ],
            ),
          ),
      ],
    );
  }
}
