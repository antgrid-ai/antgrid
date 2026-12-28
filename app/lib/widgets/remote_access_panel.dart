import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../design/app_toast.dart';
import '../launcher/host_control_client.dart';
import '../models/device_stats.dart';
import '../providers/account_machines.dart' show localMachineNameProvider;
import '../providers/device_provisioning.dart';
import '../providers/first_run.dart';
import '../providers/remote_access.dart';
import '../services/device_stats_reporter.dart';
import '../services/devices_api.dart';
import '../util/detached.dart';
import '../util/relative_time.dart';
import 'carbon_confirm.dart';

/// The machine-wide remote-access switch, what it grants, and the roster of
/// devices that have connected — the panel behind the title-bar chip.
///
/// One surface for all three because they are one question. The switch alone
/// can't say what it admits; the roster alone reads as an access list, which it
/// is not — access is machine-wide, so a row is identity and housekeeping only
/// (who it is, when it last connected, and the one way to cut it off).
///
/// Turning access ON is confirmed and turning it OFF is not, on purpose: the
/// two directions carry opposite risk. Granting every account device the whole
/// machine is worth one sentence of friction; withdrawing that grant should
/// never be slower than the fear that prompted it.
///
/// The two levers here cut at different scopes, and neither substitutes for the
/// other: the switch is THIS machine for ALL devices and reverses in a tap;
/// signing a device out is THAT device across EVERY machine and holds until it
/// signs in again.
class RemoteAccessPanel extends StatefulWidget {
  const RemoteAccessPanel({super.key, this.onConfirmingChanged});

  /// Reported around each confirm modal this panel opens. The modal is a route
  /// under the same root tap region as the popup hosting the panel, so a tap on
  /// its buttons reads as an outside tap there; the host uses this to hold the
  /// popup open until the answer is in.
  final ValueChanged<bool>? onConfirmingChanged;

  @override
  State<RemoteAccessPanel> createState() => _RemoteAccessPanelState();
}

class _RemoteAccessPanelState extends State<RemoteAccessPanel> {
  final _masterFocus = FocusNode(debugLabel: 'Remote access switch');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _masterFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _masterFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The panel reads CarbonTheme throughout and an unscoped read silently
    // falls back to Carbon White, so it carries its own scope rather than
    // trusting every host to have one.
    return AbCarbonScope(
      child: Builder(
        builder: (context) {
          final t = CarbonTheme.of(context);
          final level = CarbonLayer.of(context);
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _AccessSection(
                masterFocus: _masterFocus,
                onConfirmingChanged: widget.onConfirmingChanged,
              ),
              SizedBox(
                height: 1,
                child: ColoredBox(color: t.borderSubtle(level)),
              ),
              _DevicesSection(onConfirmingChanged: widget.onConfirmingChanged),
            ],
          );
        },
      ),
    );
  }
}

/// The one confirm-then-enable flow for machine-wide remote access. Reused by
/// the panel switch below and the New Session remote-access nudge — the wording
/// of this grant must never fork.
///
/// Resolves the notifier (and captures the container) BEFORE the dialog: the
/// caller's element can die while the dialog is up (popup panel dismissed,
/// canvas rebuild), and a WidgetRef read after an await would then throw.
Future<void> confirmAndEnableRemoteAccess(
  BuildContext context,
  WidgetRef ref,
) async {
  final container = ref.container;
  final notifier = ref.read(remoteAccessPolicyProvider.notifier);
  final ok = await showCarbonConfirm(
    context,
    title: 'Turn on remote access?',
    body:
        'Every device signed in to your account will be able to open and '
        'drive every project on this machine, until you turn it off.',
    confirmLabel: 'Turn on',
  );
  if (!ok) return;
  await notifier.setEnabled(true);
  // Once remote access has been on — from ANY surface — the one-time soft
  // nudge has served its purpose and must never resurrect after a later
  // disable. Latched here, in the flow every enable routes through, because a
  // widget-side listener only exists while its surface happens to be mounted.
  // `setEnabled` reports failure as error STATE (retaining the prior value),
  // so a failed enable reads false here and correctly leaves the nudge alive.
  if (container.read(remoteAccessPolicyProvider).value?.enabled == true) {
    container.read(firstRunProvider.notifier).dismissNudgeSoft();
  }
}

