import 'dart:convert';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:collection/collection.dart';

import '../../design/app_toast.dart';
import '../../models/agent_event.dart';
import '../../models/capability_catalog.dart';
import '../../models/file_tree_models.dart';
import '../../providers/agent_transport.dart';
import '../../providers/capability_catalog.dart';
import '../../providers/chat_composer_drafts.dart';
import '../../providers/composer_handoff.dart';
import '../../providers/demo_mode.dart';
import '../../providers/providers.dart';
import '../../providers/sessions.dart';
import '../../providers/upload_target.dart';
import '../../services/agent_session_service.dart';
import '../../services/clipboard_image_reader.dart';
import '../../services/file_service.dart';
import '../../services/upload_service.dart';
import '../../util/ab_log.dart';
import '../../util/detached.dart';
import '../../util/image_probe.dart';
import '../../util/image_thumbnail.dart';
import '../../utils/platform_utils.dart';
import '../attach_progress.dart';
import '../attachment_preview_dialog.dart';
import '../composer/carbon_composer_frame.dart';
import '../composer/carbon_prompt_parts.dart';
import '../markup/image_markup_editor.dart';
import '../terminal_upload_button.dart';
import 'composer/composer_attachments.dart';
import 'composer/composer_controller.dart';
import 'composer/rich_composer.dart';
import 'composer_override.dart';
import 'composer_selectors.dart';
import 'file_mention_suggestions.dart';
import 'slash_suggestions.dart';

/// Horizontal inset of the prompt, the same as the New Session composer's, so
/// the prompt column sits at the same x in both composers.
const double _promptInset = CarbonSpacing.spacing03 + CarbonSpacing.spacing05;

/// The transcript's prompt composer: draft, attachments, slash and @-mention
/// suggestions, and the surface chrome around them.
///
/// It owns every piece of state a keystroke touches, so typing rebuilds this
/// subtree and never the transcript list above it. It reads the session's
/// running flag, capabilities and usage itself rather than taking them from the
/// parent for the same reason: a parent that handed them down would have to
/// rebuild to do it.
///
/// Size changes (a draft growing a line, a suggestion panel opening) are
/// announced with a [SizeChangedLayoutNotification] so the transcript can keep
/// its newest row in view.
class TranscriptComposer extends ConsumerStatefulWidget {
  final String sessionId;

  const TranscriptComposer({super.key, required this.sessionId});

  @override
  ConsumerState<TranscriptComposer> createState() => _TranscriptComposerState();
}

class _TranscriptComposerState extends ConsumerState<TranscriptComposer> {
  late final ComposerController _input;

  // RichComposer installs the key handler on this node; _onComposerKey runs
  // as its prelude so suggestion nav keeps priority over smart-enter send.
  final _inputFocus = FocusNode();

  // Mirrors _inputFocus for the prompt marker and the send key; the frame
  // tracks focus itself (CarbonComposerFrame).
  bool _inputFocused = false;
  List<AgentCapabilityCommand> _suggestions = const [];
  int _suggestionIndex = 0;
  bool _suggestionsDismissed = false;
  List<FileMention> _mentionSuggestions = const [];
  int _mentionIndex = 0;
  bool _mentionDismissed = false;
  // True while a `file:find` this mention token issued is in flight — gates
  // the panel's "Searching…" row so an empty [_mentionSuggestions] mid-fetch
  // never reads as "no matches" (see [_maybeFindMentions]).
  bool _mentionLoading = false;
  // Set from `file:find-result.error` (or a transport failure): a listing the
  // bridge aborted answers with zero entries too, so without it a search that
  // never ran renders as "No matching files".
  String? _mentionError;
  // The query [_maybeFindMentions] last issued a find for, so a listener tick
  // that changed only the caret (not the token text) doesn't restart the
  // debounce and delay every result forever.
  String? _mentionIssuedQuery;
  // Bumped on every issued find; a callback that lands after a newer one has
  // already been issued for a DIFFERENT query drops its result instead of
  // clobbering the fresher one — belt-and-suspenders alongside
  // [FileService.find]'s own supersede-by-requestId.
  int _mentionRequestGen = 0;
  AgentCapabilities? _capabilities;
  // Signature of the last catalog persisted for this session, so the post-frame
  // remember runs once per distinct catalog rather than on every rebuild.
  String? _lastCachedSig;
  // AgentSessionService replaces the capabilities object wholesale on each
  // frame and never mutates one, so the same instance under the same key can
  // only re-derive the signature already held in [_lastCachedSig], and this
  // build runs on every composer keystroke.
  AgentCapabilities? _lastSigCaps;
  String? _lastSigKey;
  // The session's shared list (see ChatComposerDrafts.attachmentsFor), so held
  // images outlive this State.
  late final List<ComposerAttachment> _attachments;

  // True from pressing send with held images until they are all uploaded and
  // the prompt is out, or one fails. A second press in that window must not
  // start a second upload pass over the same chips.
  bool _sending = false;

