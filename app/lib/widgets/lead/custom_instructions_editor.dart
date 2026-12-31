import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart' show TextCapitalization;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../demo/demo_identity.dart' show kDemoRefusalCode, kDemoRefusalText;
import '../../design/ab_carbon.dart';
import '../../design/app_toast.dart';
import '../../lead/custom_instructions.dart';
import '../../lead/lead_strings.dart';
import '../../models/memory.dart' show MemoryTarget;
import '../../providers/account_machines.dart';
import '../../providers/control_plane.dart' show RefreshRef;
import '../../providers/custom_instructions.dart';
import '../../providers/link_status.dart';
import '../../util/detached.dart';

/// The most lines of each version shown when two are compared.
const int _kComparedLines = 6;

/// Opens the custom instructions of [target]'s machine. [append] is put at the
/// end of the text as a change the user has yet to save.
Future<void> openCustomInstructions(
  BuildContext context, {
  required MemoryTarget target,
  String? append,
}) {
  // Whatever showed the text may have read it long ago, and another device can
  // have saved since.
  ProviderScope.containerOf(
    context,
    listen: false,
  ).invalidate(customInstructionsProvider(target));
  final scoped = CarbonTheme.listenableOf(context) != null;
  Widget editor(BuildContext _) =>
      CustomInstructionsEditor(target: target, append: append);
  return showCarbonModal<void>(
    context,
    builder: scoped
        ? editor
        : (_) => AbCarbonScope(child: Builder(builder: editor)),
  );
}

String customInstructionsErrorCopy(
  Object error, {
  required String machine,
  bool saving = false,
}) => switch (customInstructionsErrorCode(error)) {
  'UNREADABLE' =>
    saving
        ? customInstructionsSaveUnreadable(machine)
        : customInstructionsUnreadable(machine),
  'NOT_CONNECTED' =>
    saving
        ? customInstructionsOffline(machine)
        : customInstructionsNotConnected(machine),
  'E_TIMEOUT' || 'TRANSPORT' =>
    saving
        ? customInstructionsSaveNoAnswer(machine)
        : customInstructionsNoAnswer(machine),
  'FORBIDDEN' => customInstructionsForbidden(machine),
  kDemoRefusalCode => kDemoRefusalText,
  _ => saving ? kCustomInstructionsSaveFailed : kCustomInstructionsReadFailed,
};

/// The modal [openCustomInstructions] shows.
class CustomInstructionsEditor extends ConsumerStatefulWidget {
  const CustomInstructionsEditor({
    super.key,
    required this.target,
    this.append,
  });

  final MemoryTarget target;
  final String? append;

  @override
  ConsumerState<CustomInstructionsEditor> createState() =>
      _CustomInstructionsEditorState();
}

