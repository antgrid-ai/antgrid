import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart' show showDialog;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../billing/pricing_visibility.dart';
import '../design/ab_carbon.dart';
import '../providers/auth.dart';
import '../providers/device_provisioning.dart';
import '../providers/provisioning_coordinator.dart';
import '../services/devices_api.dart';
import '../util/detached.dart';
import '../services/provisioning_coordinator.dart';
import '../util/ab_log.dart';
import '../util/external_url.dart';

/// Where the worker-cap variant sends someone who wants more machines. There is
/// no checkout to send them to during the beta, so the ask is captured on the
/// site instead; no price is named here or on the way out, because none is
/// committed to yet.
const _foundingPricingUrl = 'https://antgrid.ai/pricing';

/// Shows the device-cap remediation dialog and resolves when it is dismissed.
/// Always clears [deviceCapProvider] on close so a later provisioning attempt
/// can re-surface it.
Future<void> showDeviceCapDialog(
  BuildContext context,
  WidgetRef ref,
  DeviceCapInfo info,
) async {
  final container = ref.container;
  await showDialog<void>(
    context: context,
    // The scrim is painted by the dialog inside its Carbon scope so it follows
    // Carbon's overlay token instead of Material's black54 barrier.
    barrierColor: const Color(0x00000000),
    builder: (_) => DeviceCapDialog(info: info),
  );
  container.read(deviceCapProvider.notifier).set(null);
}

/// Cap remediation dialog, shared by both caps because both are answered the
/// same way: revoke one of the listed devices, then retry provisioning this
/// machine. Only the copy differs — `appDeviceLimit` is an abuse ceiling that
/// pricing never mentions, so its variant never offers upgrading, while the
/// worker cap is the paid axis and points at the founding-price waitlist when
/// pricing surfaces are on.
class DeviceCapDialog extends ConsumerStatefulWidget {
  const DeviceCapDialog({
    super.key,
    required this.info,
    this.offerWaitlist = kPricingSurfacesEnabled,
  });

  final DeviceCapInfo info;

  /// Whether the worker variant points at the founding-price waitlist.
  final bool offerWaitlist;

  @override
  ConsumerState<DeviceCapDialog> createState() => _DeviceCapDialogState();
}

class _DeviceCapDialogState extends ConsumerState<DeviceCapDialog> {
  /// The cap currently being remediated. Held in state, not read off the
  /// widget: the two caps are independent, so freeing a slot for one can expose
  /// the other, and the retry's rejection is the only thing that knows which is
  /// live now. Rendering the opening cap after that swap would offer the wrong
  /// remedy against the wrong device list.
  late DeviceCapInfo _info = widget.info;
  late List<CappedDevice> _devices = List.of(widget.info.devices);
  /// The device the dialog is asking about. Its content becomes the question,
  /// so no second modal is stacked on this one.
  CappedDevice? _pending;
  String? _error;

  /// True from the confirmed revoke until registration has answered.
  bool _busy = false;

  /// A slot was freed but registering this machine failed, which leaves nothing
  /// in the list that would run it again.
  bool _registrationFailed = false;

  final _rowNodes = <String, FocusNode>{};

  bool get _isWorker => _info.kind == DeviceCapKind.worker;

  bool get _offersWaitlist => _isWorker && widget.offerWaitlist;

  FocusNode _rowNode(String id) => _rowNodes.putIfAbsent(id, FocusNode.new);

