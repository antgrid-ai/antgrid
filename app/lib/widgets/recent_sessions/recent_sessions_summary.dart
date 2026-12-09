import '../../services/control_plane_client.dart';

String workStatusLabel(AgentWorkStatus s) => switch (s) {
  // "Needs you", not "Needs attention": it matches the Handler pill's wording for the same idea.
  AgentWorkStatus.attention => 'Needs you',
  AgentWorkStatus.error => 'Error',
  AgentWorkStatus.working => 'Working',
  AgentWorkStatus.unread => 'Unread',
  AgentWorkStatus.done => 'Done',
};

/// How a Recent row names its origin: which axis the list around it is grouped
/// by decides which half of the origin the row leaves out.
enum RecentGroupBy { machine, project, status }
