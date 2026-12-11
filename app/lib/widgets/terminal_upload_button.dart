import 'dart:typed_data';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';

import '../services/upload_service.dart';
import '../util/detached.dart';
import '../utils/platform_utils.dart';

class PickedUpload {
  final String name;
  final Uint8List bytes;
  const PickedUpload({required this.name, required this.bytes});
}

/// Where an attach gesture picks from. [photos] exists because the iOS Files
/// picker cannot reach the photo library, which is where screenshots live.
enum AttachSource { files, photos }

/// Replaces [pickUploadFile] in a test: set it in `setUp`, clear it in
/// `tearDown`.
@visibleForTesting
Future<PickedUpload?> Function(AttachSource source)?
debugPickUploadFileOverride;

/// Codes image_picker raises only after the user has chosen a photo, when the
/// chosen asset cannot be loaded or written out (iOS PHPicker's save operation
/// and Android's URI resolution). Permission and re-entrancy codes are absent:
/// those mean the picker never produced a selection.
const _photoLoadFailureCodes = {
  'invalid_image',
  'invalid_source',
  'create_error',
  'no_valid_image_uri',
  'no_valid_media_uri',
};

Future<XFile?> _pickPhoto() async {
  // requestFullMetadata false keeps iOS from asking for library access.
  // iOS re-encodes every pick but PNG and GIF (HEIC included) as JPEG at
  // quality 1.0, which can push a large photo past the upload cap, so the
  // quality and size are bounded there; PNG screenshots are unaffected because
  // iOS keeps their pngData and ignores quality. Android is left unbounded:
  // its ImageResizer re-encodes to JPEG under the original .png/.heic name
  // whenever any of these is set.
  final bounded = defaultTargetPlatform == TargetPlatform.iOS;
  try {
    return await ImagePicker().pickImage(
      source: ImageSource.gallery,
      requestFullMetadata: false,
      imageQuality: bounded ? 90 : null,
      maxWidth: bounded ? 4096 : null,
      maxHeight: bounded ? 4096 : null,
    );
  } on PlatformException catch (e) {
    if (_photoLoadFailureCodes.contains(e.code)) {
      throw UploadException('PHOTO_UNAVAILABLE', e.message ?? e.code);
    }
    rethrow;
  }
}

/// Opens the picker for [source] and reads the selection into memory.
/// Null when the user cancels. Throws [UploadException] `TOO_LARGE` when the
/// file's stat length exceeds the cap, so an oversized pick is rejected before
/// it's read into memory (readAsBytes would otherwise buffer the whole file),
/// and `READ_FAILED` when the picked file cannot be read, so the user is not
/// told the picker failed to open when it did.
Future<PickedUpload?> pickUploadFile([
  AttachSource source = AttachSource.files,
]) async {
  final override = debugPickUploadFileOverride;
  if (override != null) return override(source);
  final file = switch (source) {
    AttachSource.files => await openFile(),
    AttachSource.photos => await _pickPhoto(),
  };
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
  final Uint8List bytes;
  try {
    bytes = await file.readAsBytes();
  } catch (_) {
    throw UploadException('READ_FAILED', file.name);
  }
  return PickedUpload(name: file.name, bytes: bytes);
}

/// The attach trigger on a phone or tablet: the attachment glyph opens a menu
/// of [AttachSource]s. Desktop keeps a plain button, because there the Files
/// picker already reaches every image on the machine.
///
/// [onSelected] runs after the menu has closed. It is a `void` callback, so the
/// caller owns wrapping async work in `detached`.
class AttachSourceMenu extends StatefulWidget {
  const AttachSourceMenu({
    super.key,
    required this.onSelected,
    this.enabled = true,
    this.semanticLabel = 'Attach file',
  });

  final void Function(AttachSource source) onSelected;
  final bool enabled;
  final String semanticLabel;

  @override
  State<AttachSourceMenu> createState() => _AttachSourceMenuState();
}

class _AttachSourceMenuState extends State<AttachSourceMenu> {
  final FocusNode _trigger = FocusNode(debugLabel: 'AttachSourceMenu trigger');