  @override
  void dispose() {
    for (final node in _rowNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _ask(CappedDevice d) => setState(() {
    _pending = d;
    _error = null;
  });

  void _cancel() {
    final id = _pending?.id;
    setState(() => _pending = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _rowNodes[id]?.requestFocus();
    });
  }

  Future<void> _remove(CappedDevice d) async {
    if (_busy) return;
    final devicesApi = ref.read(devicesApiProvider);
    final provisioning = ref.read(provisioningCoordinatorProvider);
    setState(() {
      _busy = true;
      _error = null;
    });
    var ok = false;
    try {
      ok = await devicesApi.revoke(d.id);
    } catch (e) {
      AbLog.warn('DeviceCapDialog', 'revoke failed', fields: {'error': '$e'});
    }
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _busy = false;
        _pending = null;
        _error =
            "Couldn't remove \"${d.displayName}\". "
            'Check your connection and try again.';
      });
      return;
    }
    _devices.removeWhere((x) => x.id == d.id);
    await _register(provisioning);
  }

  Future<void> _retryRegistration() async {
    if (_busy) return;
    final provisioning = ref.read(provisioningCoordinatorProvider);
    setState(() => _busy = true);
    await _register(provisioning);
  }

  Future<void> _register(ProvisioningCoordinator provisioning) async {
    try {
      await provisioning.retryCurrentUser();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      AbLog.warn(
        'DeviceCapDialog',
        'registration failed',
        fields: {'error': '$e'},
      );
      if (!mounted) return;
      // Still capped keeps the dialog open so another slot can be freed.
      final stillCapped =
          e is ProvisioningException &&
          (e.code == 'APP_DEVICE_CAP' || e.code == 'WORKER_CAP');
      setState(() {
        // Re-seat on the cap the server just named. Removing a phone can clear
        // APP_DEVICE_CAP and leave WORKER_CAP standing (and vice versa), and
        // only this rejection carries the new kind, limit and remediable
        // devices.
        final next = stillCapped ? e.cap : null;
        if (next != null) {
          _info = next;
          _devices = List.of(next.devices);
        }
        _busy = false;
        _pending = null;
        _registrationFailed = !stillCapped;
        _error = stillCapped
            ? null
            : "Removed, but this machine couldn't register. Try again.";
      });
    }
  }

  CarbonModal _question(BuildContext scoped, CappedDevice d) {
    final t = CarbonTheme.of(scoped);
    return CarbonModal(
      key: const ValueKey('question'),
      size: CarbonModalSize.xs,
      title: _isWorker ? 'Sign out machine' : 'Remove device',
      onClose: _busy ? () {} : _cancel,
      body: Text(
        _isWorker
            ? '"${d.displayName}" will stop running agents remotely until it '
                  'registers again. This frees a machine slot so this one can '
                  'register.'
            : '"${d.displayName}" will lose remote access until it registers '
                  'again. This frees a slot so this machine can register.',
        style: t.typography.body.copyWith(color: t.colors.textPrimary),
      ),
      actions: [
        CarbonModalAction(
          label: 'Cancel',
          kind: CarbonButtonKind.secondary,
          autofocus: true,
          onPressed: _busy ? null : _cancel,
        ),
        CarbonModalAction(
          label: _isWorker ? 'Sign out' : 'Remove',
          kind: CarbonButtonKind.danger,
          busy: _busy,
          onPressed: () => detached(
            'DeviceCapDialog',
            'remove device',
            () => _remove(d),
          ),
        ),
      ],
    );
  }

  CarbonModal _list(BuildContext scoped) {
    final t = CarbonTheme.of(scoped);
    void close() => Navigator.of(context).pop();
    final hasPrimary = _offersWaitlist || _registrationFailed;
    return CarbonModal(
      key: const ValueKey('list'),
      size: CarbonModalSize.xs,
      title: _isWorker ? 'Machine limit reached' : 'Device limit reached',
      // The header's close button cannot be disabled, so while a request is in
      // flight it does nothing instead.
      onClose: _busy ? () {} : close,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _info.message,
            style: t.typography.body.copyWith(color: t.colors.textPrimary),
          ),
          if (_offersWaitlist) ...[
            const SizedBox(height: CarbonSpacing.spacing03),
            // The machine slot cannot be bought during the beta, so the paid
            // path leads somewhere that works instead of standing there
            // disabled. The line says why the button is a waitlist and not a
            // purchase; a tooltip could not, having no hover on mobile.
            Text(
              'More machines aren\'t on sale yet.',
              style: t.typography.helper.copyWith(
                color: t.colors.textSecondary,
              ),
            ),
          ],
          if (_devices.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            // Bounded so a long device list scrolls instead of overflowing.
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: SingleChildScrollView(
                child: CarbonContainedList(
                  label: null,
                  children: [
                    for (final d in _devices)
                      _DeviceRow(
                        device: d,
                        focusNode: _rowNode(d.id),
                        isWorker: _isWorker,
                        onRemove: _busy ? null : () => _ask(d),
                      ),
                  ],
                ),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            CarbonNotification(
              kind: CarbonNotificationKind.error,
              subtitle: _error,
            ),
          ],
        ],
      ),
      actions: [
        CarbonModalAction(
          label: 'Close',
          // A secondary button only stands beside a primary one.
          kind: hasPrimary
              ? CarbonButtonKind.secondary
              : CarbonButtonKind.tertiary,
          onPressed: _busy ? null : close,
        ),
        if (_offersWaitlist)
          CarbonModalAction(
            label: 'Join the waitlist',
            kind: _registrationFailed
                ? CarbonButtonKind.tertiary
                : CarbonButtonKind.primary,
            onPressed: () => detached(
              'DeviceCapDialog',
              'open founding-pricing waitlist',
              () => openExternalUrl(context, _foundingPricingUrl),
            ),
          ),
        if (_registrationFailed)
          CarbonModalAction(
            label: 'Try again',
            busy: _busy,
            onPressed: () => detached(
              'DeviceCapDialog',
              'retry registration',
              _retryRegistration,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // The caller sits outside any Carbon scope and a plain dialog route gives
    // none, so the scope is built here rather than demanded of the caller.
    return PopScope(
      // Escape answers the question before it closes the dialog.
      canPop: !_busy && _pending == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy && _pending != null) _cancel();
      },
      child: AbCarbonScope(
        child: Builder(
          builder: (scoped) {
            final pending = _pending;
            return Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: CarbonTheme.of(scoped).colors.overlay),
                Padding(
                  padding: const EdgeInsets.all(CarbonSpacing.spacing05),
                  child: Center(
                    child: pending != null
                        ? _question(scoped, pending)
                        : _list(scoped),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.device,
    required this.focusNode,
    required this.isWorker,
    required this.onRemove,
  });

  final CappedDevice device;
  final FocusNode focusNode;
  final bool isWorker;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final level = CarbonLayer.of(context);
    final label = isWorker ? 'Sign out' : 'Remove';
    final action = CarbonButton(
      label: label,
      kind: CarbonButtonKind.dangerGhost,
      focusNode: focusNode,
      onPressed: onRemove,
    );
    // One accessible name carrying the id, which is what tells two
    // same-named devices apart.
    final text = Semantics(
      label: '${device.displayName}, ${device.deviceId}',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              device.displayName,
              style: t.typography.body.copyWith(color: t.colors.textPrimary),
            ),
            // deviceId is code/data, so it takes the code style.
            Text(
              device.deviceId,
              style: t.typography.code.copyWith(color: t.colors.textSecondary),
            ),
          ],
        ),
      ),
    );
    // Not a CarbonContainedListRow: its actions cell never shrinks or wraps,
    // so large accessibility text on a phone crushes the name beside it. This
    // keeps the row's fill, padding and rule, and moves the action under the
    // name once its label would take more than a third of the row, past
    // which a device id wraps a few characters to a line beside it.
    return ColoredBox(
      color: t.layer(level),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final painter = TextPainter(
                text: TextSpan(text: label, style: t.typography.control),
                textDirection: TextDirection.ltr,
                textScaler: MediaQuery.textScalerOf(context),
                maxLines: 1,
              )..layout();
              final actionWidth = painter.width + 2 * CarbonSpacing.spacing05;
              painter.dispose();
              final inline = actionWidth <= constraints.maxWidth / 3;
              final named = Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: CarbonSpacing.spacing05,
                ),
                child: text,
              );
              return Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: CarbonSpacing.spacing02,
                ),
                child: inline
                    ? Row(
                        children: [
                          Expanded(child: named),
                          const SizedBox(width: CarbonSpacing.spacing03),
                          action,
                        ],
                      )
                    // Unpadded, so the ghost button's own inline padding puts
                    // its label on the name's edge.
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              end: CarbonSpacing.spacing05,
                            ),
                            child: named,
                          ),
                          action,
                        ],
                      ),
              );
            },
          ),
          SizedBox(
            height: CarbonBorders.hairline,
            child: ColoredBox(color: t.borderSubtle(level)),
          ),
        ],
      ),
    );
  }
}
