import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../billing/pricing_visibility.dart';
import '../design/ab_carbon.dart';
import '../design/ab_carbon_theme.dart';
import '../design/app_toast.dart';
import '../lead/lead_strings.dart';
import '../models/pending_nav.dart';
import '../models/settings_section.dart';
import '../providers/agent_transport.dart';
import '../providers/auth.dart';
import '../providers/lead.dart';
import '../providers/ui_attention_providers.dart';
import '../services/account_api.dart';
import '../services/app_settings_service.dart';
import '../util/ab_log.dart';
import '../util/detached.dart';
import '../widgets/carbon_choice_tile.dart';
import '../widgets/carbon_inline_confirm.dart';
import '../widgets/sign_out_action.dart';
import 'upgrade_screen.dart';
import 'memory_screen.dart';

class _UiScaleStep {
  const _UiScaleStep(this.label, this.value);
  final String label;
  final double value;
}

const _uiScaleSteps = <_UiScaleStep>[
  _UiScaleStep('Compact', 0.85),
  _UiScaleStep('Default', 1.00),
  _UiScaleStep('Comfortable', 1.15),
  _UiScaleStep('Large', 1.30),
];

// Each rendered string is declared once and feeds both its widget and the
// section's search keywords, so a query matches exactly what is on screen.
const _kBillingLink = 'Pricing';
const _kThemeLabel = 'Theme';
const _kThemeHelper =
    'System follows your device: White in light mode, Gray 100 in dark mode.';
const _kAccentLabel = 'Accent';
const _kAccentHelper = 'Colors buttons, links, focus and selection.';
const _kResetAppearance = 'Reset appearance';
const _kUiSizeDescription =
    'Scales text across the app. Spacing and row heights stay constant.';
const _kReduceMotionTitle = 'Reduce motion';
const _kReduceMotionCaption =
    'Stops pulsing status dots and loading animations. '
    'Indicators hold a static "busy" state instead.';
const _kHideIgnoredTitle = 'Hide git-ignored files';
const _kHideIgnoredCaption =
    'Applies to the file tree and its filter box — '
    '@-mentions always skip ignored files, whatever this is set to.';
const _kMemoryLink = 'Manage machine memory';
const _kTerminalCopyTitle = 'Allow terminal programs to copy text';
const _kTerminalCopyCaption =
    'Applies to this device. Explicit copy and paste remain available.';
const _kTelemetryTitle = 'Anonymous usage analytics';
const _kTelemetryCaption =
    'No code, files, or prompts — ever. Opt out anytime.';
const _kPasswordLink = 'Manage password';
const _kPasswordHelper =
    'Set or change your password on the web, where a password change can '
    're-check who you are and sign out your other sessions.';
const _kDeleteAccountButton = 'Delete account';
const _kDeleteAccountHelper =
    'Permanently delete your account and all associated data. '
    'This cannot be undone.';
const _kDeleteWord = 'DELETE';

String _scaleDetail(_UiScaleStep step) =>
    '${step.value.toStringAsFixed(2)}×';

/// The widest the settings column grows; a form line longer than this stops
/// reading as one.
const double _kSettingsMaxWidth = 672;

const double _kSectionListWidth = 200;

/// What the dialog spends outside its body: title bar, the modal's own body
/// padding and its margin to the window edge.
const double _kDialogChromeHeight = 200;
const double _kDialogMinBodyHeight = 320;
const double _kDialogMaxBodyHeight = 560;

/// How far below the content's top edge a section header may sit and still
/// count as the one being read.
const double _kSpyTolerance = CarbonSpacing.spacing03;

/// The key [section]'s frame carries, and the handle a navigation scrolls to.
///
/// A [GlobalObjectKey] rather than a `GlobalKey` map held by the screen's
/// State, so the target can be named from outside that State — the enum value
/// IS the identity, so the same section yields an equal key on every rebuild.
/// Uniqueness holds because only one settings screen is ever mounted: on
/// desktop only the dialog is, on mobile only the page.
GlobalObjectKey settingsSectionKey(SettingsSection section) =>
    GlobalObjectKey(section);