class _CustomInstructionsEditorState
    extends ConsumerState<CustomInstructionsEditor> {
  final _text = TextEditingController();
  final _field = FocusNode(debugLabel: 'custom instructions');
  final _theirs = TextEditingController();
  final _notice = GlobalKey();
  final _changedNotice = GlobalKey();

  /// The saved copy the user's text is a change to. Null until the first read.
  CustomInstructions? _base;

  /// A save found that [_base] had landed after the copy the user was editing.
  bool _changedElsewhere = false;
  bool _saving = false;
  bool _retrying = false;

  /// The modal is asking whether to throw the user's text away.
  bool _asking = false;
  Object? _saveError;

  MemoryTarget get _target => widget.target;

  String get _mine => normalizeCustomInstructions(_text.text);

  bool get _dirty => switch (_base) {
    final base? => _mine != normalizeCustomInstructions(base.text),
    null => false,
  };

  int get _over => _mine.length - kCustomInstructionsMax;

  @override
  void initState() {
    super.initState();
    ref.listenManual(
      customInstructionsProvider(_target),
      (_, next) => _onRead(next),
      fireImmediately: true,
    );
    _text.addListener(_changed);
  }

  @override
  void dispose() {
    _text.dispose();
    _field.dispose();
    _theirs.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _setText(String text) => _text.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );

  /// The machine is read again each time it connects, so only the first copy,
  /// or one that costs the user nothing they wrote, may replace what is here. A
  /// save answers for the rest.
  void _onRead(AsyncValue<CustomInstructionsRead> next) {
    if (next.isLoading || next.hasError || _saving) return;
    final read = next.value;
    if (read is! CustomInstructionsLoaded) return;
    final current = read.current;
    final first = _base == null;
    final landed = normalizeCustomInstructions(current.text) == _mine;
    if (!first && _dirty && !landed) {
      if (!_changedElsewhere) return;
      // The notice shows the saved version beside the user's, so it has to be
      // the one the machine holds now.
      setState(() {
        _base = current;
        _theirs.text = current.text;
      });
      return;
    }
    setState(() {
      _base = current;
      _changedElsewhere = false;
      _saveError = null;
    });
    if (!first) {
      if (!landed) _setText(current.text);
      return;
    }
    final append = widget.append;
    _setText(
      append == null
          ? current.text
          : appendCustomInstructions(current.text, append),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // On a phone the keyboard would cover half of a text opened to be read.
      if (CarbonTheme.of(context).isTouch && !_dirty && _mine.isNotEmpty) {
        return;
      }
      _field.requestFocus();
    });
  }

  /// A long text can leave the notice below the visible part of the modal.
  void _reveal(GlobalKey key) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final notice = key.currentContext;
        if (!mounted || notice == null) return;
        unawaited(Scrollable.ensureVisible(notice, alignment: 0.5));
      });

  void _close() => Navigator.of(context).pop();

  void _keepEditing() {
    setState(() => _asking = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _field.requestFocus();
    });
  }

  void _useTheirs() {
    final base = _base;
    if (base == null) return;
    setState(() {
      _changedElsewhere = false;
      _saveError = null;
    });
    _setText(base.text);
    // It may have been saved over since, and only a save would have said so.
    ref.invalidate(customInstructionsProvider(_target));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _field.requestFocus();
    });
  }

  Future<void> _retry() async {
    if (_retrying) return;
    setState(() => _retrying = true);
    try {
      await retryCustomInstructions(RefreshRef.of(ref), _target);
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  Future<void> _save() async {
    final base = _base;
    if (base == null || _saving) return;
    final container = ref.container;
    final request = ref.read(customInstructionsRequestProvider(_target));
    final text = _mine;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    final CustomInstructionsSave result;
    try {
      result = CustomInstructionsSave.fromJson(
        await request({'op': 'set', 'text': text, 'revision': base.revision}),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = error;
      });
      _reveal(_notice);
      return;
    }
    if (!mounted) {
      container.invalidate(customInstructionsProvider(_target));
      return;
    }
    setState(() {
      _saving = false;
      _base = result.current;
      _changedElsewhere = !result.saved;
      _theirs.text = result.current.text;
    });
    container.invalidate(customInstructionsProvider(_target));
    if (!result.saved) {
      _reveal(_changedNotice);
      return;
    }
    showAppToast(
      context,
      kCustomInstructionsSaved,
      kind: ToastKind.success,
      duration: const Duration(milliseconds: 2400),
    );
    _close();
  }

  CarbonModalAction _cancel({VoidCallback? onPressed}) => CarbonModalAction(
    label: 'Cancel',
    kind: CarbonButtonKind.secondary,
    onPressed: onPressed,
  );

  CarbonModal _question() => CarbonModal.confirmation(
    key: const ValueKey('discard'),
    title: kCustomInstructionsDiscard,
    onClose: _keepEditing,
    body: const Text(kCustomInstructionsDiscardBody),
    danger: true,
    secondary: CarbonModalAction(
      label: kCustomInstructionsKeepEditing,
      autofocus: true,
      onPressed: _keepEditing,
    ),
    primary: CarbonModalAction(
      label: kCustomInstructionsDiscard,
      onPressed: _close,
    ),
  );

  CarbonModal _modal(
    String name, {
    required List<Widget> body,
    required List<CarbonModalAction> actions,
  }) => CarbonModal(
    key: const ValueKey('editor'),
    label: name,
    title: kCustomInstructions,
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: CarbonSpacing.spacing05,
      children: body,
    ),
    actions: actions,
  );

  /// Before the first copy is here there is no field: an empty one would say
  /// the user had written nothing.
  CarbonModal _unread(String name, String machine) {
    final read = ref.watch(customInstructionsProvider(_target));
    final connected = ref.watch(machineConnectedProvider(_target.machineId));
    if (!connected && ref.watch(machineConnectingProvider(_target.machineId))) {
      return _loading(name, connectingLabel(LinkPhase.connectingMachine, name));
    }
    if (connected && !read.isLoading) {
      if (read.value is CustomInstructionsUnsupported && !read.hasError) {
        return _modal(
          name,
          body: const [Text(kCustomInstructionsUnsupported)],
          actions: [
            CarbonModalAction(
              label: 'Close',
              // A secondary button only stands beside a primary one.
              kind: CarbonButtonKind.tertiary,
              onPressed: _close,
            ),
          ],
        );
      }
    } else if (connected) {
      return _loading(name, kCustomInstructionsReading);
    }
    return _modal(
      name,
      body: [
        CarbonNotification(
          kind: CarbonNotificationKind.error,
          subtitle: connected && read.hasError
              ? customInstructionsErrorCopy(read.error!, machine: machine)
              : customInstructionsNotConnected(machine),
        ),
      ],
      actions: [
        _cancel(onPressed: _close),
        CarbonModalAction(
          label: kLeadTryAgain,
          busy: _retrying,
          onPressed: () =>
              detached('CustomInstructions', 'read again failed', _retry),
        ),
      ],
    );
  }

  CarbonModal _loading(String name, String what) => _modal(
    name,
    body: [
      const Text(kCustomInstructionsIntro),
      CarbonInlineLoading(
        status: CarbonInlineLoadingStatus.active,
        description: what,
      ),
    ],
    actions: [
      _cancel(onPressed: _close),
      const CarbonModalAction(label: 'Save'),
    ],
  );

  CarbonModal _editor(String name, String machine) {
    final t = CarbonTheme.of(context);
    final connected = ref.watch(machineConnectedProvider(_target.machineId));
    final connecting = ref.watch(machineConnectingProvider(_target.machineId));
    final canSave =
        connected && !_saving && _over <= 0 && (_dirty || _changedElsewhere);
    final label = _changedElsewhere
        ? kCustomInstructionsMine
        : kCustomInstructionsField;
    final field = Column(
      key: const ValueKey('field'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: CarbonSpacing.spacing05,
            children: [
              Text(
                label,
                style: t.typography.label.copyWith(
                  color: t.colors.textSecondary,
                ),
              ),
              Text(
                customInstructionsCount(_mine.length),
                style: t.typography.label.copyWith(
                  color: _over > 0
                      ? t.colors.textError
                      : t.colors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: CarbonSpacing.spacing03),
        // No `maxLength`, which would cut what is pasted.
        CarbonTextInput(
          controller: _text,
          focusNode: _field,
          variant: CarbonTextInputVariant.multiline,
          semanticLabel: label,
          minLines: _changedElsewhere ? 1 : 6,
          // Short enough that the error under it stays in view, on a phone with
          // the keyboard up too.
          maxLines: _changedElsewhere
              ? _kComparedLines
              : t.isTouch
              ? 10
              : 14,
          textCapitalization: TextCapitalization.sentences,
          readOnly: _saving,
          errorText: _over > 0 ? customInstructionsOver(_over) : null,
          announceError: true,
          helperText: _changedElsewhere
              ? null
              : _mine.isEmpty
              ? '$kCustomInstructionsLimits\n$kCustomInstructionsExample'
              : kCustomInstructionsLimits,
        ),
      ],
    );
    final saveError = _saveError;
    return _modal(
      name,
      body: [
        if (_changedElsewhere) ...[
          CarbonNotification(
            key: _changedNotice,
            kind: CarbonNotificationKind.warning,
            title: kCustomInstructionsChangedTitle,
            subtitle: kCustomInstructionsChangedBody,
          ),
          if (_theirs.text.isEmpty)
            const Text(kCustomInstructionsTheirsEmpty)
          else
            CarbonTextInput(
              controller: _theirs,
              variant: CarbonTextInputVariant.multiline,
              label: kCustomInstructionsTheirs,
              minLines: 1,
              maxLines: _kComparedLines,
              readOnly: true,
            ),
        ] else
          const Text(kCustomInstructionsIntro),
        field,
        if (!connected)
          CarbonNotification(
            key: _notice,
            kind: CarbonNotificationKind.warning,
            subtitle: connecting
                ? customInstructionsConnecting(machine)
                : customInstructionsOffline(machine),
          )
        else if (saveError != null)
          CarbonNotification(
            key: _notice,
            kind: CarbonNotificationKind.error,
            subtitle: customInstructionsErrorCopy(
              saveError,
              machine: machine,
              saving: true,
            ),
          ),
      ],
      actions: [
        if (_changedElsewhere)
          CarbonModalAction(
            label: kCustomInstructionsUseTheirs,
            kind: CarbonButtonKind.tertiary,
            onPressed: _saving ? null : _useTheirs,
          )
        else
          _cancel(
            onPressed: _saving
                ? null
                : () => unawaited(Navigator.of(context).maybePop()),
          ),
        CarbonModalAction(
          label: _changedElsewhere ? kCustomInstructionsKeepMine : 'Save',
          busy: _saving,
          onPressed: canSave || _saving
              ? () => detached('CustomInstructions', 'save failed', _save)
              : null,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final local = _target.machineId == null;
    // Named as the machine selector names it, so it reads the same as where
    // the user came from.
    final name =
        ref.watch(accountMachinesProvider)[_target.machineId ??
            kLocalMachineKey] ??
        (local ? kLocalMachineName : 'Remote machine');
    final machine = local ? 'This computer' : name;
    ref.listen(machineConnectedProvider(_target.machineId), (was, connected) {
      if (was == true && !connected && _base != null && _dirty) {
        _reveal(_notice);
      }
    });
    return PopScope(
      canPop: !_saving && !_asking && !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _saving) return;
        if (_asking) {
          _keepEditing();
        } else {
          setState(() => _asking = true);
        }
      },
      child: _asking
          ? _question()
          : _base == null
          ? _unread(name, machine)
          : _editor(name, machine),
    );
  }
}
