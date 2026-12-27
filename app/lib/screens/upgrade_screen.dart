import 'dart:io';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart' show MaterialPageRoute, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../analytics/events.dart';
import '../models/subscription_info.dart';
import '../providers/analytics.dart';
import '../providers/auth.dart';
import '../providers/subscription.dart';
import '../dialogs/remote_upgrade_dialog.dart';
import '../util/ab_log.dart';
import '../widgets/ab_status_helpers.dart' show caughtErrorCopy;

const _proYearlyFeatures = [
  'Up to {workers} — per person',
  'Invite your team, {seats}',
  'Unlimited terminal sessions',
  'File explorer & git viewer',
  'Browser preview tunneling',
  'End-to-end encrypted (QUIC/TLS 1.3) — relays cannot read content',
  'Priority support',
];

/// TEMP-PROMO: why the plan can't be bought, said in the CTA itself. "Coming
/// soon" reads as half-built to someone who arrived from a site that told them
/// the beta is free. This is now the only DEAD paid CTA left: web's pricing page
/// and the marketing site's plan cards capture an address in place, and
/// `device_cap_dialog.dart` — the app's own answer to the same problem — sends
/// the reader out to the site's capture rather than standing there disabled.
/// Carries no beta flag of its own: the whole static block this belongs to is
/// replaced when checkout opens.
const _unavailableCtaLabel = 'Available after beta';

/// Content column caps. Chosen from density, not window width, like the sign-in
/// column: a phone fills its width less the gutters, while a wide tablet or
/// desktop keeps lines readable.
const double _touchColumnWidth = 480;
const double _compactColumnWidth = 640;

double _columnWidth(CarbonThemeData t) =>
    t.isTouch ? _touchColumnWidth : _compactColumnWidth;

/// The machine count sits mid-sentence, so it has to agree with its noun —
/// Free is 1, and "1 machines" is the kind of thing a buyer notices.
String _machines(int n) => '$n machine${n == 1 ? '' : 's'}';

/// Null `maxSeats` is a plan whose seat count is a contract term, and also what
/// a server predating the field sends — neither can be stated as a ceiling.
String _seatCeiling(int? maxSeats) {
  if (maxSeats == null) return 'billed per seat';
  return 'up to $maxSeats seat${maxSeats == 1 ? '' : 's'}';
}

class UpgradeScreen extends ConsumerStatefulWidget {
  const UpgradeScreen({super.key, this.onClose});

  /// When set (root pricing gate), invoked instead of [Navigator.pop].
  final VoidCallback? onClose;

  @override
  ConsumerState<UpgradeScreen> createState() => _UpgradeScreenState();
}

