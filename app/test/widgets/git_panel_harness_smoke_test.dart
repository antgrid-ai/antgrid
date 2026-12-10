import 'package:flutter_test/flutter_test.dart';

import '../helpers/git_panel_harness.dart';

void main() {
  testWidgets('the harness mounts the panel and shows the branch', (
    tester,
  ) async {
    final h = await pumpGitPanel(
      tester,
      sync: {
        'branch': 'main',
        'remote': 'origin',
        'remoteBranch': 'main',
        'ahead': 0,
        'behind': 0,
        'hasUpstream': true,
        'hasRemote': true,
      },
      commits: [logEntry(sha: 'a' * 40, subject: 'init', age: Duration.zero)],
    );
    expect(find.text('main'), findsOneWidget);
    expect(h.sent('git:sync-status'), isNotNull);
  });
}
