import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../demo/demo_identity.dart';
import '../providers/demo_mode.dart';
import '../providers/first_run.dart';
import '../providers/agent_setup.dart';
import '../providers/ui_attention_providers.dart';
import '../utils/platform_utils.dart';
import 'agent_setup.dart';

/// Latch newly-done steps and record completion, from build — via a microtask,
/// because provider state must never be written during build. Idempotent: the
/// notifier's own no-op guards make a double-fired microtask harmless.
void _latchAndMaybeComplete(WidgetRef ref, List<FirstRunStep> steps) {
  // The demo answers several of these steps with canned data — Recent lists
  // sample sessions, the picker lists a sample project — and the latch is
  // permanent. A reviewer who opens the sample project must not come back to a
  // checklist claiming they already started a session on a real machine.
  if (ref.read(demoModeProvider)) return;
  final state = ref.read(firstRunProvider);
  final newlyDone = {
    for (final s in steps)
      if (s.done && !state.completedSteps.contains(s.id)) s.id,
  };
  final allDone = steps.every((s) => s.done);
  if (newlyDone.isEmpty && !(allDone && !state.checklistCompleted)) return;
  // Capture the container, not ref: the microtask may outlive the widget
  // (same hazard as carrying a WidgetRef across an await — see app/AGENTS.md).
  final container = ref.container;
  Future.microtask(() {
    final n = container.read(firstRunProvider.notifier);
    if (newlyDone.isNotEmpty) n.latchSteps(newlyDone);
    // markChecklistCompleted flips firstRunChecklistVisibleProvider false, so
    // the surface unmounts on the next frame — the "never re-show" persistence.
    if (allDone) n.markChecklistCompleted();
  });
}

/// Contextual one-liner for the FIRST unchecked desktop step. Sign-in gets
/// none — the sign-in screen owns that flow. Kept short enough to survive the
/// sidebar's ~244px of text width without turning into a paragraph.
String? _desktopHintFor(String? firstOpenStepId) => switch (firstOpenStepId) {
  // Names no surface on purpose: from the sidebar the nearest Open Folder
  // button is the drawer's own empty state, from New Session it is the
  // composer, and the hint cannot know which one the user is looking at.
  FirstRunStepIds.openProject => 'Open a folder to add your first project.',
  FirstRunStepIds.startSession => 'Pick a project, describe a task, hit send.',
  FirstRunStepIds.connectPhone =>
    'Sign in to Antgrid on your phone with this account.',
  _ => null,
};

/// Desktop setup checklist, docked in the sidebar directly above `UpdateRow`
/// and the account footer.
///
/// The drawer stays mounted both before and inside a session, so live setup
/// signals can be latched wherever the user completes a step.
///
/// Whether [FirstRunSetupSection] will render anything right now.
///
/// The section's own gate, hoisted so a host can also skip the chrome it would
/// otherwise wrap around nothing — the drawer's dock supplies a scroll view,
/// which would otherwise outlive the checklist by the whole life of the
/// install. Keep this as the single expression both sides read.
bool desktopSetupSectionVisible(WidgetRef ref) =>
    !isMobilePlatform &&
    // Its steps are about the user's own machine and its actions leave for
    // surfaces the demo has no account behind — including the button that
    // opens this very demo.
    !ref.watch(demoModeProvider) &&
    ref.watch(firstRunChecklistVisibleProvider);

