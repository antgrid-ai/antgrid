import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../lead/lead_strings.dart';
import '../models/lead_advert.dart';
import '../models/project_catalog.dart' show kLocalMachineKey;
import '../models/recent_session_row.dart';
import '../models/session_entry.dart';
import '../services/app_settings_service.dart' show showLeadSessionsProvider;
import 'lead.dart';
import 'lead_summary.dart';
import 'machine_directory.dart';
import 'project_index.dart';
import 'recent_sessions.dart';

/// The machine key of a recent row: [kLocalMachineKey] or the machine uuid.
String machineKeyOfRow(RecentSessionRow r) =>
    r.origin.isLocal ? kLocalMachineKey : (r.origin.machineUuid ?? '');

/// Whether a session row belongs in the session lists.
///
/// A project's current Lead row is opened from LEADS, never listed. A cold
/// project advertises nothing, so its Lead rows cannot be told apart from a
/// closed Lead's and all stay hidden; only a warm project can list the rows of
/// Leads that have since closed.
bool isListedSession({
  required SessionEntry session,
  required bool leadRowsHidden,
  required bool showLeadSessions,
  required String? currentLeadSessionId,
  required bool projectWarm,
}) {
  if (!leadRowsHidden) return true;
  if (session.leadHandedOver && !session.isLeadRow) return true;
  if (session.leadOwned) return showLeadSessions;
  if (session.isLeadRow) {
    if (!showLeadSessions) return false;
    if (session.id == currentLeadSessionId) return false;
    return projectWarm;
  }
  return true;
}

/// Whether lead-made rows from [machineId] are hidden. Only a machine known to
/// run without the Lead lists them: while its support is unknown (offline, or
/// reconnecting before its agents arrive) they stay hidden, so they do not
/// flash into every list each time a machine drops.
bool leadRowsHiddenOn(Map<String, bool> support, String machineId) =>
    support[machineId] ?? true;

/// [recentSessionsProvider] without lead-made workers and Lead rows. Every
/// session LIST and COUNT reads this; search, notification routing, first-run
/// and work-status read the unfiltered provider, which must keep every row.
final listedRecentSessionsProvider = Provider<List<RecentSessionRow>>((ref) {
  final rows = ref.watch(recentSessionsProvider);
  final support = ref.watch(machineLeadSupportProvider);
  bool leadMade(RecentSessionRow r) =>
      (r.session.isLeadRow ||
          (r.session.leadOwned && !r.session.leadHandedOver)) &&
      leadRowsHiddenOn(support, machineKeyOfRow(r));
  // Nothing to hide for most users, so the settings and summaries stay unread
  // and an ordinary list never rebuilds on them.
  if (!rows.any(leadMade)) return rows;
  final show = ref.watch(showLeadSessionsProvider);
  final summaries = ref.watch(leadSummaryProvider);

  // Reading the Lead state only for projects that have a Lead row keeps every
  // other project out of this provider's dependencies.
  final leadEntries = <String>{
    for (final r in rows)
      if (r.session.isLeadRow && leadRowsHiddenOn(support, machineKeyOfRow(r)))
        r.origin.registrationId,
  };
  final current = <String, String?>{};
  final warm = <String>{};
  for (final entryId in leadEntries) {
    final summary = summaries[entryId];
    final state = ref.watch(
      leadStateProvider(entryId).select(
        (s) => (warm: s.value != null, sessionId: s.value?.lead?.sessionId),
      ),
    );
    current[entryId] = summary?.sessionId ?? state.sessionId;
    if (summary != null || state.warm) warm.add(entryId);
  }

  final listed = <RecentSessionRow>[
    for (final r in rows)
      if (isListedSession(
        session: r.session,
        leadRowsHidden: leadRowsHiddenOn(support, machineKeyOfRow(r)),
        showLeadSessions: show,
        currentLeadSessionId: current[r.origin.registrationId],
        projectWarm: warm.contains(r.origin.registrationId),
      ))
        r,
  ];
  return listed.length == rows.length ? rows : listed;
});

/// Per entry id: whether that project's machine supports the Lead.
final leadSupportedForEntryProvider = Provider.family<bool, String>((
  ref,
  entryId,
) {
  final support = ref.watch(machineLeadSupportProvider);
  for (final g in ref.watch(projectGroupsProvider)) {
    for (final m in g.members) {
      if (m.entryId == entryId) return leadSupportedOn(support, m.machineId);
    }
  }
  return false;
});

typedef SessionLeadTagKey = ({String entryId, SessionEntry session});

