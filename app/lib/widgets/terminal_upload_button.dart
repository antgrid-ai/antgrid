import 'dart:typed_data';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';

import '../services/upload_service.dart';
import '../util/detached.dart';

class PickedUpload {
  final String name;
  final Uint8List bytes;
  const PickedUpload({required this.name, required this.bytes});
}

/// Opens the platform file picker and reads the selection into memory.
/// Null when the user cancels. Throws [UploadException] `TOO_LARGE` when the
/// file's stat length exceeds the cap, so an oversized pick is rejected before
/// it's read into memory (readAsBytes would otherwise buffer the whole file).
Future<PickedUpload?> pickUploadFile() async {
  final file = await openFile();
  if (file == null) return null;
  try {
    if (await file.length() > UploadService.kMaxUploadBytes) {
      throw UploadException('TOO_LARGE', file.name);
    }
  } on UploadException {
    rethrow;
  } catch (_) {
    // length() unsupported on this platform — fall through to the byte check.
  }
  return PickedUpload(name: file.name, bytes: await file.readAsBytes());
}

/// Runs the pick step and hands the result to [onPicked]. Never throws — a
/// picker failure is reported through [onError] — so both attach affordances
/// share one interpretation of a cancelled, oversized or unavailable picker.
Future<void> runFilePick({
  required Future<PickedUpload?> Function() pick,
  required Future<void> Function(PickedUpload picked) onPicked,
  required void Function(String message) onError,
}) async {
  PickedUpload? picked;
  try {
    picked = await pick();
  } on UploadException catch (e) {
    // e.g. TOO_LARGE rejected by the picker before reading the file; the
    // exception's message carries the name the picker reported.
    onError(uploadErrorText(e, e.message));
    return;
  } catch (_) {
    onError('Could not open the file picker');
    return;
  }
  if (picked == null) return;
  try {
    await onPicked(picked);
  } catch (error) {
    // Both call sites start this from a VoidCallback, which discards the
    // future — an escaping rejection would reach PlatformDispatcher.onError as
    // a fatal instead of the message the user is owed.
    onError(uploadErrorText(error, picked.name));
  }
}

/// "Upload" entry for the terminal quick-actions bar (mobile/web). Picks a
/// file and hands it to [onPicked], which uploads it and types the returned
/// host path — the terminal-mode analogue of desktop drag-drop.
///
/// [busy] comes from the shared attachment pipeline rather than local state, so
/// a paste or drop already in flight disables this button too.
///
/// All dependencies are injected so the widget is testable without a picker,
/// a session, or the Ghostty engine.
class TerminalUploadButton extends StatefulWidget {
  const TerminalUploadButton({
    super.key,
    required this.pick,
    required this.onPicked,
    required this.busy,
    required this.onError,
    this.onAttach,
  });

  final Future<PickedUpload?> Function() pick;
  final Future<void> Function(PickedUpload picked) onPicked;
  final bool busy;
  final Future<void> Function()? onAttach;
  final void Function(String message) onError;

  @override
  State<TerminalUploadButton> createState() => _TerminalUploadButtonState();
}

class _TerminalUploadButtonState extends State<TerminalUploadButton> {
  /// The picker is open before anything reaches the shared pipeline, so
  /// [TerminalUploadButton.busy] cannot cover this window on its own.
  bool _picking = false;

  Future<void> _run() async {
    if (_picking || widget.busy) return;
    setState(() => _picking = true);
    try {
      await (widget.onAttach?.call() ??
          runFilePick(
            pick: widget.pick,
            onPicked: widget.onPicked,
            onError: widget.onError,
          ));
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // The shared upload strip is the one progress readout, so a busy key is
    // disabled rather than animated.
    final busy = _picking || widget.busy;
    return ColoredBox(
      color: CarbonTheme.of(context).colors.layer01,
      child: CarbonButton.iconOnly(
        icon: const CarbonIcon(CarbonIcons.attachment),
        semanticLabel: 'Attach file',
        onPressed: busy
            ? null
            : () => detached('TerminalUploadButton', 'attach file', _run),
      ),
    );
  }
}

/// The desktop attach affordance: a floating button for the terminal's overlay
/// stack.
///
/// Desktop gets this instead of the quick-actions bar because the rest of that
/// bar (zoom steps, control keys, the IME toggle) exists only for a device with
/// no physical keyboard, while attaching is the one thing a desktop driving a
/// REMOTE agent cannot otherwise do — its clipboard and its files live on the
/// wrong machine.
class TerminalAttachOverlayButton extends StatefulWidget {
  const TerminalAttachOverlayButton({
    super.key,
    required this.pick,
    required this.onPicked,
    required this.busy,
    required this.onError,
    this.onAttach,
  });

  final Future<PickedUpload?> Function() pick;
  final Future<void> Function(PickedUpload picked) onPicked;
  final bool busy;
  final Future<void> Function()? onAttach;
  final void Function(String message) onError;

  @override
  State<TerminalAttachOverlayButton> createState() =>
      _TerminalAttachOverlayButtonState();
}

class _TerminalAttachOverlayButtonState
    extends State<TerminalAttachOverlayButton> {
  bool _picking = false;

  Future<void> _run() async {
    if (_picking || widget.busy) return;
    setState(() => _picking = true);
    try {
      await (widget.onAttach?.call() ??
          runFilePick(
            pick: widget.pick,
            onPicked: widget.onPicked,
            onError: widget.onError,
          ));
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _picking || widget.busy;
    // A tertiary button has no fill of its own, and this one floats over
    // terminal output.
    return ColoredBox(
      color: CarbonTheme.of(context).colors.background,
      child: CarbonButton.iconOnly(
        icon: const CarbonIcon(CarbonIcons.attachment),
        semanticLabel: 'Attach a file for the agent',
        kind: CarbonButtonKind.tertiary,
        onPressed: busy
            ? null
            : () => detached('TerminalAttachOverlayButton', 'attach file', _run),
      ),
    );
  }
}