/// Self-gates (mobile / dismissed / completed ⇒ shrink), so the call site stays
/// a single stable line — or [desktopSetupSectionVisible] where the host has
/// chrome of its own to skip.
class FirstRunSetupSection extends ConsumerWidget {
  const FirstRunSetupSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!desktopSetupSectionVisible(ref)) return const SizedBox.shrink();
    final steps = ref.watch(desktopFirstRunStepsProvider);
    _latchAndMaybeComplete(ref, steps);
    final t = CarbonTheme.of(context);
    final scope = CarbonSideNavScope.of(context);
    final collapsed = ref.watch(
      firstRunProvider.select((s) => s.checklistCollapsed),
    );
    final doneCount = steps.where((s) => s.done).length;
    final firstOpen = steps.firstWhereOrNull((s) => !s.done);
    final detectingAgent = firstOpen?.id == FirstRunStepIds.detectAgent;
    final hint = _desktopHintFor(firstOpen?.id);
    final machine = detectingAgent
        ? ref.watch(agentSetupMachineProvider)
        : null;
    final setupOnCanvas =
        detectingAgent &&
        ref.watch(workbenchSurfaceProvider) == WorkbenchSurface.newSession &&
        ref.watch(newSessionNeedsAgentSetupProvider);
    final duration = CarbonMotion.resolve(context, CarbonMotion.fast02);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: t.borderSubtle(0),
            width: CarbonBorders.hairline,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            // The dismiss button centres on the drawer's trailing rail.
            padding: EdgeInsetsDirectional.only(
              start: scope.inset,
              end: scope.endInset,
            ),
            child: Row(
              children: [
                Expanded(
                  child: CarbonInteraction(
                    onPressed: () => ref
                        .read(firstRunProvider.notifier)
                        .toggleChecklistCollapsed(),
                    label: 'Setup · $doneCount/${steps.length}',
                    expanded: !collapsed,
                    excludeChildSemantics: true,
                    builder: (context, state, _) => CarbonFocusRing(
                      visible: state.focusVisible,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: t.minTarget),
                        child: Row(
                          children: [
                            AnimatedRotation(
                              turns: collapsed
                                  ? (Directionality.of(context) ==
                                          TextDirection.rtl
                                      ? 0.25
                                      : -0.25)
                                  : 0,
                              duration: duration,
                              child: CarbonIcon(
                                CarbonIcons.chevronDown,
                                color: t.colors.iconSecondary,
                              ),
                            ),
                            const SizedBox(width: CarbonSpacing.spacing03),
                            Expanded(
                              child: Text(
                                'Setup · $doneCount/${steps.length}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.typography.heading.copyWith(
                                  color: t.colors.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                CarbonButton.iconOnly(
                  icon: const CarbonIcon(CarbonIcons.close),
                  semanticLabel: "Dismiss — won't show again",
                  size: CarbonButtonSize.extraSmall,
                  onPressed: () =>
                      ref.read(firstRunProvider.notifier).dismissChecklist(),
                ),
              ],
            ),
          ),
          if (!collapsed)
            Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                scope.inset,
                0,
                scope.endInset,
                CarbonSpacing.spacing05,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < steps.length; i++) ...[
                    if (i > 0) const SizedBox(height: CarbonSpacing.spacing03),
                    // Compare ids, not references: record identity is
                    // unspecified in Dart (a record can be re-boxed between
                    // reads).
                    _CarbonFirstRunStep(
                      step: steps[i],
                      isCursor: steps[i].id == firstOpen?.id,
                    ),
                    if (steps[i].id == firstOpen?.id) ...[
                      if (detectingAgent) ...[
                        const SizedBox(height: CarbonSpacing.spacing03),
                        if (setupOnCanvas)
                          Text(
                            'Set up an agent in the New Session panel.',
                            style: t.typography.helper.copyWith(
                              color: t.colors.textSecondary,
                            ),
                          )
                        else
                          AgentSetupHelp(key: ValueKey(machine!.uuid)),
                        const SizedBox(height: CarbonSpacing.spacing03),
                      ] else if (hint != null) ...[
                        const SizedBox(height: CarbonSpacing.spacing03),
                        Text(
                          hint,
                          style: t.typography.helper.copyWith(
                            color: t.colors.textHelper,
                          ),
                        ),
                      ],
                    ],
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Mobile first-run checklist — fills the Recent canvas's empty slot until the
/// three steps that make the rest of the UI exist are done (or the user
/// dismisses it). Successor to the static connect-machine guide: same centered
/// skeleton, but the rows check themselves off from live signals.
///
/// Whether [MobileFirstRunChecklist] will render anything right now.
///
/// The mobile half of [desktopSetupSectionVisible], demo gate and all: its
/// steps describe the user's own machine, `mobileFirstRunStepsProvider` reaches
/// the keychain and `/account/agents` to answer them, its dismiss is a
/// permanent on-disk latch, and its closing action opens the very demo it would
/// be rendering inside. Hoisted so a host can skip the chrome it would wrap
/// around nothing, same as the desktop predicate.
bool mobileFirstRunChecklistVisible(WidgetRef ref) =>
    isMobilePlatform &&
    !ref.watch(demoModeProvider) &&
    ref.watch(firstRunChecklistVisibleProvider);

/// One step of either checklist: the first unchecked step reads as in progress
/// and later ones as not started.
///
/// The label sits beside a glyph-only indicator rather than inside one because
/// the indicator's own label is a single line, and these steps are sentences
/// that must wrap on a phone.
class _CarbonFirstRunStep extends StatelessWidget {
  const _CarbonFirstRunStep({required this.step, required this.isCursor});

  final FirstRunStep step;

  /// True for the first unchecked step only.
  final bool isCursor;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CarbonIconIndicator(
          kind: step.done
              ? CarbonIconIndicatorKind.succeeded
              : (isCursor
                    ? CarbonIconIndicatorKind.inProgress
                    : CarbonIconIndicatorKind.notStarted),
          // The kind is drawn, never spoken, so the state goes in the words.
          label:
              '${step.label}, '
              '${step.done ? 'done' : (isCursor ? 'next' : 'not started')}',
          compact: true,
        ),
        const SizedBox(width: CarbonSpacing.spacing03),
        Expanded(
          // The compact indicator already names the step for assistive
          // technology.
          child: ExcludeSemantics(
            child: Text(
              step.label,
              style: t.typography.body.copyWith(
                color: isCursor && !step.done
                    ? t.colors.textPrimary
                    : t.colors.textSecondary,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Stays on the canvas rather than following the desktop checklist into the
/// drawer: on mobile that drawer is a slide-in behind a hamburger, and
/// onboarding a user has to go looking for is not onboarding.
///
/// Self-gates on [mobileFirstRunChecklistVisible], so the call site stays a
/// single stable line. Needs an `AbCarbonScope` above it.
class MobileFirstRunChecklist extends ConsumerWidget {
  const MobileFirstRunChecklist({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Before the steps are watched, not after: answering them is what costs the
    // account fetch this gate exists to keep out of the demo.
    if (!mobileFirstRunChecklistVisible(ref)) return const SizedBox.shrink();
    final steps = ref.watch(mobileFirstRunStepsProvider);
    _latchAndMaybeComplete(ref, steps);
    final t = CarbonTheme.of(context);
    final firstOpen = steps.firstWhereOrNull((s) => !s.done);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CarbonSpacing.spacing06),
        child: ConstrainedBox(
          // Keeps step lines readable on tablets; no-op on phone widths.
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CarbonIcon(
                CarbonIcons.laptop,
                size: CarbonSpacing.spacing07,
                color: t.colors.iconSecondary,
              ),
              const SizedBox(height: CarbonSpacing.spacing04),
              Row(
                children: [
                  // Balance the trailing dismiss button so the title stays
                  // visually centered under the icon.
                  SizedBox.square(dimension: t.minTarget),
                  Expanded(
                    child: Text(
                      // Not "No machines yet": a machine may exist
                      // mid-checklist (steps 2–3 still open).
                      'Connect a machine',
                      style: t.typography.heading.copyWith(
                        color: t.colors.textPrimary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  CarbonButton.iconOnly(
                    icon: const CarbonIcon(CarbonIcons.close),
                    semanticLabel: "Dismiss — won't show again",
                    onPressed: () =>
                        ref.read(firstRunProvider.notifier).dismissChecklist(),
                  ),
                ],
              ),
              const SizedBox(height: CarbonSpacing.spacing05),
              for (var i = 0; i < steps.length; i++) ...[
                if (i > 0) const SizedBox(height: CarbonSpacing.spacing03),
                _CarbonFirstRunStep(
                  step: steps[i],
                  isCursor: steps[i].id == firstOpen?.id,
                ),
              ],
              const SizedBox(height: CarbonSpacing.spacing05),
              Text(
                // Load-bearing: pull-to-refresh is what re-pulls the machine
                // inventory (step 1) and dials the picker-viewed machine so
                // its project advert lands (step 2).
                "Pull down to refresh once you've done a step.",
                style: t.typography.helper.copyWith(color: t.colors.textHelper),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: CarbonSpacing.spacing05),
              // Every step above needs a desktop the user may not be near. This
              // is the one thing they can do from the phone alone, so the app
              // is never a dead end while the checklist is open.
              CarbonButton(
                label: kDemoEntryLabel,
                kind: CarbonButtonKind.tertiary,
                onPressed: () => enterDemoMode(ref.container),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