// ──────────────────────────────────────────────────────────────────────────────
// The switch
// ──────────────────────────────────────────────────────────────────────────────

/// A confirm modal's lifetime, reported to the host so it can hold its popup
/// open: see [RemoteAccessPanel.onConfirmingChanged].
Future<T> _whileConfirming<T>(
  ValueChanged<bool>? report,
  Future<T> Function() confirm,
) async {
  report?.call(true);
  try {
    return await confirm();
  } finally {
    report?.call(false);
  }
}

class _AccessSection extends ConsumerWidget {
  const _AccessSection({
    required this.masterFocus,
    required this.onConfirmingChanged,
  });

  final FocusNode masterFocus;
  final ValueChanged<bool>? onConfirmingChanged;

  Future<void> _set(BuildContext context, WidgetRef ref, bool next) async {
    if (next) {
      await _whileConfirming(
        onConfirmingChanged,
        () => confirmAndEnableRemoteAccess(context, ref),
      );
      return;
    }
    await ref.read(remoteAccessPolicyProvider.notifier).setEnabled(false);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final async = ref.watch(remoteAccessPolicyProvider);
    final policy = async.value;
    final enabled = policy?.enabled == true;
    // Inert until the machine's real state is known: a switch with nothing
    // behind it would invite a tap that writes a value the user never saw.
    // Same reason a flip in flight locks it — one flip at a time.
    final live = policy != null && !async.isLoading;
    final machineName = ref.watch(localMachineNameProvider);

    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Named, because the agent bar can be showing a session on another
          // computer while this switch only ever governs the one in front of
          // the user.
          Text(
            machineName ?? 'This computer',
            key: const Key('remote-access-machine-name'),
            style: t.typography.heading.copyWith(color: t.colors.textPrimary),
          ),
          if (machineName != null)
            Text(
              'This computer',
              style: t.typography.helper.copyWith(
                color: t.colors.textSecondary,
              ),
            ),
          const SizedBox(height: CarbonSpacing.spacing05),
          CarbonToggle(
            key: const Key('remote-access-switch'),
            labelText: 'Remote access',
            focusNode: masterFocus,
            value: enabled,
            // An unread setting is not "Off"; the word beside the track would
            // state a decision the notification below says nobody knows.
            hideStateText: policy == null,
            busy: async.isLoading,
            onChanged: live
                ? (next) => detached(
                    'RemoteAccessPanel',
                    'remote access switch',
                    () => _set(context, ref, next),
                  )
                : null,
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          if (policy == null && async.isLoading)
            const CarbonInlineLoading(
              status: CarbonInlineLoadingStatus.active,
              description: _readingSettingCopy,
            )
          else if (policy == null) ...[
            const CarbonNotification(
              kind: CarbonNotificationKind.error,
              subtitle:
                  "Couldn't read this machine's setting. It stays as it was.",
            ),
            // The switch is inert without a value, so without this a read
            // that failed for good leaves nothing to press but an app
            // restart. A separate button rather than the notification's own
            // action, which cannot carry the key the retry is found by.
            const SizedBox(height: CarbonSpacing.spacing03),
            CarbonLink(
              key: const Key('remote-access-retry'),
              label: 'Retry',
              button: true,
              onPressed: () => ref.invalidate(remoteAccessPolicyProvider),
            ),
          ] else
            Text(
              'Any device signed in to your account — phone, tablet or '
              'another desktop — can open and drive every project on this '
              'machine.',
              style: t.typography.helper.copyWith(
                color: t.colors.textSecondary,
              ),
            ),
          const SizedBox(height: CarbonSpacing.spacing06),
          // The unread state too, not the coerced `enabled` above: this row
          // says what the bit does RIGHT NOW, and "remote access is off" is a
          // claim about the machine that an unread policy cannot support.
          _AgentReachRow(remoteAccess: async),
          const _BusGrantsSection(),
        ],
      ),
    );
  }
}