extension SettingsSectionUI on SettingsSection {
  /// The section's header text. Lives beside the sections rather than on the
  /// model so display strings stay out of the model layer, and derived from the
  /// enum rather than written per call site so a header and the value that
  /// addresses it cannot drift apart.
  String get title => switch (this) {
    SettingsSection.billing => 'Billing',
    SettingsSection.appearance => 'Appearance',
    SettingsSection.uiSize => 'UI size',
    SettingsSection.accessibility => 'Accessibility',
    SettingsSection.files => 'Files',
    SettingsSection.privacy => 'Privacy',
    SettingsSection.help => 'Help',
    SettingsSection.account => 'Account',
  };
}

/// How [AppSettingsScreen] presents its sections.
enum AppSettingsPresentation {
  /// A full-screen page with its own header.
  page,

  /// A large Carbon modal with a section list beside the content; the host
  /// presents it with `showCarbonModal`.
  dialog,
}

class AppSettingsScreen extends ConsumerStatefulWidget {
  const AppSettingsScreen({
    super.key,
    this.onClose,
    this.presentation = AppSettingsPresentation.page,
  });

  /// Null closes the dialog through its route, or pops the page.
  final VoidCallback? onClose;
  final AppSettingsPresentation presentation;

  @override
  ConsumerState<AppSettingsScreen> createState() => _AppSettingsScreenState();
}

class _AppSettingsScreenState extends ConsumerState<AppSettingsScreen> {
  // A context under this screen's Carbon scope, which modals opened from here
  // must use: the State's own context sits above it.
  BuildContext? _scoped;

  // The page uses only the controller; the rest is the dialog's, which has a
  // section list to keep in step.
  final _contentController = ScrollController();
  final _searchController = TextEditingController();
  String _query = '';
  // A notifier, not State: the scroll spy moves it mid-scroll, and only the
  // section list shows it.
  final _current = ValueNotifier<SettingsSection?>(null);
  List<SettingsSection> _shownSections = const [];

  /// Every section the build offers, before the query filters them.
  List<SettingsSection> _builtSections = const [];

  /// True while a click or a link is scrolling the content, so the scroll spy
  /// does not fight the section that was just chosen.
  bool _scrollingToSection = false;
  int _scrollTicket = 0;

  // Account deletion is asked and answered in the Account section, so the
  // settings dialog never has a second modal over it. Held here rather than in
  // the section, which a search can filter away.
  bool _confirmingDelete = false;
  bool _deleting = false;
  String? _deleteError;

  /// Why the server would not delete, and where that is resolved.
  ({String title, String body, String label, Future<void> Function() resolve})?
  _deleteBlock;
  final _deleteWord = TextEditingController();
  final _deleteNode = FocusNode(debugLabel: 'delete account');
  final _deleteConfirmKey = GlobalKey();

  bool get _isDialog => widget.presentation == AppSettingsPresentation.dialog;

