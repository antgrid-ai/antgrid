import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/providers/ui_attention_providers.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// The pane after each surface write, as one live listener sees it.
  List<WorkbenchSurface> panesFor(List<WorkbenchSurface> surfaces) {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(paneSurfaceProvider, (_, _) {});
    return [
      for (final s in surfaces)
        (c..read(workbenchSurfaceProvider.notifier).set(s)).read(
          paneSurfaceProvider,
        ),
    ];
  }

  test('on desktop the pane keeps the surface settings opened over', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(
      panesFor(const [
        WorkbenchSurface.memory,
        WorkbenchSurface.appSettings,
        WorkbenchSurface.workspace,
        WorkbenchSurface.appSettings,
      ]),
      const [
        WorkbenchSurface.memory,
        WorkbenchSurface.memory,
        WorkbenchSurface.workspace,
        WorkbenchSurface.workspace,
      ],
    );
  });

  test('settings at launch keeps the default workspace behind it', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    expect(
      panesFor(const [WorkbenchSurface.appSettings]),
      const [WorkbenchSurface.workspace],
    );
  });

  test('on a phone the pane shows the settings page itself', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(
      panesFor(const [WorkbenchSurface.memory, WorkbenchSurface.appSettings]),
      const [WorkbenchSurface.memory, WorkbenchSurface.appSettings],
    );
  });
}
