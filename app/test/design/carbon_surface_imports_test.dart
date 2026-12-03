// Migrated Carbon surfaces draw only from carbon_flutter plus AbCarbonScope and
// AbAgentMark. A stray Ab import compiles and renders, so nothing but a source
// scan notices the surface drifting back.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _migrated = <String>[
  'lib/widgets/terminal_elapsed.dart',
  'lib/widgets/preview_draw_overlay.dart',
  'lib/widgets/workspace_tab_bar.dart',
  'lib/widgets/handler/handler_layout.dart',
  'lib/widgets/agent_transcript_view.dart',
  'lib/window/window_capabilities.dart',
  'lib/widgets/session_approval_badge.dart',
  'lib/widgets/terminal_hydration_strip.dart',
  'lib/widgets/brand_mark.dart',
  'lib/widgets/window_title_bar.dart',
  'lib/widgets/auth_splash.dart',
  'lib/widgets/carbon_selection_menu.dart',
  'lib/widgets/transcript/selection/transcript_selection_menu.dart',
  'lib/widgets/diff_viewer.dart',
  'lib/widgets/markdown_preview.dart',
  'lib/widgets/memory/memory_detail_pane.dart',
  'lib/widgets/pdf_viewer.dart',
  'lib/widgets/command_output_overlay.dart',
];

// Anything under design/ except the Carbon bridge, the agent mark and the
// Carbon toast host, so a new Ab design file is caught without listing it.
final _forbidden = RegExp(
  r'''import\s+['"][^'"]*design/(?!(ab_carbon|app_toast|widgets/ab_agent_mark)\.dart['"])[^'"]+['"]''',
);

void main() {
  for (final path in _migrated) {
    test('$path imports no Ab design file', () {
      final file = File(path);
      expect(file.existsSync(), isTrue, reason: '$path is missing');
      final hits = _forbidden
          .allMatches(file.readAsStringSync())
          .map((m) => m.group(0))
          .toList();
      expect(
        hits,
        isEmpty,
        reason: '$path is a Carbon surface but has: ${hits.join('; ')}',
      );
    });
  }
}
