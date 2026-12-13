import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/services/app_settings_service.dart';

import '../helpers/prefs_test_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'first approval seen and raw transcript persist and default to false',
    () async {
      useInMemoryPrefs();
      final prefs = await openAppSettingsPrefs();
      expect(AppSettings.fromPrefs(prefs).leadFirstApprovalSeen, isFalse);
      expect(AppSettings.fromPrefs(prefs).showLeadRawTranscript, isFalse);

      final container = ProviderContainer(
        overrides: [
          appSettingsServiceProvider.overrideWith(
            () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
          ),
        ],
      );
      addTearDown(container.dispose);
      final service = container.read(appSettingsServiceProvider.notifier);

      await service.setLeadFirstApprovalSeen();
      await service.setShowLeadRawTranscript(true);

      expect(container.read(appSettingsServiceProvider).leadFirstApprovalSeen,
          isTrue);
      final reloaded = AppSettings.fromPrefs(prefs);
      expect(reloaded.leadFirstApprovalSeen, isTrue);
      expect(reloaded.showLeadRawTranscript, isTrue);

      await service.setShowLeadRawTranscript(false);
      expect(AppSettings.fromPrefs(prefs).showLeadRawTranscript, isFalse);
      expect(AppSettings.fromPrefs(prefs).leadFirstApprovalSeen, isTrue);
    },
  );

  test('showLeadSessions persists and resets', () async {
    useInMemoryPrefs();
    final prefs = await openAppSettingsPrefs();
    expect(AppSettings.fromPrefs(prefs).showLeadSessions, isFalse);
    final container = ProviderContainer(
      overrides: [
        appSettingsServiceProvider.overrideWith(
          () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
        ),
      ],
    );
    addTearDown(container.dispose);
    final service = container.read(appSettingsServiceProvider.notifier);

    await service.setShowLeadSessions(true);
    expect(container.read(showLeadSessionsProvider), isTrue);
    expect(AppSettings.fromPrefs(prefs).showLeadSessions, isTrue);

    await service.reset();
    expect(container.read(showLeadSessionsProvider), isFalse);
    expect(AppSettings.fromPrefs(prefs).showLeadSessions, isFalse);
  });
}
