import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../providers/lead_done.dart';
import '../../providers/now_ticker.dart';
import '../../providers/sessions.dart';
import '../../services/sessions_service.dart' show SessionsState;
import '../../util/detached.dart';
import '../../util/external_url.dart';
import '../carbon_confirm.dart';
import 'lead_answer_section.dart';
import 'lead_changed_files.dart';
import 'lead_glyph.dart';
import 'lead_selectable.dart';

/// The state line that heads the page of a finished or closed task.
class LeadStatusHeading extends StatelessWidget {
  const LeadStatusHeading({super.key, required this.glyph, required this.text});

  final Widget glyph;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: CarbonSpacing.spacing01),
          // The text names the state already.
          child: ExcludeSemantics(child: glyph),
        ),
        const SizedBox(width: CarbonSpacing.spacing03),
        Expanded(
          child: Text(
            text,
            style: t.typography.heading.copyWith(color: t.colors.textPrimary),
          ),
        ),
      ],
    );
  }
}

/// The rule between what a task did and what can still be done with it.
class LeadPageRule extends StatelessWidget {
  const LeadPageRule({super.key});

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing05),
      child: SizedBox(
        height: CarbonBorders.hairline,
        width: double.infinity,
        child: ColoredBox(color: t.borderSubtle(CarbonLayer.of(context))),
      ),
    );
  }
}

/// A link to a task's pull request.
class LeadPrLink extends StatelessWidget {
  const LeadPrLink._(this._url, this._label);

  final String _url;
  final String _label;

  /// Null when [url] is not a web address: the text comes from an agent, and
  /// only a web page is safe to hand to the system.
  static LeadPrLink? forUrl(String? url, {String label = kLeadOpenPr}) {
    final uri = url == null ? null : Uri.tryParse(url);
    final web = uri != null && (uri.scheme == 'https' || uri.scheme == 'http');
    return web ? LeadPrLink._(url!, label) : null;
  }

  @override
  Widget build(BuildContext context) => CarbonLink(
    label: _label,
    onPressed: () => unawaited(openExternalUrl(context, _url)),
  );
}

/// A closed task as the done record keeps it. Its agent is gone, so all there
/// is to do here is open its pull request and remove a copy the close left.
class LeadDoneTaskBody extends ConsumerStatefulWidget {
  const LeadDoneTaskBody({
    super.key,
    required this.sessionId,
    required this.record,
    this.openFileId,
    this.fileRowFocus,
  });

  /// The Lead chat whose Tasks tab this is in.
  final String sessionId;
  final LeadDoneRecord record;

  /// The changed file whose diff covers the page.
  final String? openFileId;

  /// See [LeadChangedFiles.rowFocus].
  final FocusNode? fileRowFocus;

  @override
  ConsumerState<LeadDoneTaskBody> createState() => _LeadDoneTaskBodyState();
}

class _LeadDoneTaskBodyState extends ConsumerState<LeadDoneTaskBody> {
  /// Where focus lands when the button that had it goes with its copy.
  final FocusNode _after = FocusNode(skipTraversal: true);

  /// Only when focus was lost with the button: during a slow removal the user
  /// may have started typing somewhere else.
  Future<void> _focusAfter() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final now = FocusManager.instance.primaryFocus;
    if (now == null || now is FocusScopeNode) _after.requestFocus();
  }

  @override
  void dispose() {
    _after.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final now = ref.watch(nowMinuteProvider).value ?? DateTime.now();
    final body = t.typography.body.copyWith(color: t.colors.textPrimary);
    final quiet = t.typography.body.copyWith(color: t.colors.textSecondary);
    final r = widget.record;
    final copies = r.copiesKept > 0
        ? ref.watch(leadKeptCopiesProvider(r.id)).value
        : null;
    if (copies != null && copies.any((c) => c.inUse)) {
      // Closing the session is what frees the copy, and nothing else tells the
      // page. A reconnect briefly has no session list.
      ref.listen(freshSessionsStateProvider.select(_openSessions), (_, next) {
        if (next != null) ref.invalidate(leadKeptCopiesProvider(r.id));
      });
    }
    final changes = r.changes;
    final where = [
      if (r.changedNothing)
        Text(kLeadNoChanges, style: body)
      else if (r.branches.isNotEmpty)
        Text(leadDoneOnBranch(leadJoinAnd(r.branches)), style: body),
      if (r.mergedInto.isNotEmpty)
        Text(leadMergedInto(r.mergedInto), style: quiet),
      ?LeadPrLink.forUrl(r.pr),
    ];
    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          LeadStatusHeading(
            glyph: LeadClosedGlyph(cancelled: r.cancelled),
            text: leadDoneRecordStatus(r),
          ),
          const SizedBox(height: CarbonSpacing.spacing02),
          Text(
            leadDoneRecordWhen(r, leadDayAt(leadTime(r.closedAt), now)),
            style: quiet,
          ),
          if (r.answer) ...[
            const SizedBox(height: CarbonSpacing.spacing06),
            LeadResultSection(
              taskId: r.id,
              heading: r.noBranch ? kLeadAnswerHeading : kLeadResultHeading,
              hasReport: true,
              // The summary is the report in one line.
              summary: r.summary,
            ),
            LeadLeftOpen(taskId: r.id),
          ] else if (r.summary case final summary?
              when summary.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            LeadSelectable(child: Text(summary, style: body)),
          ],
          if (changes != null && changes.files > 0) ...[
            const SizedBox(height: CarbonSpacing.spacing06),
            LeadChangedFiles(
              sessionId: widget.sessionId,
              taskId: r.id,
              changes: changes,
              openFileId: widget.openFileId,
              rowFocus: widget.fileRowFocus,
            ),
          ],
          if (where.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              spacing: CarbonSpacing.spacing02,
              children: where,
            ),
          ],
          const LeadPageRule(),
          if (copies != null)
            for (final c in copies) ...[
              _KeptCopy(
                key: ValueKey(c.copyId),
                taskId: r.id,
                copy: c,
                several: copies.length > 1,
                onRemoved: _focusAfter,
              ),
              const SizedBox(height: CarbonSpacing.spacing05),
            ],
          Focus(
            key: const ValueKey('carry-on'),
            focusNode: _after,
            child: Text(
              copies != null && copies.isNotEmpty
                  ? leadDoneAsk(r)
                  : leadDoneCarryOn(r, copiesKept: copies?.length),
              style: quiet,
            ),
          ),
        ],
      ),
    );
  }
}