class _UpgradeScreenState extends ConsumerState<UpgradeScreen> {
  @override
  void initState() {
    super.initState();
    // Fire the view event once per mount — build() can run many times per frame
    // and must stay side-effect free.
    ref.read(analyticsServiceProvider)?.track(AnalyticsEvents.pricingViewed);
    ref.listenManual(pricingCatalogProvider, (_, next) {
      if (!next.hasError || next.isLoading) return;
      AbLog.warn(
        'UpgradeScreen',
        'pricing load failed',
        fields: {'error': '${next.error}'},
      );
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) {
    final catalogAsync = ref.watch(pricingCatalogProvider);

    return AbCarbonScope(
      child: Builder(
        builder: (scoped) {
          final t = CarbonTheme.of(scoped);
          return Scaffold(
            backgroundColor: t.colors.background,
            body: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _PricingToolbar(
                    onClose: widget.onClose ?? () => Navigator.of(scoped).pop(),
                  ),
                  Expanded(
                    child: catalogAsync.when(
                      loading: () => const Center(
                        child: CarbonLoading(size: CarbonLoadingSize.small),
                      ),
                      error: (e, _) => _ErrorState(
                        message: caughtErrorCopy(
                          e,
                          "Couldn't load pricing. Check your connection and "
                          'try again.',
                        ),
                        onRetry: () => ref.invalidate(pricingCatalogProvider),
                      ),
                      data: (catalog) => _PricingBody(catalog: catalog),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Active subscription that must be managed on another platform (not this OS).
bool requiresCrossPlatformBillingOnDevice(
  SubscriptionInfo? info,
  PricingCatalog? catalog,
) {
  return requiresCrossPlatformBillingDialog(
    info,
    catalog,
    onIos: Platform.isIOS,
    onAndroid: Platform.isAndroid,
  );
}

class _PricingToolbar extends StatelessWidget {
  const _PricingToolbar({required this.onClose});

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
                    'PRICING',
                    style: t.typography.heading.copyWith(
                      color: t.colors.textPrimary,
                    ),
                  ),
                ),
              ),
              CarbonButton.iconOnly(
                icon: const CarbonIcon(CarbonIcons.close),
                semanticLabel: 'Close',
                onPressed: onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(CarbonSpacing.spacing05),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: _columnWidth(t)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CarbonNotification(
                kind: CarbonNotificationKind.error,
                subtitle: message,
              ),
              const SizedBox(height: CarbonSpacing.spacing04),
              CarbonButton(
                label: 'Retry',
                kind: CarbonButtonKind.tertiary,
                expand: true,
                onPressed: onRetry,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PricingBody extends StatelessWidget {
  const _PricingBody({required this.catalog});

  final PricingCatalog? catalog;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final catalog = this.catalog;
    if (catalog == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(CarbonSpacing.spacing05),
          child: Text(
            'Could not load pricing.',
            textAlign: TextAlign.center,
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
          ),
        ),
      );
    }

    final trialPlan = catalog.planBySlug('trial');
    final yearlyPlan = catalog.planBySlug('pro_yearly');
    final yearlyDisplay =
        yearlyPlan?.priceDisplay ?? catalog.yearlyPriceDisplay ?? '';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: _columnWidth(t)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _PricingHeader(),
              if (trialPlan != null) ...[
                const SizedBox(height: CarbonSpacing.spacing06),
                _FreeTrialBanner(
                  catalog: catalog,
                  trialPlan: trialPlan,
                  yearlyDisplay: yearlyDisplay,
                ),
              ],
              const SizedBox(height: CarbonSpacing.spacing06),
              if (yearlyPlan != null)
                _ProYearlyCard(plan: yearlyPlan, price: yearlyDisplay),
            ],
          ),
        ),
      ),
    );
  }
}

/// Disabled on purpose, and drawn at full strength inside a full-strength
/// card: Carbon dims a control, never the container around it.
class _PricingCta extends StatelessWidget {
  const _PricingCta({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) =>
      CarbonButton(label: label, expand: true, onPressed: null);
}

class _PricingHeader extends StatelessWidget {
  const _PricingHeader();

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Column(
      children: [
        Semantics(
          header: true,
          child: Text(
            'Simple, honest pricing',
            textAlign: TextAlign.center,
            style: t.typography.title.copyWith(color: t.colors.textPrimary),
          ),
        ),
        const SizedBox(height: CarbonSpacing.spacing04),
        Text(
          'Monitor and control your AI coding agents from anywhere, on your '
          'own machines. Pro is billed per seat — one per person on your '
          'team. End-to-end encrypted between your devices (QUIC/TLS 1.3); '
          'relays cannot read content.',
          textAlign: TextAlign.center,
          style: t.typography.body.copyWith(color: t.colors.textSecondary),
        ),
      ],
    );
  }
}

class _FreeTrialBanner extends StatelessWidget {
  const _FreeTrialBanner({
    required this.catalog,
    required this.trialPlan,
    required this.yearlyDisplay,
  });

  final PricingCatalog catalog;
  final PricingPlan trialPlan;
  final String yearlyDisplay;

  String _firstChargeDate() {
    final d = DateTime.now().toUtc().add(Duration(days: catalog.trialDays));
    return d.toIso8601String().substring(0, 10);
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);

    return CarbonLayerSurface(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: CarbonSpacing.spacing03,
            runSpacing: CarbonSpacing.spacing03,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const CarbonTag(label: 'FREE TRIAL', color: CarbonTagColor.blue),
              Text(
                '${catalog.trialDays}-day trial',
                style: t.typography.helper.copyWith(
                  color: t.colors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          Text(
            '${catalog.trialDays}-day free trial, then $yearlyDisplay '
            'per seat / year',
            style: t.typography.heading.copyWith(color: t.colors.textPrimary),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          Text(
            'Add your card to start. Up to ${_machines(trialPlan.workerLimit)} '
            'during the trial, on one seat — invite your team once it converts. '
            'Your card won\'t be charged until ${_firstChargeDate()} — cancel '
            'anytime before then to avoid the $yearlyDisplay per seat / year '
            'charge. Subscription renews automatically unless canceled.',
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
          ),
          const SizedBox(height: CarbonSpacing.spacing05),
          const _PricingCta(label: _unavailableCtaLabel),
        ],
      ),
    );
  }
}

class _ProYearlyCard extends StatelessWidget {
  const _ProYearlyCard({required this.plan, required this.price});

  final PricingPlan plan;
  final String price;

  @override
  Widget build(BuildContext context) {
    return _PlanCard(
      title: plan.label,
      price: price,
      priceSuffix: '/ seat / year',
      priceNote: 'Billed yearly, per seat.',
      features: _proYearlyFeatures,
      workers: plan.workerLimit,
      maxSeats: plan.maxSeats,
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.title,
    required this.price,
    required this.priceSuffix,
    required this.priceNote,
    required this.features,
    required this.workers,
    this.maxSeats,
  });

  final String title;
  final String price;
  final String priceSuffix;
  final String priceNote;
  final List<String> features;
  final int workers;
  final int? maxSeats;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);

    return CarbonLayerSurface(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: t.typography.headingLarge.copyWith(
              color: t.colors.textPrimary,
            ),
          ),
          const SizedBox(height: CarbonSpacing.spacing04),
          // One paragraph so the price and its suffix share a text baseline
          // and still wrap at narrow widths. Carbon sets prices in Plex Sans
          // like the rest of its type, not in the mono data face.
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: price,
                  style: t.typography.title.copyWith(
                    color: t.colors.textPrimary,
                  ),
                ),
                TextSpan(
                  text: ' $priceSuffix',
                  style: t.typography.label.copyWith(
                    color: t.colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          Text(
            priceNote,
            style: t.typography.helper.copyWith(color: t.colors.textSecondary),
          ),
          _FeatureList(items: features, workers: workers, maxSeats: maxSeats),
          const SizedBox(height: CarbonSpacing.spacing06),
          const _PricingCta(label: _unavailableCtaLabel),
        ],
      ),
    );
  }
}