  /// What held focus when the menu opened, normally the composer's text field
  /// or the terminal's prompt box. The menu autofocuses its first row and
  /// hands focus back to the trigger on close, which would otherwise leave the
  /// text field unfocused and the phone keyboard down.
  FocusNode? _focusBeforeOpen;

  @override
  void didUpdateWidget(AttachSourceMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Disabling the trigger closes an open menu with neither an activation nor
    // a dismissal, so neither restore path runs. The popup hands focus to the
    // trigger as it closes, hence after this frame.
    if (oldWidget.enabled && !widget.enabled && _focusBeforeOpen != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _restoreFocus();
      });
    }
  }

  @override
  void dispose() {
    _trigger.dispose();
    super.dispose();
  }

  // The menu's rows take focus in a post-frame callback, so primaryFocus is
  // still the pre-menu owner when the open is reported.
  void _opened(bool open) {
    if (!open) return;
    final node = FocusManager.instance.primaryFocus;
    _focusBeforeOpen = (node == null || node == _trigger || node is FocusScopeNode)
        ? null
        : node;
  }

  void _restoreFocus() {
    final node = _focusBeforeOpen;
    _focusBeforeOpen = null;
    if (node == null || node.hasFocus) return;
    if (!(node.context?.mounted ?? false) || !node.canRequestFocus) return;
    node.requestFocus();
  }

  void _select(AttachSource source) {
    // Item activation closes the menu without reporting a dismissal, and the
    // trigger takes focus back just before this runs.
    _restoreFocus();
    widget.onSelected(source);
  }

  @override
  Widget build(BuildContext context) => CarbonOverflowMenu(
    icon: const CarbonIcon(CarbonIcons.attachment),
    semanticLabel: widget.semanticLabel,
    menuLabel: 'Attach from',
    enabled: widget.enabled,
    focusNode: _trigger,
    onOpenChanged: _opened,
    onDismissed: (_) => _restoreFocus(),
    // Both triggers sit at the bottom of the screen.
    preferAbove: true,
    alignment: CarbonPopupAlignment.start,
    entries: [
      CarbonMenuItem(
        label: 'Photos',
        icon: const CarbonIcon(CarbonIcons.image),
        onPressed: () => _select(AttachSource.photos),
      ),
      CarbonMenuItem(
        label: 'Files',
        icon: const CarbonIcon(CarbonIcons.document),
        onPressed: () => _select(AttachSource.files),
      ),
    ],
  );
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
/// Phones and tablets get an [AttachSourceMenu] rather than a plain button: the
/// Files picker cannot reach the Photos library on iOS.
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

  final Future<PickedUpload?> Function(AttachSource source) pick;
  final Future<void> Function(PickedUpload picked) onPicked;
  final bool busy;
  final Future<void> Function(AttachSource source)? onAttach;
  final void Function(String message) onError;

  @override
  State<TerminalUploadButton> createState() => _TerminalUploadButtonState();
}

class _TerminalUploadButtonState extends State<TerminalUploadButton> {
  /// The picker is open before anything reaches the shared pipeline, so
  /// [TerminalUploadButton.busy] cannot cover this window on its own.
  bool _picking = false;

  Future<void> _run(AttachSource source) async {
    if (_picking || widget.busy) return;
    setState(() => _picking = true);
    try {
      await (widget.onAttach?.call(source) ??
          runFilePick(
            pick: () => widget.pick(source),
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
      child: isMobilePlatform
          ? AttachSourceMenu(
              enabled: !busy,
              onSelected: (source) => detached(
                'TerminalUploadButton',
                'attach file',
                () => _run(source),
              ),
            )
          : CarbonButton.iconOnly(
              icon: const CarbonIcon(CarbonIcons.attachment),
              semanticLabel: 'Attach file',
              onPressed: busy
                  ? null
                  : () => detached(
                      'TerminalUploadButton',
                      'attach file',
                      () => _run(AttachSource.files),
                    ),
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