  late final ChatComposerDrafts _drafts;
  late final ValueListenable<int> _attachmentsSignal;

  // Resolved in build and kept for the handlers: a registrant may watch
  // providers, which is only legal during build.
  ComposerOverride? _override;
  bool _overrideBusy = false;

  void _onAttachmentsChanged() {
    if (mounted) setState(() {});
  }

  /// Changes a chip on the session's shared list and repaints every composer
  /// showing it, this one included, whether or not this one is still mounted.
  void _mutateAttachments(VoidCallback change) {
    change();
    _drafts.attachmentsChanged(widget.sessionId);
  }
  late final ProviderContainer _container;

  /// The exact callback published to [focusAgentInputProvider], held so dispose
  /// retracts ITS OWN and never the next view's — a session flipping to
  /// terminal mode mounts that view before this one is disposed.
  late final VoidCallback _publishedFocusInput = _inputFocus.requestFocus;

  @override
  void initState() {
    super.initState();
    // Pinned, not re-read in dispose: at app teardown the ProviderScope above
    // is disposed before this State is, and reading a provider from a dead
    // container throws.
    _drafts = ref.read(chatComposerDraftsProvider);
    _input = _drafts.forSession(widget.sessionId);
    _attachments = _drafts.attachmentsFor(widget.sessionId);
    _attachmentsSignal = _drafts.attachmentsSignal(widget.sessionId)
      ..addListener(_onAttachmentsChanged);
    _input.addListener(_onInputChanged);
    _inputFocus.addListener(_onInputFocusChanged);
    _container = ref.container;
    // Post-frame: publishing writes a provider, which must not happen during
    // initState. Same registration shape as WorkspaceShell's own hooks.
    //
    // Retracted in dispose rather than deactivate, unlike those: this view sits
    // inside the GlobalKey-reparented AgentPanel, so deactivate fires on every
    // desktop panel-mode toggle and would leave the agent unfocusable after one.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(focusAgentInputProvider.notifier).set(_publishedFocusInput);
    });
  }

  @override
  void dispose() {
    _input.removeListener(_onInputChanged);
    _attachmentsSignal.removeListener(_onAttachmentsChanged);
    // Hands the draft back to the cache, which owns it: an ordinary remount
    // keeps it, and a session retired while this view was on screen is what
    // makes the cache dispose it here rather than under a live editor.
    _drafts.release(widget.sessionId);
    _inputFocus.removeListener(_onInputFocusChanged);
    // try/catch for the app-teardown case the pinned container exists for: the
    // container itself can already be disposed by the time this runs.
    try {
      if (identical(
        _container.read(focusAgentInputProvider),
        _publishedFocusInput,
      )) {
        _container.read(focusAgentInputProvider.notifier).set(null);
      }
    } on Object {
      // Nothing to retract from — the container is gone.
    }
    _inputFocus.dispose();
    super.dispose();
  }

  void _onInputFocusChanged() {
    if (_inputFocus.hasFocus == _inputFocused) return;
    setState(() => _inputFocused = _inputFocus.hasFocus);
  }

  AgentSessionService? _service() =>
      serviceWhenReady(ref, agentSessionServiceProvider);

  // True when there is something to send and nothing still in flight. Shared by
  // the send button's enabled state and _submit so the two never drift.
  bool get _canSubmit =>
      !_sending &&
      !_overrideBusy &&
      !_attachments.any(
        (a) =>
            a.status == AttachmentStatus.probing ||
            a.status == AttachmentStatus.uploading,
      ) &&
      (!_input.isEmpty ||
          _attachments.any(
            (a) => a.status == AttachmentStatus.done || _isUnsent(a),
          ));

  /// An image that has not reached the bridge and still can: held, or failed
  /// with its bytes kept. Send uploads these, so a failed image is never
  /// silently left out of a prompt the user believes carries it.
  static bool _isUnsent(ComposerAttachment a) =>
      a.original != null &&
      a.bytes != null &&
      (a.status == AttachmentStatus.held ||
          a.status == AttachmentStatus.error);

  ComposerOverrideInput _overrideInput() {
    final line = _input.firstLine;
    final selection = _input.fleather.selection;
    return ComposerOverrideInput(
      lineToCaret: line == null ? '' : line.text.substring(0, line.caret),
      caret: selection.isValid ? selection.baseOffset : 0,
      // The caret moves to the cut: left where it was it would sit past the
      // end of the shortened text.
      deleteText: (start, length) => _input.fleather.replaceText(
        start,
        length,
        '',
        selection: TextSelection.collapsed(offset: start),
      ),
    );
  }

  Future<void> _submitThroughOverride(ComposerOverride o) async {
    if (_overrideBusy) return;
    final text = _input.toMarkdown().trim();
    if (text.isEmpty) return;
    setState(() => _overrideBusy = true);
    try {
      final sent = await o.submit(context, text);
      // Words typed while the send was in flight are not the ones that went
      // out, so they stay.
      if (sent && mounted && _input.toMarkdown().trim() == text) {
        _input.clear();
      }
    } finally {
      if (mounted) setState(() => _overrideBusy = false);
    }
  }

  void _submit() {
    final o = _override;
    if (o != null && o.replacesSubmit) {
      detached(
        'TranscriptComposer',
        'send through composer override',
        () => _submitThroughOverride(o),
      );
      return;
    }
    if (!_canSubmit) return;
    // Guard on plain-text emptiness (what the hint reflects), not the markdown
    // encoding: an empty heading/list/quote block looks empty but still encodes
    // its bare marker ('#', '-', '>'), which must never be sent — so drop the
    // markdown entirely when the plain text is empty and send only the paths.
    final text = _input.isEmpty ? '' : _input.toMarkdown();
    final unsent = _attachments.where(_isUnsent).toList();
    final anyDone = _attachments.any((a) => a.status == AttachmentStatus.done);
    if (text.isEmpty && unsent.isEmpty && !anyDone) return;
    // serviceWhenReady, not ref.read of the throwing façade — a bare read throws
    // synchronously if the session is still resolving.
    final service = _service();
    if (service == null) return;
    if (unsent.isEmpty) {
      _dispatchPrompt(service, text);
      return;
    }
    final hadFocus = _inputFocus.hasFocus;
    // Marked uploading in the same frame as the press, so the chips cannot be
    // edited or re-sent while the first of them is still being staged.
    setState(() {
      _sending = true;
      for (final a in unsent) {
        a
          ..status = AttachmentStatus.uploading
          ..progress = AttachProgress.staging(a.fileName);
      }
    });
    detached(
      'TranscriptComposer',
      'upload held attachments and send',
      () => _uploadThenSend(unsent, text, restoreFocus: hadFocus),
    );
  }

  /// Uploads [pending] one at a time and sends the prompt only when every one
  /// made it: a prompt that names a file the agent will not find is worse than
  /// no prompt. On a failure the rest go back to being held rather than
  /// uploading images the user may no longer want to send.
  Future<void> _uploadThenSend(
    List<ComposerAttachment> pending,
    String text, {
    required bool restoreFocus,
  }) async {
    var failed = false;
    for (final a in pending) {
      if (!_attachments.contains(a)) continue;
      // With this composer gone the prompt cannot go out from here, so what has
      // not started goes back to waiting for the next Send.
      if (failed || !mounted) {
        if (a.status == AttachmentStatus.uploading) {
          _mutateAttachments(() => a.status = AttachmentStatus.held);
        }
        continue;
      }
      if (!await _runUpload(a)) failed = true;
    }
    if (!mounted) return;
    setState(() => _sending = false);
    if (restoreFocus) {
      // After the frame: the editor only becomes focusable once the rebuild
      // above has lifted the exclusion.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _inputFocus.requestFocus();
      });
    }
    if (failed) return;
    final service = _service();
    if (service == null) return;
    _dispatchPrompt(service, text);
  }

  void _dispatchPrompt(AgentSessionService service, String text) {
    final donePaths = _attachments
        .where((a) => a.status == AttachmentStatus.done)
        .map((a) => a.path!)
        .toList();
    if (text.isEmpty && donePaths.isEmpty) return;
    final r = resolveSubmission(text, _capabilities);
    service.prompt(
      widget.sessionId,
      appendAttachmentPaths(r.text, donePaths),
      commandId: r.commandId,
    );
    _input.clear();
    // Clear only the attachments that were actually sent. Errored ones stay so
    // the user still sees them (and their retry/remove affordance) rather than
    // having a failed upload silently vanish on send.
    setState(
      () => _attachments.removeWhere((a) => a.status == AttachmentStatus.done),
    );
  }

  // True from choosing a source until the picker has handed back its bytes. On
  // iOS image_picker dismisses the sheet and then saves the photo for seconds
  // with nothing on screen; a second pick in that window cancels the first
  // call and delivers the first photo to the second, dropping the second.
  // The upload itself is tracked by its chip, so it is not covered.
  bool _picking = false;

  Future<void> _pickAndAttach([
    AttachSource source = AttachSource.files,
  ]) async {
    if (_picking || !(_override?.attachments ?? true)) return;
    final target = _uploadTarget();
    if (target == null) return;
    // This call clears only its own hold: once onPicked releases it, a later
    // pick may set it again while this upload is still running.
    var holding = true;
    void release() {
      if (!holding) return;
      holding = false;
      if (mounted) setState(() => _picking = false);
    }

    setState(() => _picking = true);
    try {
      await runFilePick(
        pick: () => pickUploadFile(source),
        onPicked: (p) {
          release();
          return _attachBytes(fileName: p.name, bytes: p.bytes, target: target);
        },
        onError: (m) {
          if (mounted) showAppToast(context, m, kind: ToastKind.error);
        },
      );
    } finally {
      release();
    }
  }

  /// Shared tail of every attach route (file picker, clipboard paste): caps,
  /// shows the chip, then uploads.
  Future<void> _attachBytes({
    required String fileName,
    required Uint8List bytes,
    String? mimeType,
    UploadTarget? target,
  }) async {
    if (!mounted || !(_override?.attachments ?? true)) return;
    if (bytes.length > UploadService.kMaxUploadBytes) {
      showAppToast(
        context,
        uploadErrorText(const UploadException('TOO_LARGE', ''), fileName),
        kind: ToastKind.error,
      );
      return;
    }
    // The chip exists before the probe resolves: a paste followed at once by
    // Enter must find it and wait, not send a prompt without the image.
    final attachment = ComposerAttachment(
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeType,
      status: AttachmentStatus.probing,
      target: target ?? _uploadTarget(),
    );
    setState(() => _attachments.add(attachment));
    _refreshThumbnail(attachment);
    final size = await probeEditableImage(bytes);
    if (!_attachments.contains(attachment)) return;
    final heldTotal = _attachments.fold<int>(
      0,
      (sum, a) => sum + a.heldByteCount,
    );
    final holdIt =
        size != null && heldTotal + bytes.length <= kMaxHeldAttachmentBytes;
    if (!mounted) {
      // No State left to run an upload; a decided hold still survives for the
      // next mount, anything else would sit as "probing" forever.
      _mutateAttachments(() {
        if (holdIt) {
          _hold(attachment, bytes, size);
        } else {
          _attachments.remove(attachment);
        }
      });
      return;
    }
    if (holdIt) {
      setState(() => _hold(attachment, bytes, size));
      return;
    }
    await _runUpload(attachment);
  }

  void _hold(ComposerAttachment attachment, Uint8List bytes, Size size) {
    attachment
      ..original = bytes
      ..sourceSize = size
      ..status = AttachmentStatus.held;
  }

  /// Decoded from the payload we still hold, detached so the chip appears
  /// before any image decode. A result that lands after an edit replaced the
  /// bytes belongs to the old picture and is dropped; one that lands after the
  /// upload released them is still the right picture.
  void _refreshThumbnail(ComposerAttachment attachment) {
    final source = attachment.bytes;
    if (source == null) return;
    detached('TranscriptComposer', 'decode attachment thumbnail', () async {
      final thumbnail = await decodeThumbnail(source);
      if (thumbnail == null || !mounted) return;
      final current = attachment.bytes;
      if (current != null && !identical(current, source)) return;
      setState(() => attachment.thumbnail = thumbnail);
    });
  }

  void _onEdit(ComposerAttachment attachment) {
    detached(
      'TranscriptComposer',
      'edit attachment image',
      () => _editAttachment(attachment),
    );
  }

  Future<void> _editAttachment(ComposerAttachment attachment) async {
    final original = attachment.original;
    final size = attachment.sourceSize;
    if (original == null || size == null) return;
    if (attachment.status != AttachmentStatus.held &&
        attachment.status != AttachmentStatus.error) {
      return;
    }
    // Always from the original with the stored edits, so a second edit is not
    // an edit of an already-downscaled copy.
    final result = await showImageMarkupEditor(
      context,
      original: original,
      fileName: attachment.originalFileName,
      mimeType: attachment.originalMimeType,
      sourceSize: size,
      initial: attachment.editState,
    );
    if (!mounted || result == null || !_attachments.contains(attachment)) {
      return;
    }
    if (attachment.status != AttachmentStatus.held &&
        attachment.status != AttachmentStatus.error) {
      return;
    }
    setState(() {
      attachment
        ..applyEdit(result)
        ..status = AttachmentStatus.held;
    });
    _refreshThumbnail(attachment);
  }

  void _removeAttachment(ComposerAttachment attachment) {
    setState(() {
      attachment.uploadGeneration++;
      _attachments.remove(attachment);
    });
  }

  /// Takes the one capture parked for the composer (a preview element pick, a
  /// drawing over the live preview) and turns it into an ordinary attachment
  /// plus seeded text — from there it is the user's draft, and nothing sends
  /// until they press send.
  ///
  /// Claimed by clearing the slot FIRST: this runs from a listener that fires
  /// again on any later rebuild, and a handoff left in place would be attached
  /// a second time.
  void _consumeHandoff(ComposerHandoff handoff) {
    ref.read(composerHandoffProvider.notifier).set(null);
    _input.appendText(handoff.text);
    _inputFocus.requestFocus();
    final bytes = handoff.bytes;
    final fileName = handoff.fileName;
    if (bytes == null || fileName == null) return;
    detached('TranscriptComposer', 'attach handed-off capture', () async {
      await _attachBytes(
        fileName: fileName,
        bytes: bytes,
        mimeType: handoff.mimeType,
      );
    });
  }

  /// Fleather hands the pasted image over from a void callback, so the upload
  /// is started detached rather than left to reject unobserved.
  void _onImagePasted(PastedImage image) {
    if (!(_override?.attachments ?? true)) return;
    detached('TranscriptComposer', 'attach pasted image', () async {
      await _attachBytes(
        fileName: image.fileName,
        bytes: image.bytes,
        mimeType: image.mimeType,
      );
    });
  }

  void _onPreviewAttachment(ComposerAttachment attachment) {
    final relPath = attachment.relPath;
    if (relPath == null) return;
    // The container, not the ref: this chip is disposed by a project switch,
    // and the dialog outlives the tap.
    final container = ref.container;
    detached('TranscriptComposer', 'preview attachment', () async {
      await showAttachmentPreview(
        context,
        container,
        relPath: relPath,
        displayName: attachment.fileName,
      );
    });
  }

  UploadTarget? _uploadTarget() {
    final projectId = _container.read(selectedRegistrationIdProvider);
    if (projectId == null) return null;
    return UploadTarget(
      _container,
      projectId,
      _container.read(focusedCheckoutIdProvider),
    );
  }

  /// Uploads [attachment] to the target captured when it arrived. True unless
  /// the upload failed: a chip that was removed or superseded mid-flight has
  /// nothing left to fail, so it does not count against a send.
  Future<bool> _runUpload(ComposerAttachment attachment) async {
    final target = attachment.target ?? _uploadTarget();
    // Retry-then-Remove, or a remount that put the chip back to held, must not
    // let the older upload resurrect it when it finally answers.
    final generation = ++attachment.uploadGeneration;
    // Not tied to this State: the list is the session's, and a composer
    // remounted mid-upload shows this chip and must see it finish.
    bool owns() =>
        attachment.uploadGeneration == generation &&
        _attachments.contains(attachment);
    _mutateAttachments(() {
      attachment
        ..status = AttachmentStatus.uploading
        ..progress = AttachProgress.staging(attachment.fileName);
    });
    try {
      if (target == null) throw const UploadException('OFFLINE', '');
      final service = await target.ready();
      if (!owns()) return true;
      final result = await service.upload(
        fileName: attachment.fileName,
        bytes: attachment.bytes!,
        mimeType: attachment.mimeType,
        onProgress: (sent, total) {
          if (!owns()) return;
          _mutateAttachments(
            () => attachment.progress = AttachProgress.tick(
              fileName: attachment.fileName,
              sent: sent,
              total: total,
            ),
          );
        },
      );
      if (!owns()) return true;
      _mutateAttachments(() {
        attachment
          ..status = AttachmentStatus.done
          ..path = result.path
          ..relPath = result.relPath
          ..previewMimeType = result.mimeType
          ..bytes = null
          ..original = null;
      });
      return true;
    } catch (e) {
      if (!owns()) return true;
      _mutateAttachments(() => attachment.status = AttachmentStatus.error);
      if (!mounted) return false;
      showAppToast(
        context,
        uploadErrorText(e, attachment.fileName),
        kind: ToastKind.error,
      );
      return false;
    }
  }

  void _onInputChanged() {
    // Any edit re-arms a previously Esc-dismissed panel and re-derives below.
    // One flag per panel: Esc on one must not suppress the other.
    setState(() {
      _suggestionsDismissed = false;
      _mentionDismissed = false;
    });
    _maybeFindMentions();
  }

  /// Kicks a debounced `file:find` for the active @-mention token, if any.
  /// No-ops when the token's query text hasn't actually changed since the
  /// last issue (a pure caret move re-notifies the composer too) or when no
  /// checkout-scoped [FileService] is resolvable yet.
  void _maybeFindMentions() {
    final token = (_override?.slashAndMentions ?? true)
        ? _input.mentionToken
        : null;
    if (token == null) {
      _mentionIssuedQuery = null;
      _mentionError = null;
      return;
    }
    if (_mentionDismissed || token.query == _mentionIssuedQuery) return;
    // Resolved fresh rather than read through `fileServiceProvider`: this runs
    // outside build(), where that façade throws while the focused project's
    // session is unresolved. Both are checkout-scoped.
    final fileService = focusedCheckoutServiceOrNull(
      ref.container,
      (s) => s.fileService,
    );
    // The watermark records only queries that actually went out. Set above
    // this guard it latched a token the service was still unresolved for, and
    // the equality check then blocked every retry for that exact text.
    if (fileService == null) return;
    _mentionIssuedQuery = token.query;
    final gen = ++_mentionRequestGen;
    setState(() {
      _mentionLoading = true;
      _mentionError = null;
    });
    detached('TranscriptComposer', 'find mention candidates', () async {
      FileFindResultMessage result;
      try {
        // Mentions hand a path to the agent, so ignored files (build
        // output, node_modules) are noise here — unlike the tree's own
        // browse default.
        result = await fileService.find(
          token.query,
          includeIgnored: false,
          kinds: 'both',
        );
      } on FileFindSuperseded {
        // NOT necessarily a keystroke of our own: the file explorer's filter
        // box resolves the same FileService, which keeps one wanted call for
        // the whole service, and both surfaces are mounted at once on
        // desktop. Clearing the watermark too is what lets the next composer
        // notification re-issue for the same token text.
        if (mounted && gen == _mentionRequestGen) {
          setState(() {
            _mentionLoading = false;
            _mentionIssuedQuery = null;
          });
        }
        return;
      } catch (e) {
        AbLog.warn(
          'TranscriptComposer',
          'file mention search failed',
          fields: {'error': '$e'},
        );
        if (mounted && gen == _mentionRequestGen) {
          setState(() {
            _mentionLoading = false;
            _mentionError = '$e';
          });
        }
        return;
      }
      if (!mounted || gen != _mentionRequestGen) return;
      if (result.error case final error?) {
        AbLog.warn(
          'TranscriptComposer',
          'file mention search failed',
          fields: {'error': error},
        );
      }
      setState(() {
        _mentionLoading = false;
        // A killed or timed-out listing answers with zero entries too, so
        // without this the panel says "No matching files" for a search that
        // never ran.
        _mentionError = result.error;
        _mentionSuggestions = [
          for (final e in result.entries) (path: e.path, isDir: e.isDir),
        ];
        if (_mentionIndex >= _mentionSuggestions.length) _mentionIndex = 0;
      });
    });
  }

  List<AgentCapabilityCommand> _deriveSuggestions() {
    final caps = _capabilities;
    if (caps == null || _suggestionsDismissed) return const [];
    final line = _input.firstLine;
    if (line == null || !line.text.startsWith('/')) return const [];
    // A formatted line (heading/list/code) is content, not a command.
    if (!_input.caretLineIsPlain) return const [];
    final firstSpace = line.text.indexOf(' ');
    final tokenEnd = firstSpace < 0 ? line.text.length : firstSpace;
    // Only while the caret is inside the command token — once the user moves
    // into the args, the popup would fight normal typing.
    if (line.caret > tokenEnd) return const [];
    return filterSlashCommands(caps.commands, line.text.substring(1, tokenEnd));
  }

  KeyEventResult _onComposerKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final o = _override;
    if (o != null) {
      final handled = o.onKey(event, _overrideInput());
      if (handled != KeyEventResult.ignored) return handled;
    }
    // At most one panel is non-empty (mention derivation is gated on the
    // slash list being empty), so first-non-empty routing is exact.
    if (_suggestions.isNotEmpty) {
      return _panelNav(
        event,
        count: _suggestions.length,
        index: _suggestionIndex,
        onIndex: (i) => setState(() => _suggestionIndex = i),
        onAccept: () => _acceptSuggestion(_suggestions[_suggestionIndex]),
        onDismiss: () => setState(() => _suggestionsDismissed = true),
      );
    }
    // `_mentionLoading`, not just a non-empty list: the panel is open and
    // says "Searching…" for the debounce plus a round trip, and an Enter in
    // that window used to fall through to smart-enter and SEND the raw
    // `@token` as literal text with no file attached.
    if (_mentionLoading || _mentionSuggestions.isNotEmpty) {
      return _panelNav(
        event,
        count: _mentionSuggestions.length,
        index: _mentionIndex,
        onIndex: (i) => setState(() => _mentionIndex = i),
        onAccept: () => _acceptMention(_mentionSuggestions[_mentionIndex]),
        onDismiss: () => setState(() => _mentionDismissed = true),
      );
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _panelNav(
    KeyEvent event, {
    required int count,
    required int index,
    required ValueChanged<int> onIndex,
    required VoidCallback onAccept,
    required VoidCallback onDismiss,
  }) {
    final key = event.logicalKey;
    final navigable = count > 0;
    // Full length, not capped at the panel's visible-row max: the panel
    // windows its display around selectedIndex, so nav must be able to reach
    // every match. An open-but-empty panel (a find still in flight) consumes
    // the key without moving anything — letting it through would move the
    // caret or send the message instead.
    if (key == LogicalKeyboardKey.arrowDown) {
      if (navigable) onIndex((index + 1) % count);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (navigable) onIndex((index - 1 + count) % count);
      return KeyEventResult.handled;
    }
    // numpadEnter parity: smart-enter treats it as a send key too, so an open
    // suggestion must consume it the same as main enter (else it falls
    // through and sends the partial token).
    if (key == LogicalKeyboardKey.tab ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (navigable) onAccept();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      onDismiss();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _acceptSuggestion(AgentCapabilityCommand c) {
    _input.acceptCommand(c.name);
    setState(() => _suggestionIndex = 0);
  }

  void _acceptMention(FileMention m) {
    _input.acceptMention(m.isDir ? '${m.path}/' : m.path);
    setState(() => _mentionIndex = 0);
  }

  @override
  Widget build(BuildContext context) {
    // Watched, not listened: the capture is parked as a VALUE precisely
    // because this view may not have been mounted when it was made (a session
    // in terminal mode, an expanded workspace panel), so it has to be picked
    // up on the first build that CAN — which a listen-only hook, firing only
    // on change, would sit right through. Post-frame because consuming it
    // writes to a provider and mutates the composer.
    final handoff = ref.watch(composerHandoffProvider);
    if (handoff != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final pending = ref.read(composerHandoffProvider);
        if (pending == null) return;
        _consumeHandoff(pending);
      });
    }

    // Selected, so a streamed delta that changes none of these leaves this
    // subtree alone.
    final stateProvider = agentSessionStateProvider(widget.sessionId);
    final isRunning = ref.watch(
      stateProvider.select((a) => a.value?.isRunning ?? false),
    );
    final live = ref.watch(stateProvider.select((a) => a.value?.capabilities));
    final usage = ref.watch(stateProvider.select((a) => a.value?.usage));

    // Cache-key this session's catalog by (focused machine, tool). Custom-command
    // sessions (no tool) have no stable catalog — skip them entirely.
    final toolKey = ref
        .watch(freshSessionsStateProvider)
        ?.sessions
        .firstWhereOrNull((s) => s.id == widget.sessionId)
        ?.tool;
    CapabilityCatalog? cachedCatalog;
    // The demo's tool is a real one ('claude') and its target keys as local, so
    // this cache entry is the SAME one the user's own local Claude sessions
    // read — writing 'Sample model' into it poisons the real model picker, and
    // reading it back shows the demo a machine's models.
    if (toolKey != null && toolKey.isNotEmpty && !ref.watch(demoModeProvider)) {
      final cacheKey = capabilityCacheKey(
        capabilitySourceKey(ref.watch(selectedTargetProvider)),
        toolKey,
      );
      ref.read(capabilityCatalogProvider.notifier).ensureHydrated(cacheKey);
      cachedCatalog = ref.watch(capabilityCatalogProvider)[cacheKey];

      // Persist the LIVE catalog (never the cache-overlaid merge below, which
      // would re-write stale data as if fresh) as the seed for the next session
      // of this tool. Only the FOCUSED session's transcript view runs this —
      // that's enough (one catalog per tool) and is why the write lives here,
      // not in the Riverpod-unaware AgentSessionService. Persist post-frame —
      // mutating a provider during build throws — and only when the catalog
      // changed (models, modes, or commands).
      if (live != null &&
          live.ready &&
          live.models.isNotEmpty &&
          !(identical(live, _lastSigCaps) && cacheKey == _lastSigKey)) {
        _lastSigCaps = live;
        _lastSigKey = cacheKey;
        final catalog = CapabilityCatalog.fromCapabilities(live);
        final sig = '$cacheKey:${jsonEncode(catalog.toJson())}';
        if (sig != _lastCachedSig) {
          _lastCachedSig = sig;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              ref
                  .read(capabilityCatalogProvider.notifier)
                  .remember(cacheKey, catalog);
            }
          });
        }
      }
    }
    // The composer — pills, slash-command suggestions, AND submit resolution —
    // all read this cache-merged view, so a cold session offers cached models
    // and commands during the discovery gap. Live overrides once it is ready.
    _capabilities = resolveComposerCapabilities(
      live: live,
      cached: cachedCatalog,
    );
    final o = _override = composerOverrideFor(ref, widget.sessionId);
    final slashAndMentions = o?.slashAndMentions ?? true;
    _suggestions = slashAndMentions ? _deriveSuggestions() : const [];
    if (_suggestionIndex >= _suggestions.length) _suggestionIndex = 0;
    // Slash wins; the two triggers are naturally mutually exclusive (a slash
    // token is whitespace-free on line 0, so no '@'-after-whitespace fits it).
    // [_mentionSuggestions] itself is populated asynchronously by
    // [_maybeFindMentions] (a `file:find` round trip, not a synced tree read —
    // mentions no longer hold a [TreeInterest] lease at all) — this only
    // clears it when it must not be SHOWN, same discipline as the old
    // synchronous derivation, so a result that lands while still valid is
    // never clobbered by a build it didn't cause.
    final mentionVisible =
        slashAndMentions &&
        _suggestions.isEmpty &&
        !_mentionDismissed &&
        _input.mentionToken != null;
    if (!mentionVisible) _mentionSuggestions = const [];
    if (_mentionIndex >= _mentionSuggestions.length) _mentionIndex = 0;

    return SizeChangedLayoutNotifier(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (o?.panel(context, _overrideInput()) case final panel?)
            panel
          else if (slashAndMentions)
            SlashSuggestions(
              commands: _suggestions,
              selectedIndex: _suggestionIndex,
              onPick: _acceptSuggestion,
            ),
          if (slashAndMentions)
            FileMentionSuggestions(
              entries: _mentionSuggestions,
              selectedIndex: _mentionIndex,
              onPick: _acceptMention,
              visible: mentionVisible,
              loading: _mentionLoading,
              error: _mentionError,
            ),
          Padding(
            padding: const EdgeInsets.all(CarbonSpacing.spacing03),
            child: _composerSurface(
              context,
              isRunning: isRunning,
              capabilities: _capabilities,
              usage: usage,
            ),
          ),
        ],
      ),
    );
  }

  /// The composer as one "armed instrument" surface — the same interaction
  /// contract as the New Session composer (new_session_composer.dart): a
  /// single bordered box whose border tracks hover/focus, a ❯ shell-prompt
  /// marker beside the field, and the controls (model/effort/mode pickers,
  /// context meter, Enter hint, send/stop key) docked inside it.
  ///
  /// On touch density it is the quiet form both phone composers share: no
  /// border or marker, the settings and context folded into one summary that
  /// opens a sheet, and the send key only once there is something to send, so
  /// an idle composer is a field and two quiet controls.
  Widget _composerSurface(
    BuildContext context, {
    required bool isRunning,
    required AgentCapabilities? capabilities,
    required AgentUsage? usage,
  }) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    const gap = SizedBox(width: CarbonSpacing.spacing03);
    final quiet = t.isTouch;
    final hasText = !_input.isEmpty;
    final o = _override;
    final showAttach = o?.attachments ?? true;
    final showStop =
        o == null ||
        (o.stopKey &&
            o.showStopKey(draftEmpty: !hasText && _attachments.isEmpty));
    final contextActions =
        o?.contextActions(turnRunning: isRunning) ??
        const <ComposerContextAction>[];

    return CarbonComposerFrame(
      focusNode: _inputFocus,
      quiet: quiet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              _promptInset,
              CarbonSpacing.spacing04,
              _promptInset,
              0,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!quiet)
                  CarbonPromptMarker(focused: _inputFocused, enabled: true),
                Expanded(
                  // Locked while held images upload, so the text that goes out
                  // is the text the user pressed send on.
                  child: IgnorePointer(
                    ignoring: _sending,
                    child: ExcludeFocus(
                      excluding: _sending,
                      child: RichComposer(
                        controller: _input,
                        focusNode: _inputFocus,
                        hintText:
                            o?.hintText(context) ??
                            (quiet ? 'Message' : 'Send a message…'),
                        keyEventPrelude: _onComposerKey,
                        onSend: _submit,
                        onImagePasted: _onImagePasted,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (o?.chip(context) case final chip?)
            chip
          else if (showAttach)
            ComposerAttachmentChips(
              attachments: _attachments,
              onRemove: _removeAttachment,
              onRetry: (a) =>
                  detached('TranscriptComposer', 'retry upload', () async {
                    await _runUpload(a);
                  }),
              onPreview: _onPreviewAttachment,
              onEdit: _onEdit,
            ),
          Padding(
            padding: const EdgeInsets.all(CarbonSpacing.spacing03),
            child: Row(
              children: [
                if (!showAttach)
                  const SizedBox.shrink()
                else if (isMobilePlatform)
                  AttachSourceMenu(
                    enabled: !_picking,
                    onSelected: (source) => detached(
                      'TranscriptComposer',
                      'attach file',
                      () => _pickAndAttach(source),
                    ),
                  )
                else
                  CarbonButton.iconOnly(
                    icon: const CarbonIcon(CarbonIcons.attachment),
                    semanticLabel: 'Attach file',
                    onPressed: _picking
                        ? null
                        : () => detached(
                            'TranscriptComposer',
                            'attach file',
                            _pickAndAttach,
                          ),
                  ),
                // The quiet summary's own padding spaces it from attach, as
                // the launch pad's does.
                if (!quiet && showAttach) gap,
                Expanded(
                  child: ComposerSelectors(
                    capabilities: o == null
                        ? capabilities
                        : o.capabilities(capabilities),
                    usage: usage,
                    contextActions: contextActions,
                    onSetConfig: (key, value) => _service()?.setConfig(
                      widget.sessionId,
                      key,
                      value,
                    ),
                  ),
                ),
                // Hardware-Enter hint — desktop only. Fades rather than
                // pops so the control row doesn't reflow while typing.
                if (!isMobilePlatform) ...[
                  gap,
                  AnimatedOpacity(
                    duration: CarbonMotion.resolve(
                      context,
                      CarbonMotion.moderate01,
                    ),
                    opacity: _inputFocused && hasText ? 1 : 0,
                    child: Text(
                      'Enter to send',
                      maxLines: 1,
                      style: t.typography.helper.copyWith(
                        color: c.textHelper,
                      ),
                    ),
                  ),
                ],
                // The quiet form keys the send key on content, not on
                // _canSubmit: text typed while an attachment uploads keeps a
                // disabled key in place rather than popping one in later.
                if (isRunning && showStop) ...[
                  gap,
                  CarbonComposerStopKey(
                    semanticLabel: 'Stop',
                    onPressed: () => _service()?.cancel(widget.sessionId),
                  ),
                ] else if (!quiet || hasText || _attachments.isNotEmpty) ...[
                  gap,
                  CarbonComposerSendKey(
                    semanticLabel: 'Send message',
                    primary: o?.sendIsPrimary(context) ?? true,
                    onPressed: _canSubmit ? _submit : null,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