  @override
  void dispose() {
    _contentController
      ..removeListener(_syncCurrentToScroll)
      ..dispose();
    _searchController.dispose();
    _current.dispose();
    _deleteWord.dispose();
    _deleteNode.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _contentController.addListener(_syncCurrentToScroll);
    // A link naming a section writes it before this screen exists — the surface
    // it also names is what mounts us — so the first frame is the first chance
    // to honour it. Post-frame: the sections need to be laid out before one can
    // be scrolled to.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _drainPendingSettingsSection();
    });
  }

  /// Scroll to the section a navigation left in [pendingSettingsSectionProvider]
  /// and clear it, so a later mount cannot replay a spent link.
  ///
  /// A section stamped for another project is spent without scrolling: the
  /// settings surface belongs to the project it was opened over, and the user
  /// has since moved to a different one.
  void _drainPendingSettingsSection() {
    final pending = ref.read(pendingSettingsSectionProvider);
    if (pending == null) return;
    ref.read(pendingSettingsSectionProvider.notifier).set(null);
    if (pending.target != ref.read(selectedTargetProvider)) return;
    _scrollToSection(pending.value);
  }

  /// Brings [section]'s header to the top of the content.
  ///
  /// An absent section is dropped, retaining the codec's
  /// degrade-rather-than-reject contract, including the old Help address now
  /// served by the account menu. One the search is hiding is not absent: the
  /// query is cleared and the scroll waits for the section to be built.
  void _scrollToSection(SettingsSection section) {
    final ctx = settingsSectionKey(section).currentContext;
    if (ctx == null) {
      if (_query.isNotEmpty && _builtSections.contains(section)) {
        _searchController.clear();
        _setQuery('');
        _current.value = section;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToSection(section);
        });
      }
      return;
    }
    final target = ctx.findRenderObject();
    if (target == null || !_contentController.hasClients) return;
    _current.value = section;
    // This view's own position rather than Scrollable.ensureVisible, which
    // would also drag the modal's body scroller that a short window leaves
    // scrollable. A zero duration (reduced motion) jumps; animateTo asserts.
    final position = _contentController.position;
    final ticket = ++_scrollTicket;
    _scrollingToSection = true;
    _run('scroll to section', () async {
      try {
        await position.ensureVisible(
          target,
          // Header to the top of the viewport: a section is a block, and
          // landing on its first row reads as "here it is" where centring it
          // does not.
          alignment: 0,
          duration: CarbonMotion.resolve(ctx, CarbonMotion.moderate02),
          curve: CarbonMotion.standard,
        );
      } finally {
        if (ticket == _scrollTicket) _scrollingToSection = false;
      }
    });
  }

  /// How far [section]'s top sits below the content viewport's top edge, or
  /// null while it is not laid out.
  double? _offsetBelowViewportTop(SettingsSection section) {
    final box = settingsSectionKey(section).currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached) return null;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return null;
    return box.localToGlobal(Offset.zero, ancestor: viewport).dy;
  }

  /// Marks as current the last section whose header has reached the top, or
  /// the last section once the content cannot scroll further, where the final
  /// short sections could never otherwise reach the top.
  void _syncCurrentToScroll() {
    if (_scrollingToSection || _shownSections.isEmpty) return;
    if (!_contentController.hasClients) return;
    SettingsSection? found;
    for (final section in _shownSections) {
      final top = _offsetBelowViewportTop(section);
      if (top == null) continue;
      // Sections are laid out in order, so none after this one has arrived.
      if (top > _kSpyTolerance) break;
      found = section;
    }
    final position = _contentController.position;
    if (position.maxScrollExtent > 0 &&
        position.pixels >= position.maxScrollExtent - 1) {
      found = _shownSections.last;
    }
    _current.value = found ?? _shownSections.first;
  }

  void _setQuery(String query) {
    if (query == _query) return;
    setState(() => _query = query);
    _current.value = null;
    if (_contentController.hasClients) {
      _scrollingToSection = true;
      _contentController.jumpTo(0);
      _scrollingToSection = false;
    }
  }

  void _askDeleteAccount() {
    _deleteWord.clear();
    setState(() {
      _confirmingDelete = true;
      _deleteError = null;
      _deleteBlock = null;
    });
    // The question is taller than the button it replaces.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _deleteConfirmKey.currentContext?.findRenderObject();
      if (!mounted || target == null) return;
      _run(
        'show delete confirmation',
        () => _contentController.position.ensureVisible(
          target,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
    });
  }

  void _closeDeleteConfirm() {
    setState(() {
      _confirmingDelete = false;
      _deleting = false;
      _deleteError = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _deleteNode.requestFocus();
    });
  }

  Future<void> _deleteAccount() async {
    final scoped = _scoped;
    if (scoped == null || _deleting) return;
    // Captured before the await: Escape or a scrim click can close the dialog
    // while the server is deleting, and the local sign-out must still follow.
    final container = ref.container;
    final toaster = AppToaster.maybeOf(scoped);
    setState(() {
      _deleting = true;
      _deleteError = null;
    });
    DeleteAccountReply reply;
    try {
      reply = await container.read(accountApiProvider).deleteAccount();
    } catch (e) {
      AbLog.warn(
        'AppSettingsScreen',
        'delete account failed',
        fields: {'error': '$e'},
      );
      reply = (result: DeleteAccountResult.error, message: null);
    }
    final (:result, :message) = reply;
    if (result == DeleteAccountResult.ok) {
      // Full local teardown + provider invalidation; the root re-renders in
      // its signed-out state (sign-in screen on mobile).
      await hardSignOutFromUi(container, toaster);
      if (mounted) _closeDeleteConfirm();
      return;
    }
    if (!mounted) return;
    if (result == DeleteAccountResult.error) {
      setState(() {
        _deleting = false;
        _deleteError =
            'Could not delete account. Check your connection and try again.';
      });
      return;
    }
    _deleteBlock = switch (result) {
      DeleteAccountResult.blockedBySubscription => (
        title: 'Cancel your subscription first',
        body:
            'You have an active subscription. Cancel it before deleting your '
            'account. Subscriptions billed by the App Store or Google Play must '
            'also be cancelled in your store account.',
        label: 'Manage subscription',
        resolve: () => openManageSubscription(ref.container),
      ),
      DeleteAccountResult.blockedByTeam => (
        title: 'Remove your team members first',
        body:
            message ??
            'Your account still has team members. Remove them on the Team '
                'page, or contact support to transfer ownership, before '
                'deleting your account.',
        label: 'Manage team',
        resolve: () => openAccountInBrowser(ref.container, path: '/team'),
      ),
      // The web account page renders every block the server knows, including
      // ones newer than this build.
      _ => (
        title: "Account can't be deleted yet",
        body:
            message ??
            'Something on your account has to be resolved first. Your account '
                'page says what it is.',
        label: 'Open account',
        resolve: () => openAccountInBrowser(ref.container),
      ),
    };
    _closeDeleteConfirm();
  }

  Widget _deleteAccountControl() {
    if (_confirmingDelete) {
      return CarbonInlineConfirm(
        key: _deleteConfirmKey,
        title: _kDeleteAccountButton,
        body:
            'This permanently deletes your account, sessions, connected '
            'devices, and sign-in credentials. This cannot be undone.',
        confirmLabel: _kDeleteAccountButton,
        danger: true,
        busy: _deleting,
        error: _deleteError,
        // The field takes initial focus rather than Cancel: the button stays
        // disabled until the word is typed, so Cancel is not what a keyboard
        // user needs first.
        focusCancel: false,
        onConfirm: _deleteWord.text.trim() == _kDeleteWord
            ? () => _run('delete account', _deleteAccount)
            : null,
        onCancel: _closeDeleteConfirm,
        child: CarbonTextInput(
          controller: _deleteWord,
          label: 'Type $_kDeleteWord to confirm',
          autofocus: true,
          readOnly: _deleting,
          onChanged: (_) => setState(() {}),
        ),
      );
    }
    return _FieldGroup(
      helper: _kDeleteAccountHelper,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_deleteBlock case final block?) ...[
            Semantics(
              liveRegion: true,
              child: CarbonNotification(
                kind: CarbonNotificationKind.warning,
                title: block.title,
                subtitle: block.body,
                action: CarbonNotificationAction(
                  label: block.label,
                  onPressed: () => _run('resolve delete block', block.resolve),
                ),
              ),
            ),
            const SizedBox(height: CarbonSpacing.spacing05),
          ],
          CarbonButton(
            label: _kDeleteAccountButton,
            kind: CarbonButtonKind.dangerTertiary,
            focusNode: _deleteNode,
            onPressed: _askDeleteAccount,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsServiceProvider);
    final service = ref.read(appSettingsServiceProvider.notifier);
    final signedIn = ref.watch(currentUserProvider).value != null;
    final nativeUpgrade = ref.watch(nativeUpgradePlatformProvider);
    final leadSupported = ref
        .watch(machineLeadSupportProvider)
        .values
        .any((v) => v);

    // Links that land while this screen is already up (and back/forward over
    // them) drain here; the initState post-frame callback covers the mount.
    ref.listen<PendingNav<SettingsSection>?>(pendingSettingsSectionProvider, (
      _,
      next,
    ) {
      if (next == null) return;
      _drainPendingSettingsSection();
    });

    final content = Builder(
      builder: (scoped) {
        _scoped = scoped;
        final sections = _buildSections(
          scoped,
          settings,
          service,
          signedIn,
          nativeUpgrade,
          leadSupported,
        );
        return _isDialog
            ? _buildDialogBody(scoped, sections)
            : _buildPage(scoped, sections);
      },
    );
    return _isDialog
        // The route already carries the presenting context's Carbon theme, so
        // no scope of our own is needed here.
        ? CarbonModal(
            title: 'Settings',
            size: CarbonModalSize.lg,
            onClose: widget.onClose,
            body: content,
          )
        : AbCarbonScope(child: content);
  }

  void _run(String what, Future<void> Function() action) =>
      detached('AppSettingsScreen', what, action);

  /// Every section this build shows, in display order. Both presentations lay
  /// out this one list, and the dialog's section list is derived from it, so a
  /// section gated out here never appears in either.
  List<_Section> _buildSections(
    BuildContext scoped,
    AppSettings settings,
    AppSettingsService service,
    bool signedIn,
    bool nativeUpgrade,
    bool leadSupported,
  ) {
    final t = CarbonTheme.of(scoped);
    return <_Section>[
      if (kPricingSurfacesEnabled && nativeUpgrade)
        _Section(
          section: SettingsSection.billing,
          keywords: _kBillingLink,
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: CarbonLink(
                label: _kBillingLink,
                icon: const CarbonIcon(CarbonIcons.arrowRight),
                onPressed: () => openUpgrade(scoped, ref.container),
              ),
            ),
          ],
        ),
      _Section(
        section: SettingsSection.appearance,
        keywords:
            '$_kThemeLabel $_kThemeHelper $_kAccentLabel $_kAccentHelper '
            '$_kResetAppearance '
            '${AbAppTheme.values.map((theme) => theme.label).join(' ')} '
            '${AbAccent.values.map((accent) => accent.label).join(' ')}',
        children: [
          _FieldGroup(
            label: _kThemeLabel,
            helper: _kThemeHelper,
            child: Wrap(
              spacing: CarbonSpacing.spacing03,
              runSpacing: CarbonSpacing.spacing03,
              children: [
                for (final theme in AbAppTheme.values)
                  CarbonChoiceTile(
                    label: theme.label,
                    selected: settings.theme == theme,
                    preview: _ThemePreview(
                      theme: theme,
                      accent: settings.accent,
                    ),
                    onPressed: () =>
                        _run('set theme', () => service.setTheme(theme)),
                  ),
              ],
            ),
          ),
          _FieldGroup(
            label: _kAccentLabel,
            helper: _kAccentHelper,
            child: Wrap(
              spacing: CarbonSpacing.spacing03,
              runSpacing: CarbonSpacing.spacing03,
              children: [
                for (final accent in AbAccent.values)
                  CarbonChoiceTile(
                    label: accent.label,
                    selected: settings.accent == accent,
                    preview: _Swatches([accent.swatchUnder(t.scheme)]),
                    onPressed: () => _run(
                      'set accent',
                      () => service.setAccent(accent),
                    ),
                  ),
              ],
            ),
          ),
          // Inside the section, so where it sits says what it resets.
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CarbonButton(
              label: _kResetAppearance,
              kind: CarbonButtonKind.ghost,
              onPressed: () =>
                  _run('reset appearance', service.resetAppearance),
            ),
          ),
        ],
      ),
      _Section(
        section: SettingsSection.uiSize,
        keywords: _uiScaleSteps
            .map((step) => '${step.label} ${_scaleDetail(step)}')
            .join(' '),
        description: _kUiSizeDescription,
        children: [
          Wrap(
            spacing: CarbonSpacing.spacing03,
            runSpacing: CarbonSpacing.spacing03,
            children: [
              for (final step in _uiScaleSteps)
                CarbonChoiceTile(
                  label: step.label,
                  detail: _scaleDetail(step),
                  selected: settings.uiScale == step.value,
                  onPressed: () => _run(
                    'set ui scale',
                    () => service.setUiScale(step.value),
                  ),
                ),
            ],
          ),
        ],
      ),
      _Section(
        section: SettingsSection.accessibility,
        keywords: '$_kReduceMotionTitle $_kReduceMotionCaption',
        children: [
          _SettingToggle(
            title: _kReduceMotionTitle,
            caption: _kReduceMotionCaption,
            value: settings.reduceMotion,
            onChanged: (v) => _run(
              'set reduce motion',
              () => service.setReduceMotion(v),
            ),
          ),
        ],
      ),
      _Section(
        section: SettingsSection.files,
        keywords: '$_kHideIgnoredTitle $_kHideIgnoredCaption',
        children: [
          _SettingToggle(
            title: _kHideIgnoredTitle,
            caption: _kHideIgnoredCaption,
            value: settings.hideGitIgnoredFiles,
            onChanged: (v) => _run(
              'set hide git-ignored files',
              () => service.setHideGitIgnoredFiles(v),
            ),
          ),
        ],
      ),
      _Section(
        section: SettingsSection.privacy,
        keywords:
            '$_kMemoryLink $_kTerminalCopyTitle $_kTerminalCopyCaption '
            '$_kTelemetryTitle $_kTelemetryCaption'
            '${leadSupported ? ' $kLeadRawTranscriptTitle $kLeadRawTranscriptCaption' : ''}',
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CarbonLink(
              label: _kMemoryLink,
              icon: const CarbonIcon(CarbonIcons.arrowRight),
              onPressed: () => openMemoryScreen(scoped, null),
            ),
          ),
          _SettingToggle(
            title: _kTerminalCopyTitle,
            caption: _kTerminalCopyCaption,
            value: settings.terminalProgramCopies,
            onChanged: (v) => _run(
              'set terminal program copies',
              () => service.setTerminalProgramCopies(v),
            ),
          ),
          _SettingToggle(
            title: _kTelemetryTitle,
            caption: _kTelemetryCaption,
            value: settings.telemetryEnabled,
            onChanged: (v) => _run(
              'set telemetry',
              () => service.setTelemetryEnabled(v),
            ),
          ),
          if (leadSupported)
            _SettingToggle(
              title: kLeadRawTranscriptTitle,
              caption: kLeadRawTranscriptCaption,
              value: settings.showLeadRawTranscript,
              onChanged: (v) => _run(
                'set show lead raw transcript',
                () => service.setShowLeadRawTranscript(v),
              ),
            ),
        ],
      ),
      // Everything here acts on an account, so with none there is nothing
      // to show — not even a header over an empty block.
      if (signedIn)
        _Section(
          section: SettingsSection.account,
          keywords:
              '$_kPasswordLink $_kPasswordHelper $_kDeleteAccountButton '
              '$_kDeleteAccountHelper',
          children: [
            _FieldGroup(
              helper: _kPasswordHelper,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: CarbonLink(
                  label: _kPasswordLink,
                  icon: const CarbonIcon(CarbonIcons.launch),
                  onPressed: () => _run(
                    'open account page',
                    () => openAccountInBrowser(ref.container),
                  ),
                ),
              ),
            ),
            _deleteAccountControl(),
          ],
        ),
    ];
  }

  Widget _buildPage(BuildContext scoped, List<_Section> sections) {
    final t = CarbonTheme.of(scoped);
    return ColoredBox(
      color: t.colors.background,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SettingsHeader(
            onClose: widget.onClose ?? () => Navigator.of(scoped).pop(),
          ),
          Expanded(
            child: _scrollingContent(
              sections,
              padding: const EdgeInsets.all(CarbonSpacing.spacing05),
            ),
          ),
        ],
      ),
    );
  }

  // Not a ListView: scroll-to-section resolves its target through the
  // section's key context, and a lazy sliver has built no element for a
  // section below the fold — null exactly for the sections a link is most
  // useful for. A handful of cheap blocks is affordable eagerly.
  Widget _scrollingContent(
    List<_Section> sections, {
    required EdgeInsets padding,
  }) => SingleChildScrollView(
    controller: _contentController,
    padding: padding,
    child: Align(
      alignment: AlignmentDirectional.topStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _kSettingsMaxWidth),
        child: CarbonForm(children: sections),
      ),
    ),
  );

  Widget _buildDialogBody(BuildContext scoped, List<_Section> sections) {
    final t = CarbonTheme.of(scoped);
    final query = _query.trim().toLowerCase();
    final shown = [
      for (final section in sections)
        if (section.matches(query)) section,
    ];
    _builtSections = [for (final section in sections) section.section];
    _shownSections = [for (final section in shown) section.section];
    // CarbonModal scrolls its body, so a child that fills the dialog needs a
    // height of its own; the floor lets a very short window fall back to that
    // outer scroll instead of overflowing.
    final height = (MediaQuery.sizeOf(scoped).height - _kDialogChromeHeight)
        .clamp(_kDialogMinBodyHeight, _kDialogMaxBodyHeight)
        .toDouble();
    return SizedBox(
      height: height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CarbonSearch(
            controller: _searchController,
            placeholder: 'Search settings',
            semanticLabel: 'Search settings',
            autofocus: true,
            onChanged: _setQuery,
          ),
          const SizedBox(height: CarbonSpacing.spacing05),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Each pane is its own traversal group so Tab runs search, then
                // the whole list, then the content, rather than interleaving
                // the two by position.
                SizedBox(
                  width: _kSectionListWidth,
                  child: FocusTraversalGroup(
                    child: Semantics(
                      container: true,
                      role: SemanticsRole.navigation,
                      label: 'Settings sections',
                      // CarbonSideNav itself paints the background token,
                      // which would show as a darker well on the modal's layer.
                      child: CarbonSideNavScope(
                        child: SingleChildScrollView(
                          child: ValueListenableBuilder(
                            valueListenable: _current,
                            builder: (context, chosen, _) {
                              final current = _shownSections.contains(chosen)
                                  ? chosen
                                  : _shownSections.firstOrNull;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  for (final section in _shownSections)
                                    CarbonSideNavLink(
                                      label: section.title,
                                      large: true,
                                      current: section == current,
                                      onPressed: () =>
                                          _scrollToSection(section),
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: CarbonBorders.hairline,
                  child: ColoredBox(color: t.borderSubtle(1)),
                ),
                Expanded(
                  child: shown.isEmpty
                      ? Padding(
                          padding: const EdgeInsetsDirectional.only(
                            start: CarbonSpacing.spacing05,
                          ),
                          child: Text(
                            'No settings match "${_query.trim()}".',
                            style: t.typography.body.copyWith(
                              color: t.colors.textSecondary,
                            ),
                          ),
                        )
                      : FocusTraversalGroup(
                          child: _scrollingContent(
                            shown,
                            padding: const EdgeInsets.symmetric(
                              horizontal: CarbonSpacing.spacing05,
                            ),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The surface's toolbar, the same shape as the Memory header. Phones get the
/// close button alone: settings has no drawer button of its own.
class _SettingsHeader extends StatelessWidget {
  const _SettingsHeader({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.borderSubtle(1))),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: CarbonSizes.lg),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(
            start: CarbonSpacing.spacing05,
            end: CarbonSpacing.spacing03,
          ),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    'App settings',
                    style: t.typography.heading.copyWith(
                      color: t.colors.textPrimary,
                    ),
                  ),
                ),
              ),
              CarbonButton.iconOnly(
                icon: const CarbonIcon(CarbonIcons.close),
                semanticLabel: 'Close settings',
                onPressed: onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One addressable block of the settings list: an unframed, titled section
/// whose key is derived from [section], so every section is reachable by a
/// `nav/settings?section=` link by construction rather than by remembering to
/// pass one. The key sits on this outermost widget, which is what a scroll to
/// the section measures.
class _Section extends StatelessWidget {
  _Section({
    required this.section,
    this.description,
    required this.keywords,
    required this.children,
  }) : super(key: settingsSectionKey(section));

  final SettingsSection section;
  final String? description;

  /// The text the section shows beyond its title and [description], which
  /// the dialog's search matches. Declared beside the section rather than
  /// read off the built widgets, so a search never depends on what is laid
  /// out.
  final String keywords;
  final List<Widget> children;

  /// Whether this section answers [query], already trimmed and lower-cased.
  bool matches(String query) =>
      query.isEmpty ||
      '${section.title} ${description ?? ''} $keywords'.toLowerCase().contains(
        query,
      );

  @override
  Widget build(BuildContext context) => CarbonFormSection(
    title: section.title,
    description: description,
    spacing: CarbonSpacing.spacing05,
    children: children,
  );
}

/// A control with an optional label above it and helper text below, in the
/// positions Carbon gives a form field's.
class _FieldGroup extends StatelessWidget {
  const _FieldGroup({this.label, this.helper, required this.child});

  final String? label;
  final String? helper;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label != null) ...[
          Text(
            label!,
            style: t.typography.label.copyWith(color: t.colors.textSecondary),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
        ],
        child,
        if (helper != null) ...[
          const SizedBox(height: CarbonSpacing.spacing03),
          Text(
            helper!,
            style: t.typography.helper.copyWith(color: t.colors.textSecondary),
          ),
        ],
      ],
    );
  }
}

/// A Carbon stacked toggle: label above, the On/Off word beside the switch,
/// and the caption below. The label is part of the toggle's tap target.
class _SettingToggle extends StatelessWidget {
  const _SettingToggle({
    required this.title,
    required this.caption,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String caption;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => _FieldGroup(
    helper: caption,
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: CarbonToggle(
        labelText: title,
        value: value,
        onChanged: onChanged,
      ),
    ),
  );
}

/// A theme's background, first layer and accent side by side; for System,
/// White's and Gray 100's.
class _ThemePreview extends StatelessWidget {
  const _ThemePreview({required this.theme, required this.accent});

  final AbAppTheme theme;
  final AbAccent accent;

  @override
  Widget build(BuildContext context) {
    final light = carbonColorsFor(theme.schemeUnder(Brightness.light), accent);
    final dark = carbonColorsFor(theme.schemeUnder(Brightness.dark), accent);
    if (light == dark) {
      return _Swatches([light.background, light.layer01, light.interactive]);
    }
    return _Swatches([
      light.background,
      light.interactive,
      dark.background,
      dark.interactive,
    ]);
  }
}

/// Solid colour blocks in a row, each ruled so a swatch matching the tile
/// behind it still shows its edge.
class _Swatches extends StatelessWidget {
  const _Swatches(this.colors);

  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    final rule = CarbonTheme.of(context).borderSubtle(1);
    return Row(
      children: [
        for (final color in colors)
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: color,
                border: Border.all(color: rule),
              ),
              child: const SizedBox(height: CarbonSpacing.spacing05),
            ),
          ),
      ],
    );
  }
}