class _FeatureList extends StatelessWidget {
  const _FeatureList({
    required this.items,
    required this.workers,
    this.maxSeats,
  });

  final List<String> items;
  final int workers;
  final int? maxSeats;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final body = t.typography.body;
    return Padding(
      padding: const EdgeInsets.only(top: CarbonSpacing.spacing05),
      child: Column(
        children: [
          for (final item in items) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Centred in the first line's box so the mark tracks the text
                // at any text scale instead of a hand-set offset.
                SizedBox(
                  height: MediaQuery.textScalerOf(
                    context,
                  ).scale(body.fontSize ?? 16) * (body.height ?? 1.4),
                  child: Center(
                    child: CarbonIcon(
                      CarbonIcons.checkmark,
                      size: 16,
                      color: t.colors.iconInteractive,
                    ),
                  ),
                ),
                const SizedBox(width: CarbonSpacing.spacing04),
                Expanded(
                  child: Text(
                    item
                        .replaceAll('{workers}', _machines(workers))
                        .replaceAll('{seats}', _seatCeiling(maxSeats)),
                    style: body.copyWith(color: t.colors.textSecondary),
                  ),
                ),
              ],
            ),
            const SizedBox(height: CarbonSpacing.spacing04),
          ],
        ],
      ),
    );
  }
}

typedef NativeUpgradePlatformCheck = bool Function();

bool defaultNativeUpgradePlatformCheck() =>
    Platform.isIOS || Platform.isAndroid;

/// Overridable in tests — [defaultNativeUpgradePlatformCheck] in production.
final nativeUpgradePlatformProvider = Provider<bool>(
  (ref) => defaultNativeUpgradePlatformCheck(),
);

Future<bool> maybeShowCrossPlatformBillingDialog(
  BuildContext context,
  ProviderContainer ref, {
  SubscriptionInfo? info,
  PricingCatalog? catalog,
}) async {
  if (!requiresCrossPlatformBillingOnDevice(info, catalog)) return false;
  final provider = resolveSubscriptionProvider(info, catalog);
  if (provider == null) return false;
  if (!context.mounted) return true;
  await showCrossPlatformBillingDialog(
    context,
    provider: provider,
    licenseApiUrl: ref.read(licenseApiUrlProvider),
  );
  return true;
}

/// Takes the container, not a `WidgetRef`: the invalidates below run after the
/// upgrade route pops, long after the widget that opened it may have gone.
Future<void> openUpgrade(
  BuildContext context,
  ProviderContainer ref, {
  NativeUpgradePlatformCheck? platformCheck,
}) async {
  final useNative = platformCheck != null
      ? platformCheck()
      : ref.read(nativeUpgradePlatformProvider);
  if (useNative) {
    SubscriptionInfo? info;
    PricingCatalog? catalog;
    try {
      info = await ref.read(subscriptionProvider.future);
      catalog = await ref.read(pricingCatalogProvider.future);
    } catch (_) {
      info = null;
      catalog = null;
    }
    if (!context.mounted) return;
    if (await maybeShowCrossPlatformBillingDialog(
      context,
      ref,
      info: info,
      catalog: catalog,
    )) {
      return;
    }
    if (!context.mounted) return;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const UpgradeScreen()));
    ref.invalidate(currentUserProvider);
    ref.invalidate(subscriptionProvider);
    ref.invalidate(pricingCatalogProvider);
    return;
  }
  await openUpgradeInBrowser(ref);
}
