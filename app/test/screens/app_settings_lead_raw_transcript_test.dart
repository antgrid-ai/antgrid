import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/providers/lead.dart';
import 'package:antgrid/screens/app_settings_screen.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/prefs_test_mock.dart';

Future<({AppSettingsService service, SharedPreferencesWithCache prefs})>
_buildService() async {
  useInMemoryPrefs();
  final prefs = await openAppSettingsPrefs();
  final seed = AppSettings.fromPrefs(prefs);
  return (service: AppSettingsService(prefs, seed), prefs: prefs);
}

Future<void> _pump(
  WidgetTester tester,
  AppSettingsService service,
  Map<String, bool> support,
) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appSettingsServiceProvider.overrideWith(() => service),
        machineLeadSupportProvider.overrideWithValue(support),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        home: const AppSettingsScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the raw transcript toggle shows only with Orchestrator support', (
    tester,
  ) async {
    final (:service, prefs: _) = await _buildService();
    await _pump(tester, service, const {'m1': false});
    expect(find.text(kLeadRawTranscriptTitle), findsNothing);

    await _pump(tester, service, const {'m1': false, 'm2': true});
    expect(find.text(kLeadRawTranscriptTitle), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('toggling it persists', (tester) async {
    final (:service, :prefs) = await _buildService();
    await _pump(tester, service, const {'m1': true});

    expect(AppSettings.fromPrefs(prefs).showLeadRawTranscript, isFalse);
    await tester.ensureVisible(find.text(kLeadRawTranscriptTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kLeadRawTranscriptTitle));
    await tester.pumpAndSettle();

    expect(AppSettings.fromPrefs(prefs).showLeadRawTranscript, isTrue);
    debugDefaultTargetPlatformOverride = null;
  });
}
