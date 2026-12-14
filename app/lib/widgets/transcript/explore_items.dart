import '../../models/agent_event.dart';

// Kept free of Flutter imports so transcript_rows.dart, which derives rows
// without widgets, can group items.

/// Actions that group into an "Explored" row. Mirrors EXPLORE_ACTIONS in
/// packages/antgrid-agents/src/structured/tool-display.ts by hand; keep in
/// lockstep.
const Set<String> kExploreActions = {'read', 'list', 'search'};

/// Whether [i] may join an exploration group. Keys off `display.action`, never
/// `toolKind`; errored and cancelled calls stand alone.
bool isExploreItem(AgentItem i) {
  if (i.kind != 'tool_call') return false;
  final action = i.display?.action;
  if (action == null || !kExploreActions.contains(action)) return false;
  if (i.error != null) return false;
  return i.status != 'error' && i.status != 'cancelled';
}

/// Collapsed header for an exploration group: "Explored 3 files, 1 search".
/// Files are counted distinct by target, plus the extra targets a single call
/// reports in `display.more`; [live] switches to "Exploring".
String exploreGroupTitle(List<AgentItem> items, {required bool live}) {
  final files = <String>{};
  var extraFiles = 0;
  var searches = 0;
  var dirs = 0;
  for (final i in items) {
    final more = i.display?.more ?? 0;
    switch (i.display?.action) {
      case 'read':
        files.add(i.display?.target ?? i.itemId);
        extraFiles += more;
      case 'search':
        searches += 1 + more;
      case 'list':
        dirs += 1 + more;
    }
  }
  final fileCount = files.length + extraFiles;
  final parts = <String>[
    if (fileCount > 0) '$fileCount ${fileCount == 1 ? 'file' : 'files'}',
    if (searches > 0) '$searches ${searches == 1 ? 'search' : 'searches'}',
    if (dirs > 0) '$dirs ${dirs == 1 ? 'directory' : 'directories'}',
  ];
  return '${live ? 'Exploring' : 'Explored'} ${parts.join(', ')}'.trimRight();
}