/// The second, subordinate bit: whether an AGENT on another of your machines
/// may read what runs here, post into a session and, from an orchestrator,
/// start and drive sessions, with nobody watching.
///
/// It sits under the switch above rather than beside it because it grants
/// nothing on its own — the bridge reads it only after remote access has said
/// yes. Indented and quieter for the same reason: a user who never comes here
/// still gets a feature that works end to end, which is what lets the switch
/// exist at all without becoming a second thing to find.
///
/// Still tappable while remote access is off, deliberately. The stored answer
/// is independent of the switch above, so a user who wants devices-yes /
/// agents-no can say so before granting anything — and greying it out would
/// read as broken rather than as inert.
class _AgentReachRow extends ConsumerWidget {
  const _AgentReachRow({required this.remoteAccess});

  /// No value means this machine's remote access is unread or unreadable — a
  /// third state, never folded into off.
  final AsyncValue<RemoteAccessPolicy> remoteAccess;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    // A failed write leaves the switch where it was with nothing said, exactly
    // as the sibling switch would (see RemoteAccessControl) — and this one has
    // no chip elsewhere to report for it.
    ref.listen<AsyncValue<AgentReachPolicy>>(agentReachPolicyProvider, (
      prev,
      next,
    ) {
      if (next is AsyncError && prev is! AsyncError) {
        showAppToast(
          context,
          'Could not update agent reach. Try again.',
          kind: ToastKind.error,
        );
      }
    });
    final async = ref.watch(agentReachPolicyProvider);
    final policy = async.value;
    // Unreadable is not off. A bridge predating the verb refuses the ask, and
    // rendering that as a refusal the user chose would invite a tap writing a
    // value nothing on that machine reads.
    final live = policy != null && !async.isLoading;
    final reading =
        (remoteAccess.value == null && remoteAccess.isLoading) ||
        (policy == null && async.isLoading);