/// Compared by value, so a change to anything else in the list reads nothing.
String? _openSessions(SessionsState? s) => s?.sessions
    .where((e) => e.running || !e.archived)
    .map((e) => e.id)
    .join(' ');

/// How long an unanswered removal is watched. A copy with many files can take
/// minutes to delete, far longer than a request waits.
const Duration _kRemovalWatch = Duration(minutes: 2);
const Duration _kRemovalCheckEvery = Duration(seconds: 5);

/// One copy the close left on disk: why, where, and the way to remove it.
class _KeptCopy extends ConsumerStatefulWidget {
  const _KeptCopy({
    super.key,
    required this.taskId,
    required this.copy,
    required this.several,
    required this.onRemoved,
  });

  final String taskId;
  final LeadKeptCopy copy;
  final bool several;
  final Future<void> Function() onRemoved;

  @override
  ConsumerState<_KeptCopy> createState() => _KeptCopyState();
}

class _KeptCopyState extends ConsumerState<_KeptCopy> {
  bool _busy = false;

  Future<void> _remove() async {
    if (_busy) return;
    final c = widget.copy;
    final taskId = widget.taskId;
    final onRemoved = widget.onRemoved;
    final actions = LeadActions.of(context, ref);
    // The page can close while the dialog or the request is open, and what was
    // read has to be read again either way.
    final container = ref.container;
    final confirmed = await showCarbonConfirm(
      context,
      title: kLeadRemoveCopyTitle,
      body: leadRemoveCopyBody(c, several: widget.several),
      confirmLabel: kLeadRemoveCopy,
      cancelLabel: kLeadCancel,
      danger: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    final outcome = await actions.removeKeptCopy(
      taskId,
      c.copyId,
      seen: c.seen,
    );
    var removed = false;
    List<LeadKeptCopy>? left;
    switch (outcome) {
      case LeadOk(:final result):
        removed = true;
        left = LeadKeptCopies.fromJson(
          Map<String, dynamic>.from(result),
        )?.copies;
      case LeadUnreachable(sent: true):
        left = await _watchRemoval(actions, taskId, c.copyId);
        removed = left != null;
      case LeadUnreachable():
        if (mounted) setState(() => _busy = false);
        return;
      case LeadRefused():
        break;
    }
    final copies = leadKeptCopiesProvider(taskId);
    if (removed && container.exists(leadDoneLogProvider)) {
      final log = container.read(leadDoneLogProvider.notifier);
      detached(
        'LeadDonePage',
        'refresh the done log',
        () => log.copyRemoved(taskId, left: left?.length),
      );
    }
    // Any refusal too: a removal that was held can have deleted some files.
    if (container.exists(copies)) {
      // Held busy until the new facts are in, so the old `seen` is not sent
      // again. The listener keeps the read alive if the page closes under it.
      final hold = container.listen(copies, (_, _) {});
      try {
        await container.refresh(copies.future);
      } finally {
        hold.close();
      }
    }
    if (mounted) setState(() => _busy = false);
    if (removed) await onRemoved();
  }

  /// The copies left once [copyId] is gone, or null if it still is there when
  /// the watch ends. Read apart from the provider: a half-deleted folder would
  /// show as a changed one.
  Future<List<LeadKeptCopy>?> _watchRemoval(
    LeadActions actions,
    String taskId,
    String copyId,
  ) async {
    for (
      var waited = Duration.zero;
      mounted && waited < _kRemovalWatch;
      waited += _kRemovalCheckEvery
    ) {
      final found = await actions.keptCopies(taskId);
      if (found != null && !found.any((c) => c.copyId == copyId)) return found;
      await Future<void>.delayed(_kRemovalCheckEvery);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = widget.copy;
    final several = widget.several;
    final branch = c.branch;
    final why = leadKeptCopyWhy(c, one: !several);
    final data = t.typography.code.copyWith(color: t.colors.textSecondary);
    final name = several ? leadRemoveCopyOn(branch ?? c.path) : kLeadRemoveCopy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: CarbonSpacing.spacing02,
      children: [
        Text(
          c.inUse ? '$why $kLeadKeptCopyInUse' : why,
          style: t.typography.body.copyWith(color: t.colors.textPrimary),
        ),
        if (several && branch != null) Text(branch, style: data),
        LeadSelectable(child: Text(c.path, style: data)),
        if (c.removable)
          CarbonButton(
            label: kLeadRemoveCopy,
            semanticLabel: c.inUse ? '$name. $kLeadKeptCopyInUse' : name,
            kind: CarbonButtonKind.dangerTertiary,
            busy: _busy,
            onPressed: c.inUse
                ? null
                : () => detached('LeadDonePage', 'remove a copy', _remove),
          ),
      ],
    );
  }
}
