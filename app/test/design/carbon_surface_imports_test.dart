// Migrated Carbon surfaces draw only from carbon_flutter plus AbCarbonScope and
// AbAgentMark. A stray Ab import compiles and renders, so nothing but a source
// scan notices the surface drifting back.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _migrated = <String>[
  'lib/dialogs/remote_upgrade_dialog.dart',
  'lib/navigation/nav_console.dart',
  'lib/widgets/terminal_elapsed.dart',
  'lib/widgets/preview_draw_overlay.dart',
  'lib/widgets/markup/markup_marks.dart',
  'lib/widgets/markup/markup_toolbar.dart',
  'lib/widgets/markup/image_markup_editor.dart',
  'lib/widgets/markup/crop_frame.dart',
  'lib/widgets/terminal_pending_image_card.dart',
  'lib/widgets/markup/markup_surface.dart',
  'lib/widgets/workspace_tab_bar.dart',
  'lib/widgets/agent_transcript_view.dart',
  'lib/window/window_capabilities.dart',
  'lib/widgets/session_approval_badge.dart',
  'lib/widgets/terminal_hydration_strip.dart',
  'lib/widgets/brand_mark.dart',
  'lib/widgets/window_title_bar.dart',
  'lib/widgets/auth_splash.dart',
  'lib/widgets/carbon_inline_confirm.dart',
  'lib/widgets/carbon_selection_menu.dart',
  'lib/widgets/transcript/selection/transcript_selection_menu.dart',
  'lib/widgets/diff_viewer.dart',
  'lib/widgets/markdown_preview.dart',
  'lib/widgets/memory/memory_detail_pane.dart',
  'lib/widgets/pdf_viewer.dart',
  'lib/widgets/command_output_overlay.dart',
  'lib/widgets/settings/legal_notices_sheet.dart',
  'lib/widgets/workspace_panel.dart',
  'lib/widgets/resizable_pane.dart',
  'lib/widgets/drawer/drawer_metrics.dart',
  'lib/screens/new_session_screen.dart',
  'lib/screens/workspace_shell.dart',
  'lib/widgets/terminal_list_view.dart',
  'lib/widgets/terminal_history_view.dart',
  'lib/widgets/terminal_view_wrapper.dart',
  'lib/widgets/machine_scope_menu.dart',
  'lib/widgets/manage_machines_dialog.dart',
  'lib/widgets/sidebar/sidebar_section_header.dart',
  'lib/widgets/sidebar/sidebar_needs_you.dart',
  'lib/widgets/sidebar/sidebar_sessions.dart',
  'lib/widgets/sidebar/sidebar_group_by_menu.dart',
  'lib/widgets/sidebar/project_group_row.dart',
  'lib/widgets/needs_you_card.dart',
  'lib/widgets/new_session/attachment_chips.dart',
  'lib/widgets/new_session/composer_drop_zone.dart',
  'lib/widgets/dashed_rule.dart',
  'lib/widgets/picker_popup.dart',
  'lib/widgets/new_session/launch_pad_header.dart',
  'lib/widgets/new_session/where_line_picker.dart',
  'lib/widgets/machine_scope_sheet.dart',
  'lib/widgets/carbon_bottom_sheet.dart',
  'lib/widgets/mobile_home.dart',
  'lib/widgets/git_panel.dart',
  'lib/widgets/git_change_list.dart',
  'lib/lead/lead_ui_api.dart',
  'lib/lead/lead_strings.dart',
  'lib/lead/custom_instructions.dart',
  'lib/lead/lead_report_view.dart',
  'lib/lead/lead_time.dart',
  'lib/lead/lead_transcript_overlay.dart',
  'lib/lead/lead_open_task.dart',
  'lib/widgets/lead/lead_glyph.dart',
  'lib/widgets/lead/custom_instructions_editor.dart',
  'lib/widgets/lead/lead_selectable.dart',
  'lib/widgets/lead/lead_session_menu.dart',
  'lib/widgets/lead/lead_hand_over_status.dart',
  'lib/widgets/lead/lead_answer_section.dart',
  'lib/widgets/lead/lead_done_page.dart',
  'lib/widgets/lead/lead_done_rows.dart',
  'lib/widgets/lead/lead_mark_done_dialog.dart',
  'lib/widgets/lead/lead_tasks_body.dart',
  'lib/widgets/lead/lead_task_card_row.dart',
  'lib/widgets/lead/lead_confirm_card.dart',
  'lib/widgets/lead/lead_chat_rows.dart',
  'lib/widgets/lead/lead_approval_card.dart',
  'lib/widgets/lead/lead_ask_choices.dart',
  'lib/widgets/lead/lead_needs_you_card.dart',
  'lib/widgets/lead/lead_task_panel.dart',
  'lib/widgets/lead/lead_task_review.dart',
  'lib/widgets/lead/lead_changed_files.dart',
  'lib/widgets/lead/lead_diff_page.dart',
  'lib/widgets/lead/lead_task_ledger.dart',
  'lib/widgets/lead/lead_composer_target.dart',
  'lib/widgets/lead/lead_transcript_rows.dart',
  'lib/widgets/lead/lead_start_button.dart',
  'lib/widgets/lead/lead_composer_hook.dart',
  'lib/widgets/lead/lead_tasks_tab_view.dart',
  'lib/widgets/lead/lead_todo_rows.dart',
  'lib/widgets/transcript/composer_override.dart',
  'lib/widgets/sidebar/sidebar_leads.dart',
  'lib/widgets/lead/lead_close_dialog.dart',
  'lib/widgets/lead/lead_pause_menu.dart',
  'lib/widgets/lead/lead_step_in_bar.dart',
  'lib/screens/leads_screen.dart',
  'lib/widgets/lead/lead_ready_card.dart',
  'lib/widgets/lead/lead_status_bar.dart',
  'lib/lead/lead_status_bar_strings.dart',
  'lib/lead/lead_stepper_strings.dart',
];

// Design files a migrated surface may still import, by file. The terminal grid
// keeps JetBrains Mono and the opt-in preset palette; the pulse is
// palette-free motion.
const _allowed = <String, Set<String>>{
  'lib/screens/workspace_shell.dart': {'widgets/pulsing_opacity.dart'},
  'lib/widgets/terminal_list_view.dart': {'ansi_palette.dart'},
  'lib/widgets/terminal_history_view.dart': {
    'ansi_palette.dart',
    'ab_tokens.dart',
  },
  'lib/widgets/terminal_view_wrapper.dart': {'ansi_palette.dart', 'ab_tokens.dart'},
};

// Anything under design/ except the Carbon bridge and its theme choices, the
// agent mark and the Carbon toast host, so a new Ab design file is caught
// without listing it.
final _forbidden = RegExp(
  r'''import\s+['"][^'"]*design/(?!(ab_carbon|ab_carbon_theme|app_toast|widgets/ab_agent_mark)\.dart['"])[^'"]+['"]''',
);

void main() {
  for (final path in _migrated) {
    test('$path imports no Ab design file', () {
      final file = File(path);
      expect(file.existsSync(), isTrue, reason: '$path is missing');
      final allowed = _allowed[path] ?? const <String>{};
      final hits = _forbidden
          .allMatches(file.readAsStringSync())
          .map((m) => m.group(0)!)
          .where((hit) => !allowed.any((a) => hit.contains('design/$a')))
          .toList();
      expect(
        hits,
        isEmpty,
        reason: '$path is a Carbon surface but has: ${hits.join('; ')}',
      );
    });
  }
}