    return Padding(
      padding: const EdgeInsetsDirectional.only(start: CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CarbonToggle(
            key: const Key('agent-reach-switch'),
            small: true,
            labelText: 'Reachable by agents',
            value: policy?.enabled == true,
            hideStateText: policy == null,
            busy: async.isLoading,
            onChanged: live
                ? (next) => detached(
                    'RemoteAccessPanel',
                    'agent reach switch',
                    () => ref
                        .read(agentReachPolicyProvider.notifier)
                        .setEnabled(next),
                  )
                : null,
          ),
          const SizedBox(height: CarbonSpacing.spacing02),
          Text(
            reading
                ? _readingSettingCopy
                : _reachCopy(policy, remoteAccess.value?.enabled),
            style: t.typography.helper.copyWith(
              color: policy == null && !reading
                  ? t.colors.textError
                  : t.colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// The orchestrator grant for THIS machine. Raised only here, with the owner's
/// account session: a credential that lives on the machine must not be able to
/// elevate it. Hidden when the machine has no readable grant.
class _BusGrantsSection extends ConsumerWidget {
  const _BusGrantsSection();

  Future<void> _set(BuildContext context, Future<bool> change) async {
    if (!await change && context.mounted) {
      showAppToast(
        context,
        'Could not update agent control. Try again.',
        kind: ToastKind.error,
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(sessionBusGrantsProvider);
    final grants = async.value;
    if (grants == null) return const SizedBox.shrink();
    final live = !async.isLoading;
    final notifier = ref.read(sessionBusGrantsProvider.notifier);
    return Padding(
      padding: const EdgeInsetsDirectional.only(
        start: CarbonSpacing.spacing05,
        top: CarbonSpacing.spacing05,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _GrantRow(
            switchKey: const Key('orchestrator-switch'),
            label: 'Agents may drive other machines',
            copy:
                'Agents here can start and drive sessions on your other '
                'machines that are reachable by agents.',
            value: grants.orchestrator,
            busy: !live,
            onChanged: live
                ? (v) => _set(context, notifier.setGrants(orchestrator: v))
                : null,
          ),
        ],
      ),
    );
  }
}

class _GrantRow extends StatelessWidget {
  const _GrantRow({
    required this.switchKey,
    required this.label,
    required this.copy,
    required this.value,
    required this.busy,
    required this.onChanged,
  });

  final Key switchKey;
  final String label;
  final String copy;
  final bool value;
  final bool busy;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CarbonToggle(
          key: switchKey,
          small: true,
          labelText: label,
          value: value,
          busy: busy,
          onChanged: onChanged,
        ),
        const SizedBox(height: CarbonSpacing.spacing02),
        Text(
          copy,
          style: t.typography.helper.copyWith(color: t.colors.textSecondary),
        ),
      ],
    );
  }
}

const _readingSettingCopy = "Reading this machine's setting…";

String _reachCopy(AgentReachPolicy? policy, bool? remoteAccessOn) {
  if (policy == null) {
    return "Couldn't read this machine's setting. It stays as it was.";
  }
  // Says what the bit does even while it does nothing: the user is reading this
  // to decide, and "no effect yet" alone would not tell them what they are
  // deciding about.
  //
  // The off case names the carve-out rather than claiming the machine is
  // sealed. The gate refuses a peer OPENING an exchange here; a reply inside
  // one an agent here opened is admitted by design, and the sentence promising
  // outbound still works is exactly what invites those replies.
  final effect = policy.enabled
      ? 'Agents on your other machines can see the sessions running here, '
            'post into them and, where they may drive other machines, start '
            'and drive them.'
      : 'Agents on your other machines can neither see what runs here nor '
            'start anything in it. Your own agents can still reach out, and '
            'the answers they get still land.';
  return switch (remoteAccessOn) {
    true => effect,
    false => 'Nothing until remote access is on. $effect',
    null =>
      "Couldn't read remote access, so whether this is in effect right "
          'now is unknown. $effect',
  };
}

// ──────────────────────────────────────────────────────────────────────────────
// Device roster
// ──────────────────────────────────────────────────────────────────────────────

class _DevicesSection extends ConsumerStatefulWidget {
  const _DevicesSection({required this.onConfirmingChanged});

  final ValueChanged<bool>? onConfirmingChanged;

  @override
  ConsumerState<_DevicesSection> createState() => _DevicesSectionState();
}

class _DevicesSectionState extends ConsumerState<_DevicesSection> {
  /// Only while the roster is on screen: a device connecting or reporting its
  /// stats reaches the bridge, and nothing tells this app it did. A loopback
  /// read of an in-memory list, so it can afford to track devices' 15s reports.
  static const _pollInterval = Duration(seconds: 5);
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    // The provider outlives the panel, so reopening would otherwise show the
    // roster as it stood when the panel last closed until the first tick.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      detached(
        'RemoteAccessPanel',
        'roster refresh on open',
        () => ref.read(remoteDevicesProvider.notifier).refreshQuietly(),
      );
    });
    _poll = Timer.periodic(
      _pollInterval,
      (_) => detached(
        'RemoteAccessPanel',
        'roster poll',
        () => ref.read(remoteDevicesProvider.notifier).refreshQuietly(),
      ),
    );
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final async = ref.watch(remoteDevicesProvider);
    // A mutation keeps the prior data (copyWithPrevious in the notifier), so a
    // forget never blanks the roster to a spinner.
    final phones = async.value?.phones ?? const <PairedPhoneSummary>[];
    final failed = async.hasError && phones.isEmpty;

    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: ConstrainedBox(
        // Bounded so a machine with many devices scrolls the roster instead
        // of growing the popup past the screen.
        constraints: const BoxConstraints(maxHeight: 208),
        child: SingleChildScrollView(
          child: CarbonContainedList(
            label: phones.isEmpty ? 'Devices' : 'Devices (${phones.length})',
            variant: CarbonContainedListVariant.disclosed,
            status: failed && !async.isLoading
                ? CarbonContainedListStatus.error
                : async.isLoading && !async.hasValue
                ? CarbonContainedListStatus.loading
                : CarbonContainedListStatus.content,
            errorContent: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  "Couldn't load this machine's devices.",
                  style: t.typography.helper.copyWith(
                    color: t.colors.textError,
                  ),
                ),
                CarbonLink(
                  label: 'Retry',
                  button: true,
                  onPressed: () => ref.invalidate(remoteDevicesProvider),
                ),
              ],
            ),
            // No CTA: there is nothing to do here. A device signed in to this
            // account admits itself on first connect, so the only instruction
            // is where to go and sign in.
            emptyContent: Text(
              'None yet. Sign in to Antgrid on your phone or another '
              'desktop and it shows up here.',
              style: t.typography.helper.copyWith(
                color: t.colors.textSecondary,
              ),
            ),
            children: [
              for (final phone in phones)
                _DeviceRow(
                  key: ValueKey('device-${phone.phonePubkey}'),
                  phone: phone,
                  onConfirmingChanged: widget.onConfirmingChanged,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DeviceRow extends ConsumerStatefulWidget {
  const _DeviceRow({
    super.key,
    required this.phone,
    required this.onConfirmingChanged,
  });
  final PairedPhoneSummary phone;
  final ValueChanged<bool>? onConfirmingChanged;

  @override
  ConsumerState<_DeviceRow> createState() => _DeviceRowState();
}

class _DeviceRowState extends ConsumerState<_DeviceRow> {
  bool _busy = false;

  PairedPhoneSummary get phone => widget.phone;

  /// The bridge never learns a device's name — nothing writes `PairedPhone.label`,
  /// because admission carries an identity, not a profile. The name the user
  /// actually chose lives on the ACCOUNT device record, which is why the join
  /// through [accountDevicesByBridgeIdProvider] is what makes this row readable
  /// at all. Falling back to a truncated id keeps the row scannable when the
  /// account is unreachable.
  String _nameFor(DeviceSummary? account) =>
      account?.displayName ?? phone.label ?? _shortId(phone.phoneDeviceId);

  /// Revoke the ACCOUNT device, then drop the local record.
  ///
  /// Order matters and so does the pairing. Revoking alone leaves a row for a
  /// device that can no longer connect; clearing alone is theatre, because
  /// admission is account trust and the row rebuilds itself on the next hello.
  /// The local clear is best-effort — a failed one leaves a stale row, which is
  /// cosmetic, while a failed revoke means access is still live and must be
  /// said out loud.
  ///
  /// Everything it needs after the confirm is captured before it: the popup
  /// hosting this row can be dismissed while the modal is up, which unmounts
  /// the row, and the revoke must still land.
  Future<void> _signOut(DeviceSummary account) async {
    final devices = ref.read(devicesApiProvider);
    final roster = ref.read(remoteDevicesProvider.notifier);
    final toaster = AppToaster.maybeOf(context);
    final name = _nameFor(account);
    final ok = await _whileConfirming(
      widget.onConfirmingChanged,
      () => showCarbonConfirm(
        context,
        title: 'Sign out $name?',
        body:
            'It loses access to every machine on your account, not just this '
            'one, until you sign in on it again.',
        confirmLabel: 'Sign out',
        danger: true,
      ),
    );
    if (!ok) return;

    if (mounted) setState(() => _busy = true);
    final revoked = await devices.revoke(account.id);
    if (revoked) await roster.unpair(phonePubkey: phone.phonePubkey);
    if (mounted) setState(() => _busy = false);
    if (!revoked) {
      toaster?.showMessage(
        "Couldn't sign $name out. It still has access.",
        kind: ToastKind.error,
      );
    }
  }

  /// Drop a local record with no account device behind it. Honest here and
  /// only here: there is nothing left to revoke, so clearing IS the whole
  /// remedy rather than a stand-in for one.
  Future<void> _forget() async {
    final roster = ref.read(remoteDevicesProvider.notifier);
    setState(() => _busy = true);
    await roster.unpair(phonePubkey: phone.phonePubkey);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    // Three states, not two. Until the account inventory resolves we cannot
    // tell "still signed in" from "already gone", and the two take opposite
    // actions — so the row waits rather than guessing a label.
    final accounts = ref.watch(accountDevicesByBridgeIdProvider).value;
    final account = accounts?[phone.phoneDeviceId];
    final named = account?.displayName ?? phone.label;

    // Icon, not a labelled button: the row's job is to name a device, and a
    // word-wide action next to a name that can run long is the first thing to
    // squeeze it. What the glyph costs in explicitness the tooltip repays, and
    // sign-out also confirms. Forget does not: the record it clears is only
    // the leftover of a device the account no longer has.
    final action = switch ((accounts, account)) {
      // Until the account inventory resolves we cannot tell "still signed in"
      // from "already gone", and the two do different things — so the row
      // waits rather than firing whichever we guessed.
      (null, _) => CarbonButton.iconOnly(
        key: ValueKey('signout-${phone.phonePubkey}'),
        icon: const CarbonIcon(CarbonIcons.trashCan),
        semanticLabel: 'Checking which devices are still on your account…',
        focusableWhenDisabled: true,
      ),
      (_, final DeviceSummary a) => CarbonButton.iconOnly(
        key: ValueKey('signout-${phone.phonePubkey}'),
        icon: const CarbonIcon(CarbonIcons.trashCan),
        kind: CarbonButtonKind.dangerGhost,
        semanticLabel:
            'Sign out — revokes this device on your account, on every '
            'machine, not just here',
        onPressed: _busy
            ? null
            : () => detached('RemoteAccessPanel', 'device sign-out', () => _signOut(a)),
      ),
      _ => CarbonButton.iconOnly(
        key: ValueKey('forget-${phone.phonePubkey}'),
        icon: const CarbonIcon(CarbonIcons.trashCan),
        semanticLabel:
            'Forget — this device is no longer on your account; clears the '
            'record it left behind',
        onPressed: _busy
            ? null
            : () => detached('RemoteAccessPanel', 'device forget', _forget),
      ),
    };

    return CarbonContainedListRow(
      title: _nameFor(account),
      leading: CarbonIcon(_glyphFor(account?.platform)),
      content: _content(t, named != null, account),
      actions: [action],
    );
  }

  /// The name, then `Pixel 9 · last seen 2 mins ago`, then what that device
  /// last said about its RAM. The RAM line shows only while the device is
  /// live: the figure is a snapshot, so once it stops reporting it describes a
  /// device nobody can see, and the bridge keeps it until it next connects.
  Widget _content(CarbonThemeData t, bool named, DeviceSummary? account) {
    final stats = phone.stats;
    final helper = t.typography.helper.copyWith(color: t.colors.textSecondary);
    final model = stats?.model;
    final live = stats != null && isLiveReport(stats.reportedAt);
    final usage = live
        ? ramLine(total: stats.ramTotalBytes, free: stats.ramAvailableBytes)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _nameFor(account),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          // A human name is chrome; the id we fall back to is data.
          style: (named ? t.typography.body : t.typography.code).copyWith(
            color: t.colors.textPrimary,
          ),
        ),
        Text(
          model == null ? _lastSeen() : '$model · ${_lastSeen()}',
          key: ValueKey('device-seen-${phone.phonePubkey}'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: helper,
        ),
        if (usage != null)
          Text(
            usage,
            key: ValueKey('device-usage-${phone.phonePubkey}'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: helper,
          ),
      ],
    );
  }

  /// `last seen 2 mins ago`, or the raw stamp if the bridge sent something we
  /// can't parse — an unreadable timestamp is still more use than dropping the
  /// line, which is the only thing distinguishing two same-model devices.
  ///
  /// `lastSeenAt` moves only on admission, so a device that has stayed
  /// connected would read as seen when it connected; its latest stats report,
  /// re-sent while connected, is the fresher sighting.
  String _lastSeen() {
    final admitted = DateTime.tryParse(phone.lastSeenAt);
    final reported = DateTime.tryParse(phone.stats?.reportedAt ?? '');
    final at = admitted == null || reported == null
        ? admitted ?? reported
        : (reported.isAfter(admitted) ? reported : admitted);
    return 'last seen ${at == null ? phone.lastSeenAt : relativeTime(at.toLocal())}';
  }
}

/// A connected device re-reports every [DeviceStatsReporter.defaultInterval];
/// three missed reports read as gone. `reportedAt` is stamped by the bridge
/// this roster is read from, so there is no cross-device clock skew to absorb.
@visibleForTesting
bool isLiveReport(String? reportedAt, {DateTime? now}) {
  final at = DateTime.tryParse(reportedAt ?? '');
  if (at == null) return false;
  return (now ?? DateTime.now()).difference(at) <
      DeviceStatsReporter.defaultInterval * 3;
}

/// Platform strings come from the account record (`DeviceSummary.platform`),
/// written at provisioning by each client. Unknown falls to the phone glyph:
/// the roster's overwhelming case is a phone, and a wrong guess here is
/// cosmetic — the name beside it is what identifies the device.
CarbonIcons _glyphFor(String? platform) => switch (platform?.toLowerCase()) {
  'macos' || 'windows' || 'linux' => CarbonIcons.laptop,
  _ => CarbonIcons.mobile,
};

String _shortId(String id) => id.length > 8 ? id.substring(0, 8) : id;