/// "· for {task}" for a listed session that works for a Lead task; null
/// otherwise.
///
/// Auto-disposed because every new version of a session is a new key.
final sessionLeadTagProvider = Provider.autoDispose
    .family<String?, SessionLeadTagKey>((ref, k) {
  final taskId = k.session.leadTaskId;
  if (taskId == null) return null;
  if (!ref.watch(leadSupportedForEntryProvider(k.entryId))) return null;
  final title = ref
      .watch(leadTaskProvider((entryId: k.entryId, taskId: taskId)))
      ?.title;
  return title == null ? kLeadForTaskUnknown : leadForTask(title);
});

/// One LEADS row: one machine's Lead of one project, never merged across
/// machines.
@immutable
class LeadSidebarRow {
  const LeadSidebarRow({
    required this.entryId,
    required this.view,
    required this.projectName,
    required this.summary,
    this.machineLabel,
  });

  /// The member entry id; also the row key.
  final String entryId;
  final ProjectView view;
  final String projectName;

  /// Set only when the same project has Lead rows on more than one machine.
  final String? machineLabel;
  final LeadAdvertSummary summary;
}

/// A Lead runs in one folder, while a group merges every copy of the same
/// remote; naming the row after the group hid which copy the Lead runs in.
String leadProjectName(ProjectView view, ProjectMember member) =>
    leadMemberName(view.group.name, member);

/// [leadProjectName] for a surface that holds only the entry id and the
/// groups; null when no group holds the entry.
String? leadProjectNameForEntry(List<ProjectGroup> groups, String entryId) {
  for (final g in groups) {
    for (final m in g.members) {
      if (m.entryId == entryId) return leadMemberName(g.name, m);
    }
  }
  return null;
}

/// The one naming rule every Lead surface shares, so a header and a sidebar
/// row can never name the same Lead differently.
String leadMemberName(String groupName, ProjectMember member) =>
    member.name.isEmpty ? groupName : member.name;

/// Warm Leads in scope, one row per machine and project. Rows that need the
/// user come first, then those with open or drafted work, then those with only
/// tasks to review, then by name.
final leadRowsProvider = Provider<List<LeadSidebarRow>>((ref) {
  final support = ref.watch(machineLeadSupportProvider);
  final summaries = ref.watch(leadSummaryProvider);
  final machineNames = {
    for (final m in ref.watch(machineDirectoryProvider)) m.id: m.name,
  };

  final rows = <LeadSidebarRow>[];
  for (final view in ref.watch(inScopeProjectViewsProvider)) {
    final hits = [
      for (final m in view.members)
        if (leadSupportedOn(support, m.machineId))
          if (summaries[m.entryId] case final s?)
            if (s.open || s.tasks > 0 || s.drafts > 0 || s.answered > 0)
              (member: m, summary: s),
    ];
    for (final h in hits) {
      rows.add(
        LeadSidebarRow(
          entryId: h.member.entryId,
          view: view,
          projectName: leadProjectName(view, h.member),
          summary: h.summary,
          machineLabel: hits.length > 1
              ? (machineNames[h.member.machineId] ?? h.member.machineId)
              : null,
        ),
      );
    }
  }

  int rank(LeadSidebarRow r) => r.summary.needsYou > 0
      ? 0
      : r.summary.finished
      ? 2
      : 1;
  rows.sort((a, b) {
    final byRank = rank(a).compareTo(rank(b));
    if (byRank != 0) return byRank;
    final byName = a.projectName.toLowerCase().compareTo(
      b.projectName.toLowerCase(),
    );
    if (byName != 0) return byName;
    return (a.machineLabel ?? '').compareTo(b.machineLabel ?? '');
  });
  return List.unmodifiable(rows);
});

/// A NEEDS YOU row that comes from a Lead's advert.
@immutable
class LeadNeedsYouRow {
  const LeadNeedsYouRow({
    required this.entryId,
    required this.projectName,
    required this.taskId,
    required this.title,
    required this.question,
    required this.since,
  });

  final String entryId;
  final String projectName;
  final String? taskId;
  final String title;
  final String question;
  final int since;
}

/// Lead items waiting on the user, in scope and on Lead-capable machines,
/// newest first.
final leadNeedsYouProvider = Provider<List<LeadNeedsYouRow>>((ref) {
  final support = ref.watch(machineLeadSupportProvider);
  final summaries = ref.watch(leadSummaryProvider);
  final out = <LeadNeedsYouRow>[];
  for (final view in ref.watch(inScopeProjectViewsProvider)) {
    for (final m in view.members) {
      if (!leadSupportedOn(support, m.machineId)) continue;
      final summary = summaries[m.entryId];
      if (summary == null) continue;
      for (final i in summary.needsYouItems) {
        out.add(
          LeadNeedsYouRow(
            entryId: m.entryId,
            projectName: leadProjectName(view, m),
            taskId: i.taskId,
            title: i.title,
            question: i.question,
            since: i.since,
          ),
        );
      }
    }
  }
  out.sort((a, b) => b.since.compareTo(a.since));
  return List.unmodifiable(out);
});
