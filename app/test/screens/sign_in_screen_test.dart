import 'dart:async';
import 'dart:convert';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show OffsetLayer, RenderParagraph;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart' show SvgPicture;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart'
    show AppleLogoPainter;

import 'package:antgrid/demo/demo_identity.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/screens/sign_in_screen.dart';
import 'package:antgrid/services/auth_service.dart';
import 'package:antgrid/storage/last_auth_method_store.dart';

/// Secure storage whose pending-ticket read is held open until the test
/// releases it, so a restore can be raced against user input the way a slow
/// keychain read is on a cold Android start.
class _GatedStorage implements AuthStorage {
  _GatedStorage(this._pending);
  String? _pending;
  final gate = Completer<void>();

  @override
  Future<String?> readPendingSignIn() async {
    await gate.future;
    return _pending;
  }

  @override
  Future<void> writePendingSignIn(String v) async => _pending = v;
  @override
  Future<void> clearPendingSignIn() async => _pending = null;

  /// What a relaunch would restore. The only place a write racing a discard is
  /// visible, since neither shows on screen.
  String? get pending => _pending;

  @override
  Future<String?> readCookie() async => null;
  @override
  Future<void> writeCookie(String v) async {}
  @override
  Future<void> clearCookie() async {}
}

/// In-memory hint store. Faked rather than driven through prefs because the
/// hint is the ONLY input to the screen's step routing, so a test needs to read
/// back exactly what a commit wrote — and the enumeration-safety rule these
/// tests exist to pin ("no server lookup") is only visible when the hint is the
/// one thing that varies.
class _FakeAuthMethodStore extends LastAuthMethodStore {
  _FakeAuthMethodStore([Map<String, AuthMethod>? seed])
    : memory = <String, AuthMethod>{...?seed};

  final Map<String, AuthMethod> memory;

  @override
  Future<AuthMethod?> recall(String email) async => memory[_key(email)];

  @override
  Future<void> remember(String email, AuthMethod method) async {
    memory[_key(email)] = method;
  }

  /// Mirrors the real store's normalization so a differently-cased address
  /// recalls what it recorded.
  static String _key(String email) => email.trim().toLowerCase();
}

String _ticket({required String email}) => jsonEncode({
  'id': 'row-123',
  'bindCookie': 'row-123.tok',
  'email': email,
  'startedAt': DateTime.now().toUtc().toIso8601String(),
});

const _startPath = '/api/auth/sign-in/cross-device/start';
const _statusPath = '/api/auth/sign-in/cross-device/status';

/// A server that starts links and parks every poll on pending. The bind cookie
/// has to come back on the `Set-Cookie` header or [AuthService.startMagicLink]
/// rejects the response.
Future<http.Response> _magicLinkServer(http.Request req) async {
  if (req.url.path == _startPath) {
    // One reading: the screen counts the cooldown as retryAt - serverTime in
    // whole seconds, rounded up, so a microsecond between two reads makes it
    // 46 and a tap at 45 finds no Resend button.
    final now = DateTime.now().toUtc();
    return http.Response(
      jsonEncode({
        'id': 'row-1',
        'journeyId': 'journey-1',
        'serverTime': now.toIso8601String(),
        'expiresAt': now.add(kMagicLinkWindow).toIso8601String(),
        'retryAt': now.add(const Duration(seconds: 45)).toIso8601String(),
      }),
      200,
      headers: {
        'set-cookie': 'antgrid.cross_device_token.row-1=bind-1; Path=/',
      },
    );
  }
  return http.Response(jsonEncode({'status': 'pending'}), 200);
}

AuthService _authFor(
  AuthStorage storage, {
  Future<http.Response> Function(http.Request)? respond,
  List<String>? paths,
  Future<bool> Function(Uri url)? launchUrl,
  AppleCredentialRequest? requestAppleCredential,
  InAppWebAuth? authenticateInApp,
}) => AuthService(
  licenseApiUrl: 'https://lic.test',
  storage: storage,
  httpClient: MockClient((req) async {
    if (req.url.path == '/api/auth/sign-in/native/start') {
      return http.Response(
        jsonEncode({
          'id': 'oauth-1',
          'serverTime': DateTime.now().toUtc().toIso8601String(),
          'expiresAt': DateTime.now()
              .toUtc()
              .add(kMagicLinkWindow)
              .toIso8601String(),
          'url':
              'https://lic.test/oauth/start?provider=${jsonDecode(req.body)['provider']}&flow=oauth-1&launch=launch',
        }),
        200,
      );
    }
    paths?.add(req.url.path);
    // Any poll a restore kicks off parks on pending — those tests are about
    // what the screen does with the ticket, not the round-trip.
    return (respond ?? _magicLinkServer)(req);
  }),
  // The default launcher is the REAL url_launcher Dart plugin on desktop
  // `flutter test`, which would open an actual browser on the test machine.
  // Refusing doubles as the only signal that OAuth (and not the link) is what
  // a tap reached for; pass a launcher that opens to exercise the other side.
  launchUrl: launchUrl ?? (_) async => false,
  // The real sheet is a platform channel no widget test answers; a dismissed
  // sheet is the inert default.
  requestAppleCredential: requestAppleCredential ?? (_) async => null,
  // iOS's in-app OAuth sheet is a platform channel too; closed by default.
  authenticateInApp: authenticateInApp ?? (_, _) async => null,
);

/// Carbon draws the password field itself, so it is told apart from the
/// address field by its variant rather than by a widget type of its own.
final _passwordField = find.byWidgetPredicate(
  (w) => w is CarbonTextInput && w.variant == CarbonTextInputVariant.password,
  description: 'password CarbonTextInput',
);

Widget _wrap(AuthStorage storage) => _wrapService(_authFor(storage));

Widget _wrapService(
  AuthService auth, {
  LastAuthMethodStore? store,
  Brightness brightness = Brightness.dark,
}) {
  return ProviderScope(
    overrides: [
      authServiceProvider.overrideWithValue(auth),
      lastAuthMethodStoreProvider.overrideWithValue(
        store ?? _FakeAuthMethodStore(),
      ),
    ],
    child: MaterialApp(
      theme: brightness == Brightness.dark
          ? ThemeData.dark()
          : ThemeData.light(),
      home: const SignInScreen(),
    ),
  );
}

/// A browser launcher that records each URL it is handed, and answers [opens].
Future<bool> Function(Uri url) _recordLaunches(
  List<Uri> into, {
  bool opens = true,
}) => (url) async {
  into.add(url);
  return opens;
};

/// Mounts the screen on step 1 with no pending ticket, and returns the paths
/// every request hits — so a test can assert what the screen asked the server
/// for as well as what it rendered. Pass [storage] to keep a handle on the
/// ticket store, which is the only way to see what a later launch would restore.
Future<List<String>> _pumpScreen(
  WidgetTester tester, {
  Future<http.Response> Function(http.Request)? respond,
  LastAuthMethodStore? store,
  _GatedStorage? storage,
  Future<bool> Function(Uri url)? launchUrl,
  AppleCredentialRequest? requestAppleCredential,
  InAppWebAuth? authenticateInApp,
  Brightness brightness = Brightness.dark,
}) async {
  final paths = <String>[];
  final tickets = storage ?? (_GatedStorage(null)..gate.complete());
  await tester.pumpWidget(
    _wrapService(
      _authFor(
        tickets,
        respond: respond,
        paths: paths,
        launchUrl: launchUrl,
        requestAppleCredential: requestAppleCredential,
        authenticateInApp: authenticateInApp,
      ),
      store: store,
      brightness: brightness,
    ),
  );
  // Let the (empty) restore resolve so it cannot land mid-test.
  await tester.pump();
  return paths;
}

/// Registers the real IBM Plex Sans. The test font gives every glyph the same
/// advance, which would send the method row down its stacked fallback at any
/// width and hide the one-row branches.
Future<void> _loadPlex(WidgetTester tester) => tester.runAsync(() async {
  final loader = FontLoader(
    'packages/${CarbonTypography.package}/${CarbonTypography.sansFamily}',
  );
  for (final file in ['IBMPlexSans-Regular.ttf', 'IBMPlexSans-SemiBold.ttf']) {
    loader.addFont(
      rootBundle.load('packages/${CarbonTypography.package}/assets/fonts/$file'),
    );
  }
  await loader.load();
});

/// True when [label] laid out on a single line.
bool _singleLine(WidgetTester tester, String label) {
  final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: label.length),
  );
  return boxes.map((b) => b.top.round()).toSet().length == 1;
}

/// Types [email] into step 1 and commits it. Deliberately NOT `pumpAndSettle`:
/// Continue can land on the pending screen, whose poll timer is periodic and
/// would never settle. One pump arms the submit, one resolves the hint recall,
/// one resolves whatever that routed to.
Future<void> _continueWith(WidgetTester tester, String email) async {
  await tester.enterText(find.byType(TextField), email);
  await tester.pump();
  await tester.tap(find.text('Continue'));
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

/// Drives the screen to step 2 through a remembered `password` hint and fills
/// the password field. Step 1's "Password" method cell is the other way
/// in; it has its own tests.
Future<List<String>> _openPasswordStep(
  WidgetTester tester, {
  required _FakeAuthMethodStore store,
  Future<http.Response> Function(http.Request)? respond,
  String email = 'user@example.com',
  String password = 'a-very-long-password',
}) async {
  final paths = await _pumpScreen(tester, respond: respond, store: store);
  await _continueWith(tester, email);
  if (password.isNotEmpty) {
    await tester.enterText(find.byType(TextField), password);
    await tester.pump();
  }
  return paths;
}

void main() {
  testWidgets(
    'keyboard and large text remain scrollable with explicit button semantics',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetViewInsets();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      final semantics = tester.ensureSemantics();
      await _pumpScreen(tester);
      await tester.enterText(find.byType(TextField), 'owner@example.com');
      await tester.pump();
      final continueButton = find.text('Continue');
      await tester.ensureVisible(continueButton);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.getSemantics(continueButton),
        matchesSemantics(
          isButton: true,
          hasTapAction: true,
          hasFocusAction: true,
          hasEnabledState: true,
          isEnabled: true,
          label: 'Continue',
          isFocusable: true,
        ),
      );
      semantics.dispose();
    },
  );
  testWidgets('a restored ticket does not clobber an email being typed', (
    tester,
  ) async {
    final storage = _GatedStorage(_ticket(email: 'old@example.com'));
    await tester.pumpWidget(_wrap(storage));

    // The keychain read is still in flight; the user starts over by hand.
    await tester.enterText(find.byType(TextField), 'new@example.com');
    await tester.pump();

    storage.gate.complete();
    await tester.pump();
    await tester.pump();

    expect(
      find.text('new@example.com'),
      findsOneWidget,
      reason: 'typed email survives a late restore',
    );
    expect(
      find.text('Check your email'),
      findsNothing,
      reason: 'the screen stays on the form the user is filling in',
    );
  });

  testWidgets('a restored ticket resumes an untouched sign-in screen', (
    tester,
  ) async {
    final storage = _GatedStorage(_ticket(email: 'old@example.com'));
    await tester.pumpWidget(_wrap(storage));

    storage.gate.complete();
    await tester.pump();
    await tester.pump();

    expect(find.text('Check your email'), findsOneWidget);
    expect(find.textContaining('old@example.com'), findsOneWidget);
  });

  testWidgets('a failed browser launch surfaces on the form', (tester) async {
    // The injected launcher reports the browser never opened. Previously the
    // resulting throw vanished into an unawaited callback and the screen never
    // changed.
    final storage = _GatedStorage(null)..gate.complete();
    await tester.pumpWidget(_wrap(storage));

    await tester.tap(find.text('GitHub'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Could not open the browser'), findsOneWidget);
  });

  testWidgets('an unsolicited OAuth error bounce is ignored', (tester) async {
    final storage = _GatedStorage(null)..gate.complete();
    final auth = _authFor(storage);
    await tester.pumpWidget(_wrapService(auth));

    // The web handoff bounces failures back as ?error= — the screen learns of
    // them only through the service's failure stream.
    await auth.handleDeepLink(
      Uri.parse('antgrid://auth/callback?flow=oauth-1&error=no_session'),
    );
    await tester.pump();

    expect(find.text("Sign-in didn't complete. Try again."), findsNothing);
  });

  group('step one', () {
    testWidgets('asks for an address and nothing else', (tester) async {
      final paths = await _pumpScreen(tester);

      expect(find.byType(CarbonTextInput), findsOneWidget);
      expect(
        _passwordField,
        findsNothing,
        reason:
            'offering a password here would ask the user a question about '
            'their own account that only this device can answer',
      );
      expect(find.text('Continue'), findsOneWidget);
      expect(
        paths,
        isEmpty,
        reason: 'no address is handed to the server before the user commits',
      );
    });

    testWidgets('every method is offered without asking the server', (
      tester,
    ) async {
      final paths = await _pumpScreen(tester);

      // The cells name their own method and ignore the hint, so all three are
      // unconditional. Visibility that tracked the hint would flicker as the
      // address is typed and would leak which addresses this device remembers.
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text('Google'), findsOneWidget);
      expect(find.text('Password'), findsOneWidget);
      expect(paths, isEmpty);
    });

    testWidgets('the offline demo is offered with its caveat attached', (
      tester,
    ) async {
      await _pumpScreen(tester);

      // Ungated on purpose: on mobile this screen is the whole app until an
      // account exists, so for an App Store reviewer — or a tester whose
      // desktop is somewhere else — this is the only affordance here that
      // leads anywhere at all.
      expect(find.text(kDemoEntryLabel), findsOneWidget);
      expect(
        find.text('No account needed. Explore the app on a built-in project.'),
        findsOneWidget,
        reason:
            'the caption rides with the offer, not as an orphan line below '
            'a button that has already been read',
      );
    });

    testWidgets('with nothing remembered, Continue sends a magic link', (
      tester,
    ) async {
      final paths = await _pumpScreen(tester);

      await _continueWith(tester, 'user@example.com');

      expect(paths, contains(_startPath));
      expect(find.text('Check your email'), findsOneWidget);
      expect(find.textContaining('user@example.com'), findsOneWidget);
    });

    testWidgets('with a password remembered, Continue goes to step two', (
      tester,
    ) async {
      final paths = await _pumpScreen(
        tester,
        store: _FakeAuthMethodStore({'user@example.com': AuthMethod.password}),
      );

      // Cased differently from the stored hint: the store normalizes, so this
      // must still route.
      await _continueWith(tester, 'User@Example.com');

      expect(find.text('Enter your password'), findsOneWidget);
      expect(_passwordField, findsOneWidget);
      expect(
        paths,
        isEmpty,
        reason:
            'the step is chosen from the device hint alone — asking the '
            'server would hand out an enumeration oracle',
      );
    });

    testWidgets('with a provider remembered, Continue starts that provider', (
      tester,
    ) async {
      final paths = await _pumpScreen(
        tester,
        store: _FakeAuthMethodStore({'user@example.com': AuthMethod.github}),
      );

      await _continueWith(tester, 'user@example.com');

      // The injected launcher refuses to open, which is how we can tell OAuth
      // (and not the link) is what Continue reached for.
      expect(find.text('Could not open the browser'), findsOneWidget);
      expect(paths, isEmpty);
    });

    testWidgets('on iOS GitHub signs in without leaving the app', (
      tester,
    ) async {
      final launched = <Uri>[];
      final sheets = <Uri>[];
      final store = _FakeAuthMethodStore();
      final paths = await _pumpScreen(
        tester,
        store: store,
        respond: (req) async => http.Response(
          '{}',
          200,
          headers: {
            'set-cookie': 'better-auth.session_token=signed.gh; Path=/',
          },
        ),
        launchUrl: _recordLaunches(launched),
        authenticateInApp: (url, scheme) async {
          sheets.add(url);
          expect(scheme, 'antgrid');
          return Uri.parse('antgrid://auth/callback?flow=oauth-1&code=ott-1');
        },
      );

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.tap(find.text('GitHub'));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(launched, isEmpty, reason: 'Safari is never opened');
      expect(sheets.single.queryParameters['provider'], 'github');
      expect(paths, ['/api/auth/sign-in/native/redeem']);
      expect(store.memory['user@example.com'], AuthMethod.github);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('on iOS the form stays busy until the round trip ends', (
      tester,
    ) async {
      final sheet = Completer<Uri?>();
      var sheets = 0;
      await _pumpScreen(
        tester,
        authenticateInApp: (_, _) {
          sheets++;
          return sheet.future;
        },
      );

      await tester.tap(find.text('GitHub'));
      await tester.pump();
      await tester.tap(find.text('Google'), warnIfMissed: false);
      await tester.pump();
      expect(sheets, 1, reason: 'a second tap must not start another sign-in');

      sheet.complete(null);
      await tester.pump();
      await tester.pump();
      await tester.tap(find.text('Google'));
      await tester.pump();
      expect(sheets, 2, reason: 'a closed sheet hands the form back');
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('on iOS a failure inside the round trip reaches the form', (
      tester,
    ) async {
      await _pumpScreen(
        tester,
        authenticateInApp: (_, _) async =>
            Uri.parse('antgrid://auth/callback?flow=oauth-1&error=no_session'),
      );

      await tester.tap(find.text('GitHub'));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(
        find.text("GitHub sign-in didn't complete. Try again."),
        findsOneWidget,
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('on iOS a closed OAuth sheet records no hint', (tester) async {
      final store = _FakeAuthMethodStore();
      final paths = await _pumpScreen(tester, store: store);

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.tap(find.text('Google'));
      await tester.pump();
      await tester.pump();

      expect(paths, isEmpty);
      expect(store.memory, isEmpty);
      expect(find.text('Continue'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('Apple is offered on iOS and macOS only', (tester) async {
      await _pumpScreen(tester);

      expect(
        find.text('Continue with Apple'),
        defaultTargetPlatform == TargetPlatform.iOS ||
                defaultTargetPlatform == TargetPlatform.macOS
            ? findsOneWidget
            : findsNothing,
      );
    }, variant: TargetPlatformVariant.all());

    testWidgets('on macOS the Apple button opens the browser, not the sheet', (
      tester,
    ) async {
      var presented = 0;
      final launched = <Uri>[];
      final store = _FakeAuthMethodStore();
      final paths = await _pumpScreen(
        tester,
        store: store,
        launchUrl: _recordLaunches(launched),
        requestAppleCredential: (_) async {
          presented++;
          return null;
        },
      );

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.tap(find.text('Continue with Apple'));
      await tester.pump();
      await tester.pump();

      expect(presented, 0);
      expect(launched.single.path, '/oauth/start');
      expect(launched.single.queryParameters['provider'], 'apple');
      expect(paths, isEmpty);
      expect(store.memory['user@example.com'], AuthMethod.apple);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    for (final brightness in Brightness.values) {
      testWidgets('the Apple button is pure black or white on ${brightness.name}', (
        tester,
      ) async {
        // The test font runs about twice as wide as a real one, so at 1x the
        // title wraps onto a second line and stretches the button, which no
        // device font does at this width.
        tester.platformDispatcher.textScaleFactorTestValue = 0.5;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _pumpScreen(tester, brightness: brightness);

        // Apple's rule, not a theme token: black fill with white ink on a
        // light ground, white fill with black ink on a dark one.
        final light = brightness == Brightness.light;
        final fill = light ? const Color(0xFF000000) : const Color(0xFFFFFFFF);
        final ink = light ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
        final title = tester.widget<Text>(find.text('Continue with Apple'));
        expect(title.style?.color, ink);
        final logo = tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((p) => p.painter)
            .whereType<AppleLogoPainter>()
            .single;
        expect(logo.color, ink);
        final applePx = tester.getRect(
          find.byKey(const ValueKey('sign-in-apple')),
        );
        expect(
          title.style!.fontSize! / applePx.height,
          closeTo(0.43, 0.02),
          reason: "Apple's title-to-button-height proportion",
        );
        expect(
          title.style?.fontFamily,
          isNull,
          reason: 'the system font, not Carbon Plex',
        );
        final box = tester.widget<Container>(
          find.byKey(const ValueKey('sign-in-apple')),
        );
        expect(box.color, fill);
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
    }

    testWidgets(
      'the Apple button spans the column and is no shorter than a method button',
      (tester) async {
        await _pumpScreen(tester);

        final logos = tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((p) => p.painter)
            .whereType<AppleLogoPainter>();
        expect(
          logos,
          hasLength(1),
          reason: "Apple's own artwork, not a Carbon icon",
        );

        final apple = tester.getRect(
          find.byKey(const ValueKey('sign-in-apple')),
        );
        final column = tester.getRect(
          find.widgetWithText(CarbonButton, 'Continue'),
        );
        expect(apple.left, column.left);
        expect(apple.right, column.right);
        for (final label in ['GitHub', 'Google', 'Password']) {
          final method = tester.getRect(
            find.widgetWithText(CarbonButton, label),
          );
          expect(
            apple.height,
            greaterThanOrEqualTo(method.height),
            reason: 'Apple may not be less prominent than $label',
          );
          expect(apple.bottom, lessThanOrEqualTo(method.top));
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    Future<void> sizeView(WidgetTester tester, Size size, [double scale = 1]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      return _loadPlex(tester);
    }

    Rect methodRect(WidgetTester tester, String label) =>
        tester.getRect(find.widgetWithText(CarbonButton, label));

    // GitHub and Google are SVG brand glyphs, Password a Carbon icon.
    Finder glyph(String label) => find.descendant(
      of: find.widgetWithText(CarbonButton, label),
      matching: find.byWidgetPredicate((w) => w is CarbonIcon || w is SvgPicture),
    );

    void expectOneSharedRow(WidgetTester tester, {required bool icons}) {
      final labels = ['GitHub', 'Google', 'Password'];
      final rects = [for (final l in labels) methodRect(tester, l)];
      final column = tester.getRect(
        find.widgetWithText(CarbonButton, 'Continue'),
      );
      expect(rects[1].top, rects[0].top);
      expect(rects[2].top, rects[0].top);
      expect(rects[1].height, rects[0].height);
      expect(rects[2].height, rects[0].height);
      expect(rects[0].left, column.left);
      expect(rects[2].right, column.right);
      for (var i = 0; i < 2; i++) {
        // One shared rule: each button's outline sits on its neighbour's.
        expect(
          rects[i].right - rects[i + 1].left,
          closeTo(CarbonBorders.hairline, 0.01),
          reason: '${labels[i]} and ${labels[i + 1]} must share one rule',
        );
      }
      for (var i = 0; i < labels.length; i++) {
        final l = labels[i];
        expect(_singleLine(tester, l), isTrue, reason: '$l must not wrap');
        final text = tester.getRect(find.text(l));
        if (!icons) {
          expect(glyph(l), findsNothing, reason: '$l is the label-only tier');
          expect(
            text.center.dx,
            closeTo(rects[i].center.dx, 1),
            reason: '$l is centred',
          );
          continue;
        }
        final icon = tester.getRect(glyph(l));
        expect(icon.right, lessThan(text.left), reason: 'icon before $l');
        expect(
          text.left - icon.right,
          CarbonSpacing.spacing03,
          reason: '8 between the icon and $l',
        );
        expect(
          (icon.left - rects[i].left) - (rects[i].right - text.right),
          closeTo(0, 1),
          reason: 'the icon and $l are centred as a pair',
        );
      }
    }

    testWidgets(
      'on a phone the three methods are one row of touching buttons, icon before label',
      (tester) async {
        await sizeView(tester, const Size(390, 844));
        await _pumpScreen(tester);
        expect(tester.takeException(), isNull);
        expectOneSharedRow(tester, icons: true);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'on desktop the three methods are one row of touching buttons, icon before label',
      (tester) async {
        await sizeView(tester, const Size(1040, 720));
        await _pumpScreen(tester);
        expect(tester.takeException(), isNull);
        expectOneSharedRow(tester, icons: true);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      'a wide touch screen keeps the three methods on one row with icons',
      (tester) async {
        await sizeView(tester, const Size(600, 900));
        await _pumpScreen(tester);
        expect(tester.takeException(), isNull);
        expectOneSharedRow(tester, icons: true);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'the methods never clip at 320 wide, touch, ${scale}x text',
        (tester) async {
          await sizeView(tester, const Size(320, 640), scale);
          await _pumpScreen(tester);
          expect(tester.takeException(), isNull);

          final column = tester.getRect(
            find.widgetWithText(CarbonButton, 'Continue'),
          );
          final rects = <Rect>[];
          for (final label in ['GitHub', 'Google', 'Password']) {
            final button = methodRect(tester, label);
            final text = tester.getRect(find.text(label));
            expect(button.left, greaterThanOrEqualTo(column.left));
            expect(button.right, lessThanOrEqualTo(column.right));
            expect(text.left, greaterThanOrEqualTo(button.left));
            expect(text.right, lessThanOrEqualTo(button.right));
            expect(_singleLine(tester, label), isTrue, reason: '$label wraps');
            rects.add(button);
          }
          // On one row or stacked, they read GitHub, Google, Password.
          for (var i = 1; i < rects.length; i++) {
            expect(
              rects[i].top > rects[i - 1].top ||
                  rects[i].left > rects[i - 1].left,
              isTrue,
              reason: 'method ${i + 1} must follow method $i in reading order',
            );
          }
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }

    testWidgets(
      'a narrow phone drops the icons before the row, keeping labels centred',
      (tester) async {
        await sizeView(tester, const Size(320, 640));
        await _pumpScreen(tester);
        expect(tester.takeException(), isNull);
        expectOneSharedRow(tester, icons: false);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    // Element order is paint order in the row's stack, so the last method in
    // tree order is the one whose edge shows on the shared rule.
    List<String> paintOrder(WidgetTester tester) => [
      for (final b in tester.widgetList<CarbonButton>(
        find.byType(CarbonButton),
      ))
        if (['GitHub', 'Google', 'Password'].contains(b.label)) b.label!,
    ];

    testWidgets(
      'a pressed method paints over its neighbour so its whole border shows',
      (tester) async {
        await sizeView(tester, const Size(390, 844));
        await _pumpScreen(tester);
        expect(paintOrder(tester), ['GitHub', 'Google', 'Password']);

        final press = await tester.startGesture(
          tester.getCenter(find.widgetWithText(CarbonButton, 'GitHub')),
        );
        await tester.pump();
        expect(paintOrder(tester).last, 'GitHub');
        expectOneSharedRow(tester, icons: true);

        await press.up();
        await tester.pump();
        expect(paintOrder(tester), ['GitHub', 'Google', 'Password']);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'a hovered method paints over its neighbour so its whole border shows',
      (tester) async {
        await sizeView(tester, const Size(1040, 720));
        await _pumpScreen(tester);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(
          tester.getCenter(find.widgetWithText(CarbonButton, 'Google')),
        );
        await tester.pump();
        expect(paintOrder(tester).last, 'Google');

        await mouse.moveTo(Offset.zero);
        await tester.pump();
        expect(paintOrder(tester), ['GitHub', 'Google', 'Password']);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      'at 2x text on a narrow screen the methods stack in reading order with icons',
      (tester) async {
        await sizeView(tester, const Size(320, 640), 2);
        await _pumpScreen(tester);
        expect(tester.takeException(), isNull);

        final column = tester.getRect(
          find.widgetWithText(CarbonButton, 'Continue'),
        );
        var previousBottom = double.negativeInfinity;
        for (final l in ['GitHub', 'Google', 'Password']) {
          final rect = methodRect(tester, l);
          expect(rect.left, column.left);
          expect(rect.right, column.right);
          expect(rect.top, greaterThanOrEqualTo(previousBottom));
          expect(glyph(l), findsOneWidget, reason: 'stacked $l keeps its icon');
          previousBottom = rect.bottom;
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    for (final brightness in Brightness.values) {
      testWidgets('the demo tile title is drawn in the primary text colour on '
          '${brightness.name}', (tester) async {
        await _pumpScreen(tester, brightness: brightness);
        final theme = CarbonTheme.of(tester.element(find.text(kDemoEntryLabel)));
        final title = tester.widget<Text>(find.text(kDemoEntryLabel));
        expect(title.style?.color, theme.colors.textPrimary);
      });
    }

    testWidgets('the demo tile enters the demo', (tester) async {
      await _pumpScreen(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SignInScreen)),
      );
      expect(container.read(demoModeProvider), isFalse);

      await tester.ensureVisible(find.text(kDemoEntryLabel));
      await tester.tap(find.text(kDemoEntryLabel));
      await tester.pump();

      expect(container.read(demoModeProvider), isTrue);
    });

    testWidgets('the Apple button signs in and records the hint', (
      tester,
    ) async {
      final store = _FakeAuthMethodStore();
      final nonces = <String>[];
      final paths = await _pumpScreen(
        tester,
        store: store,
        respond: (req) async => http.Response(
          '{}',
          200,
          headers: {
            'set-cookie': 'better-auth.session_token=signed.apple; Path=/',
          },
        ),
        requestAppleCredential: (nonce) async {
          nonces.add(nonce);
          return const AppleCredential(
            identityToken: 'id-token',
            authorizationCode: 'auth-code',
          );
        },
      );

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.tap(find.text('Continue with Apple'));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(nonces, hasLength(1));
      expect(paths, [
        '/api/auth/sign-in/social',
        '/account/apple/authorization-code',
      ]);
      expect(store.memory['user@example.com'], AuthMethod.apple);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('a dismissed Apple sheet returns to the form quietly', (
      tester,
    ) async {
      final paths = await _pumpScreen(tester);

      await tester.tap(find.text('Continue with Apple'));
      await tester.pump();
      await tester.pump();

      expect(paths, isEmpty);
      expect(find.text('Continue with Apple'), findsOneWidget);
      expect(find.text('Continue'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('a failed Apple sheet surfaces on the form', (tester) async {
      await _pumpScreen(
        tester,
        requestAppleCredential: (_) async =>
            throw AuthException('Apple sign-in failed. Try again.'),
      );

      await tester.tap(find.text('Continue with Apple'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Apple sign-in failed. Try again.'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('on iOS a remembered Apple hint presents the sheet', (
      tester,
    ) async {
      var presented = 0;
      final paths = await _pumpScreen(
        tester,
        store: _FakeAuthMethodStore({'user@example.com': AuthMethod.apple}),
        requestAppleCredential: (_) async {
          presented++;
          return null;
        },
      );

      await _continueWith(tester, 'user@example.com');

      expect(presented, 1);
      expect(paths, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('on macOS a remembered Apple hint opens the browser', (
      tester,
    ) async {
      final launched = <Uri>[];
      final paths = await _pumpScreen(
        tester,
        store: _FakeAuthMethodStore({'user@example.com': AuthMethod.apple}),
        launchUrl: _recordLaunches(launched),
      );

      await _continueWith(tester, 'user@example.com');

      expect(launched.single.queryParameters['provider'], 'apple');
      expect(paths, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets(
      'where Apple is not offered its hint falls through to the link',
      (tester) async {
        var presented = 0;
        final store = _FakeAuthMethodStore({
          'user@example.com': AuthMethod.apple,
        });
        final paths = await _pumpScreen(
          tester,
          store: store,
          requestAppleCredential: (_) async {
            presented++;
            return null;
          },
        );

        await _continueWith(tester, 'user@example.com');

        expect(presented, 0);
        expect(paths, contains(_startPath));
        expect(store.memory['user@example.com'], AuthMethod.link);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.windows,
      }),
    );

    for (final hint in [AuthMethod.github, AuthMethod.google]) {
      testWidgets('on iOS a remembered ${hint.name} hint opens the in-app '
          'sheet', (tester) async {
        final sheets = <Uri>[];
        final paths = await _pumpScreen(
          tester,
          store: _FakeAuthMethodStore({'user@example.com': hint}),
          authenticateInApp: (url, _) async {
            sheets.add(url);
            return null;
          },
        );

        await _continueWith(tester, 'user@example.com');

        expect(sheets.single.queryParameters['provider'], hint.name);
        expect(paths, isEmpty);
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
    }

    testWidgets('off iOS a remembered Google hint starts Google', (
      tester,
    ) async {
      final launched = <Uri>[];
      final paths = await _pumpScreen(
        tester,
        store: _FakeAuthMethodStore({'user@example.com': AuthMethod.google}),
        launchUrl: _recordLaunches(launched, opens: false),
      );

      await _continueWith(tester, 'user@example.com');

      expect(find.text('Could not open the browser'), findsOneWidget);
      expect(launched.single.queryParameters['provider'], 'google');
      expect(paths, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a remembered provider can still be escaped for the link', (
      tester,
    ) async {
      final store = _FakeAuthMethodStore({
        'user@example.com': AuthMethod.github,
      });
      final paths = await _pumpScreen(tester, store: store);

      // The hint is wrong for this address, and Continue proves it by reaching
      // for a provider the browser refuses to open.
      await _continueWith(tester, 'user@example.com');
      expect(find.text('Could not open the browser'), findsOneWidget);

      // Step 1 offers no link of its own, so this is the whole escape route:
      // the password cell ignores the hint, and the step it reaches is where
      // the link lives. Without it a provider hint would relaunch itself on
      // every Continue with no way out short of clearing the device's storage.
      await tester.tap(find.text('Password'));
      await tester.pump();
      expect(find.text('Enter your password'), findsOneWidget);

      await tester.tap(find.text('Email me a link instead'));
      await tester.pump();
      await tester.pump();

      expect(paths, contains(_startPath));
      expect(find.text('Check your email'), findsOneWidget);
      expect(
        store.memory['user@example.com'],
        AuthMethod.link,
        reason:
            'the escape retires the hint that caused the trap, so the next '
            'Continue does not walk back into it',
      );
    });

    testWidgets('a password this device has never seen is still reachable', (
      tester,
    ) async {
      final store = _FakeAuthMethodStore();
      final paths = await _pumpScreen(tester, store: store);

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.pump();
      await tester.tap(find.text('Password'));
      await tester.pump();

      expect(find.text('Enter your password'), findsOneWidget);
      expect(_passwordField, findsOneWidget);
      expect(
        paths,
        isEmpty,
        reason:
            'the escape is a step change and nothing more — asking the '
            'server whether this address has a password is the oracle the '
            'whole flow is built to avoid',
      );
      expect(
        store.memory,
        isEmpty,
        reason:
            'taking the escape is a guess, not a commitment: a hint '
            'written here would route every later Continue back to a password '
            'the user may not have',
      );
    });

    testWidgets('the password escape refuses an address step two cannot show', (
      tester,
    ) async {
      await _pumpScreen(tester);

      await tester.tap(find.text('Password'));
      await tester.pump();

      expect(find.text('Enter your email'), findsOneWidget);
      expect(
        _passwordField,
        findsNothing,
        reason:
            'step 2 renders the address as settled text with no field to '
            'fix it, so arriving without one is a dead end',
      );
    });

    testWidgets('an empty address asks for one; a malformed one for a valid '
        'one', (tester) async {
      await _pumpScreen(tester);

      await _continueWith(tester, '');
      expect(find.text('Enter your email'), findsOneWidget);
      expect(find.text('Enter a valid email'), findsNothing);

      await _continueWith(tester, 'not-an-address');
      expect(find.text('Enter a valid email'), findsOneWidget);
      expect(find.text('Enter your email'), findsNothing);
    });

    testWidgets('the field error appears without moving the column', (
      tester,
    ) async {
      await _pumpScreen(tester);
      final logo = find.byType(SvgPicture).first;
      final before = tester.getRect(logo);

      await _continueWith(tester, 'not-an-address');
      expect(find.text('Enter a valid email'), findsOneWidget);

      expect(tester.getRect(logo), before);
    });

    testWidgets('a password accepted after the escape is remembered', (
      tester,
    ) async {
      final store = _FakeAuthMethodStore();
      await _pumpScreen(
        tester,
        store: store,
        // Reached only AFTER the password verified, so it proves acceptance
        // through the same `_remember` call a clean sign-in takes.
        respond: (req) async =>
            req.url.path == '/api/auth/send-verification-email'
            ? http.Response(jsonEncode({'status': true}), 200)
            : http.Response(jsonEncode({'code': 'EMAIL_NOT_VERIFIED'}), 403),
      );

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.pump();
      await tester.tap(find.text('Password'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'a-very-long-password');
      await tester.pump();
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();

      expect(
        store.memory['user@example.com'],
        AuthMethod.password,
        reason:
            'the escape should be needed once — the hint it seeds is what '
            'sends every later Continue straight to step 2',
      );
    });

    testWidgets('a password rejected after the escape is not remembered', (
      tester,
    ) async {
      final store = _FakeAuthMethodStore();
      await _pumpScreen(
        tester,
        store: store,
        respond: (req) async => http.Response(
          jsonEncode({'code': 'INVALID_EMAIL_OR_PASSWORD'}),
          401,
        ),
      );

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.pump();
      await tester.tap(find.text('Password'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'not-the-password');
      await tester.pump();
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();

      expect(find.text('Invalid email or password'), findsOneWidget);
      expect(
        store.memory,
        isEmpty,
        reason:
            'the address may have no password at all — the server refuses '
            'to say which, and a hint here would strand the user on a step '
            'that can never work for them',
      );
    });

    testWidgets('sending a link remembers the link method for that address', (
      tester,
    ) async {
      final store = _FakeAuthMethodStore();
      await _pumpScreen(tester, store: store);

      await _continueWith(tester, 'user@example.com');

      expect(store.memory['user@example.com'], AuthMethod.link);
    });

    testWidgets('a provider the browser refused is not remembered', (
      tester,
    ) async {
      final store = _FakeAuthMethodStore();
      await _pumpScreen(tester, store: store);

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.pump();
      await tester.tap(find.text('GitHub'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Could not open the browser'), findsOneWidget);
      expect(
        store.memory,
        isEmpty,
        reason:
            'a hint written before the launch outlives a launch that never '
            'happened, and then sends every later Continue back to a provider '
            'that has never worked',
      );
    });

    testWidgets('a provider the browser opened is remembered', (tester) async {
      final store = _FakeAuthMethodStore();
      await _pumpScreen(tester, store: store, launchUrl: (_) async => true);

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.pump();
      await tester.tap(find.text('GitHub'));
      await tester.pump();
      await tester.pump();

      expect(store.memory['user@example.com'], AuthMethod.github);
    });
  });

  group('pending', () {
    testWidgets('an undelivered email is not called an expired link', (
      tester,
    ) async {
      await _pumpScreen(
        tester,
        respond: (req) async => req.url.path == _statusPath
            ? http.Response('{"status":"pending","delivery":"failed"}', 200)
            : _magicLinkServer(req),
      );
      await _continueWith(tester, 'user@example.com');
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      await tester.pump();

      expect(find.text('Email not delivered'), findsOneWidget);
      expect(find.textContaining('user@example.com'), findsOneWidget);
      expect(find.textContaining('expired'), findsNothing);
      expect(find.text('Send a new link'), findsOneWidget);
    });

    testWidgets(
      'a slow successful resend survives an outstanding expired poll',
      (tester) async {
        final oldPoll = Completer<http.Response>();
        final resend = Completer<http.Response>();
        final storage = _GatedStorage(null)..gate.complete();
        var starts = 0;
        var polls = 0;
        var holdPoll = false;
        await _pumpScreen(
          tester,
          storage: storage,
          respond: (req) async {
            if (req.url.path == _startPath && ++starts > 1) {
              return resend.future;
            }
            if (req.url.path == _statusPath) {
              polls++;
              if (holdPoll) return oldPoll.future;
            }
            return _magicLinkServer(req);
          },
        );
        await _continueWith(tester, 'user@example.com');
        await tester.pump(const Duration(seconds: 45));
        await tester.pump();
        final before = polls;
        holdPoll = true;
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        expect(polls, before + 1);
        await tester.tap(find.text('Resend the link'));
        await tester.pump();
        oldPoll.complete(http.Response('{"status":"expired"}', 200));
        holdPoll = false;
        await tester.pump();
        await tester.pump();
        expect(find.text('Check your email'), findsOneWidget);
        final now = DateTime.now().toUtc();
        resend.complete(
          http.Response(
            jsonEncode({
              'id': 'row-2',
              'journeyId': 'journey-1',
              'serverTime': now.toIso8601String(),
              'expiresAt': now.add(kMagicLinkWindow).toIso8601String(),
              'retryAt': now.add(const Duration(seconds: 45)).toIso8601String(),
            }),
            200,
            headers: {'set-cookie': 'antgrid.cross_device_token.row-2=bind-2'},
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(jsonDecode(storage.pending!)['id'], 'row-2');
        expect(find.text('Check your email'), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        expect(polls, before + 2);
      },
    );

    testWidgets(
      'a slow failed resend pauses polls and resumes the original flow',
      (tester) async {
        final resend = Completer<http.Response>();
        var starts = 0;
        var polls = 0;
        await _pumpScreen(
          tester,
          respond: (req) async {
            if (req.url.path == _startPath && ++starts > 1) {
              return resend.future;
            }
            if (req.url.path == _statusPath) polls++;
            return _magicLinkServer(req);
          },
        );
        await _continueWith(tester, 'user@example.com');
        await tester.pump(const Duration(seconds: 45));
        await tester.pump();
        final before = polls;
        await tester.tap(find.text('Resend the link'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 12));
        await tester.pump();
        expect(polls, before);
        resend.complete(http.Response('{}', 503));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        expect(polls, before + 1);
        expect(find.text('Check your email'), findsOneWidget);
      },
    );

    testWidgets('polling waits for Retry-After after a throttled response', (
      tester,
    ) async {
      var polls = 0;
      await _pumpScreen(
        tester,
        respond: (req) async {
          if (req.url.path != _statusPath) return _magicLinkServer(req);
          polls++;
          return http.Response('{}', 429, headers: {'retry-after': '93'});
        },
      );
      await _continueWith(tester, 'user@example.com');
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(polls, 1);
      await tester.pump(const Duration(seconds: 45));
      await tester.pump();
      expect(polls, 1);
      await tester.pump(const Duration(seconds: 48));
      await tester.pump();
      expect(polls, 2);
    });

    testWidgets(
      'resend preserves its bound journey and the server retry time',
      (tester) async {
        final requests = <http.Request>[];
        await _pumpScreen(
          tester,
          respond: (req) async {
            requests.add(req);
            final response = await _magicLinkServer(req);
            if (req.url.path != _startPath) return response;
            final body = jsonDecode(response.body) as Map<String, dynamic>;
            body['retryAt'] = DateTime.parse(
              body['serverTime'] as String,
            ).add(const Duration(seconds: 93)).toIso8601String();
            return http.Response(
              jsonEncode(body),
              response.statusCode,
              headers: response.headers,
            );
          },
        );
        await _continueWith(tester, 'user@example.com');
        expect(find.text('Resend the link (93s)'), findsOneWidget);
        await tester.pump(const Duration(seconds: 93));
        await tester.tap(find.text('Resend the link'));
        await tester.pump();
        await tester.pump();
        final starts = requests
            .where((req) => req.url.path == _startPath)
            .toList();
        expect(starts, hasLength(2));
        expect(jsonDecode(starts.last.body)['previousId'], 'row-1');
        expect(
          starts.last.headers['cookie'],
          'antgrid.cross_device_token.row-1=bind-1',
        );
      },
    );

    testWidgets('the resend is disabled for the length of its cooldown', (
      tester,
    ) async {
      final paths = await _pumpScreen(tester);
      await _continueWith(tester, 'user@example.com');

      expect(find.text('Resend the link (45s)'), findsOneWidget);
      // Disabled means unhittable, not merely styled: the label has no gesture
      // detector behind it while the cooldown runs.
      await tester.tap(find.text('Resend the link (45s)'), warnIfMissed: false);
      await tester.pump();
      await tester.pump();
      expect(
        paths.where((p) => p == _startPath),
        hasLength(1),
        reason: 'one send, however many times the label is tapped',
      );

      await tester.pump(const Duration(seconds: 45));

      expect(find.text('Resend the link'), findsOneWidget);
    });

    testWidgets('a resend landing after the flow was abandoned is dropped', (
      tester,
    ) async {
      final resend = Completer<void>();
      var starts = 0;
      final storage = _GatedStorage(null)..gate.complete();
      final paths = await _pumpScreen(
        tester,
        storage: storage,
        respond: (req) async {
          // Nothing hides the pending screen while a resend is outstanding, so
          // holding the second send open here IS the window in which "Use a
          // different email" sits live under the user's thumb.
          if (req.url.path == _startPath && ++starts > 1) await resend.future;
          return _magicLinkServer(req);
        },
      );
      await _continueWith(tester, 'user@example.com');
      await tester.pump(const Duration(seconds: 45));

      await tester.tap(find.text('Resend the link'));
      await tester.pump();
      expect(
        paths.where((p) => p == _startPath),
        hasLength(2),
        reason:
            'the resend really went out — otherwise the race below is not '
            'the one being tested',
      );

      await tester.tap(find.text('Use a different email'));
      await tester.pump();
      expect(find.text('Continue'), findsOneWidget);
      expect(
        storage.pending,
        isNull,
        reason:
            'the abandon discarded the ticket while the resend was still '
            'in the air, which is the ordering the whole race turns on',
      );
      final pollsWhenAbandoned = paths.where((p) => p == _statusPath).length;
      expect(
        pollsWhenAbandoned,
        greaterThan(0),
        reason:
            'polls land in `paths`, so a flat count below means the timer '
            'stopped — not that polls were never counted',
      );

      resend.complete();
      await tester.pump();
      await tester.pump();

      expect(
        find.text('Check your email'),
        findsNothing,
        reason: 'the address the user walked away from must not pull them back',
      );
      expect(
        find.text('Sent. Check your inbox again in a moment.'),
        findsNothing,
        reason: 'a notice about a link claims a flow the user has left',
      );
      expect(find.text('Continue'), findsOneWidget);

      await tester.pump(const Duration(seconds: 30));
      expect(
        paths.where((p) => p == _statusPath),
        hasLength(pollsWhenAbandoned),
        reason:
            'a restarted poll would snap the user out of the field they '
            'are typing in, and a ready one would sign them into the '
            'abandoned address',
      );
      expect(
        storage.pending,
        isNull,
        reason:
            'the ticket is written inside the send, so it lands after the '
            'abandon discarded one — left there it strands the user on the '
            'abandoned address at next launch',
      );
    });
  });

  group('left edge', () {
    /// The first column of [finder]'s box holding a pixel that is not the page
    /// background, in screen coordinates.
    Future<double> inkLeft(WidgetTester tester, Finder finder) async {
      final rect = tester.getRect(finder);
      final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
      final ground = CarbonTheme.of(tester.element(finder)).colors.background;
      return (await tester.runAsync(() async {
        final image = await layer.toImage(rect, pixelRatio: 4);
        final data = (await image.toByteData())!;
        for (var x = 0; x < image.width; x++) {
          for (var y = 0; y < image.height; y++) {
            final at = (y * image.width + x) * 4;
            final off = [ground.r, ground.g, ground.b].indexed.any(
              (c) => (data.getUint8(at + c.$1) - c.$2 * 255).abs() > 40,
            );
            if (off) return rect.left + x / 4;
          }
        }
        throw StateError('nothing drawn');
      }))!;
    }

    void expectSharedEdge(WidgetTester tester, List<String> texts) {
      final column = tester.getRect(find.byType(AutofillGroup));
      for (final text in texts) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text(text),
        );
        final lines = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: text.length),
        );
        expect(lines, isNotEmpty, reason: text);
        for (final line in lines.where((l) => l.right > l.left)) {
          expect(
            paragraph.localToGlobal(line.toRect().topLeft).dx,
            closeTo(column.left, 0.5),
            reason: text,
          );
        }
      }
    }

    void expectLinkTargets(WidgetTester tester) {
      final touch = CarbonTheme.of(
        tester.element(find.byType(AutofillGroup)),
      ).isTouch;
      if (!touch) return;
      for (final link in find.byType(CarbonLink).evaluate()) {
        expect(link.size!.height, greaterThanOrEqualTo(44));
      }
    }

    const variant = TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.windows,
    });
    void useWindow(WidgetTester tester) {
      final phone = defaultTargetPlatform == TargetPlatform.iOS;
      tester.view.physicalSize = phone
          ? const Size(390, 844)
          : const Size(1024, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('the logo, supporting text and field share it on step one', (
      tester,
    ) async {
      useWindow(tester);
      await _loadPlex(tester);
      await _pumpScreen(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pumpAndSettle();
      final column = tester.getRect(find.byType(AutofillGroup));
      expect(column.center.dx, tester.view.physicalSize.width / 2);
      expect(
        await inkLeft(tester, find.byType(SvgPicture).first),
        closeTo(column.left, 1),
      );
      expect(tester.getRect(find.byType(CarbonTextInput)).left, column.left);
      expectSharedEdge(tester, ['Sign in or create an account', 'Email']);
    }, variant: variant);

    testWidgets('the address, field and links share it on the password step', (
      tester,
    ) async {
      useWindow(tester);
      await _loadPlex(tester);
      await _openPasswordStep(
        tester,
        store: _FakeAuthMethodStore({'user@example.com': AuthMethod.password}),
      );
      final column = tester.getRect(find.byType(AutofillGroup));
      expect(tester.getRect(find.byType(CarbonTextInput)).left, column.left);
      expectSharedEdge(tester, [
        'Enter your password',
        'user@example.com',
        'Password',
        'Create an account with a password',
        'Forgot your password?',
        'Email me a link instead',
      ]);
      expectLinkTargets(tester);
      final link = find.widgetWithText(CarbonLink, 'Forgot your password?');
      final text = tester.getRect(find.text('Forgot your password?'));
      final target = tester.getRect(link);
      expect(target.left, column.left);
      expect(target.right, closeTo(text.right, 0.5));
    }, variant: variant);

    testWidgets('the heading, detail and links share it after a link is sent', (
      tester,
    ) async {
      useWindow(tester);
      await _loadPlex(tester);
      await _pumpScreen(tester);
      await _continueWith(tester, 'user@example.com');
      final detail = tester
          .widget<Text>(find.textContaining('Approve the sign-in link'))
          .data!;
      expectSharedEdge(tester, [
        'Check your email',
        detail,
        'Use a different email',
      ]);
      expectLinkTargets(tester);
      expect(
        tester.getRect(find.byType(CarbonSpinner)).left,
        tester.getRect(find.byType(AutofillGroup)).left,
      );
    }, variant: variant);
  });

  group('step two', () {
    testWidgets('an unverified sign-in asks for verification and resends', (
      tester,
    ) async {
      final store = _FakeAuthMethodStore({
        'user@example.com': AuthMethod.password,
      });
      final paths = await _openPasswordStep(
        tester,
        store: store,
        respond: (req) async =>
            http.Response(jsonEncode({'code': 'EMAIL_NOT_VERIFIED'}), 403),
      );
      // Everything after this point is what the sign-in itself wrote, not the
      // seed that got us here.
      store.memory.clear();

      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();

      expect(find.text('Check your email'), findsOneWidget);
      expect(find.textContaining('user@example.com'), findsOneWidget);
      // sendOnSignIn is off server-side, so the screen has to ask for the mail
      // itself or the user waits on something that was never sent.
      expect(paths, contains('/api/auth/send-verification-email'));
      expect(
        store.memory['user@example.com'],
        AuthMethod.password,
        reason:
            'the password was accepted, so the hint stands even though the '
            'address still needs verifying',
      );
    });

    testWidgets(
      'a rejected credential shows one message and stays on the form',
      (tester) async {
        final store = _FakeAuthMethodStore({
          'user@example.com': AuthMethod.password,
        });
        await _openPasswordStep(
          tester,
          store: store,
          respond: (req) async => http.Response(
            jsonEncode({'code': 'INVALID_EMAIL_OR_PASSWORD'}),
            401,
          ),
        );
        store.memory.clear();

        await tester.tap(find.text('Sign in'));
        await tester.pumpAndSettle();

        expect(find.text('Invalid email or password'), findsOneWidget);
        expect(_passwordField, findsOneWidget);
        expect(
          store.memory,
          isEmpty,
          reason:
              'nothing was proved about this address, so nothing is '
              'recorded about it',
        );
      },
    );

    testWidgets('a failed request does not mark the password field', (
      tester,
    ) async {
      await _openPasswordStep(
        tester,
        store: _FakeAuthMethodStore({'user@example.com': AuthMethod.password}),
        respond: (req) async => throw Exception('offline'),
      );

      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();

      expect(find.byType(CarbonNotification), findsOneWidget);
      expect(
        tester.widget<CarbonTextInput>(find.byType(CarbonTextInput)).errorText,
        isNull,
      );
    });

    testWidgets('an empty password is refused before any request', (
      tester,
    ) async {
      final paths = await _openPasswordStep(
        tester,
        store: _FakeAuthMethodStore({'user@example.com': AuthMethod.password}),
        password: '',
      );

      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();

      expect(
        find.text('Enter your password'),
        findsNWidgets(2),
        reason: 'the heading, plus the same words as an inline error',
      );
      expect(_passwordField, findsOneWidget);
      expect(paths, isEmpty);
      expect(
        find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true,
          ),
          matching: find.text('Enter your password'),
        ),
        findsOneWidget,
        reason: 'a screen reader must hear the error the field now carries',
      );
    });

    testWidgets('taking the link instead re-remembers the link method', (
      tester,
    ) async {
      final store = _FakeAuthMethodStore({
        'user@example.com': AuthMethod.password,
      });
      final paths = await _openPasswordStep(tester, store: store);

      await tester.tap(find.text('Email me a link instead'));
      await tester.pump();
      await tester.pump();

      expect(paths, contains(_startPath));
      expect(find.text('Check your email'), findsOneWidget);
      expect(
        store.memory['user@example.com'],
        AuthMethod.link,
        reason: 'the hint follows the method the user just committed to',
      );
    });

    testWidgets('forgot-password answers identically for any address', (
      tester,
    ) async {
      final paths = await _openPasswordStep(
        tester,
        store: _FakeAuthMethodStore({'user@example.com': AuthMethod.password}),
        respond: (req) async =>
            http.Response(jsonEncode({'status': true}), 200),
      );

      await tester.tap(find.text('Forgot your password?'));
      await tester.pumpAndSettle();

      expect(paths, contains('/api/auth/request-password-reset'));
      expect(
        find.textContaining('If that address has an Antgrid account'),
        findsOneWidget,
      );
    });
  });

  group('autofill', () {
    testWidgets('the address and the password are one saved credential', (
      tester,
    ) async {
      await _pumpScreen(tester);

      expect(
        tester.widget<TextField>(find.byType(TextField)).autofillHints,
        contains(AutofillHints.username),
        reason:
            'the username half of the pair — a field tagged as a bare '
            'email address gets contact suggestions and saves nothing',
      );

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.pump();
      await tester.tap(find.text('Password'));
      await tester.pump();

      expect(
        tester.widget<TextField>(find.byType(TextField)).autofillHints,
        contains(AutofillHints.password),
      );
      expect(
        find.byType(AutofillGroup),
        findsOneWidget,
        reason:
            'the two fields never coexist on screen, so only a group '
            'spanning both steps can offer them to the manager as one '
            'credential',
      );
    });
  });

  group('verify email', () {
    const sendPath = '/api/auth/send-verification-email';

    /// A correct password on an unverified address, and a mailer that works.
    /// The screen sends the first verification itself on the way in, so the
    /// resend under it is always a SECOND send.
    Future<http.Response> unverified(http.Request req) async =>
        req.url.path == sendPath
        ? http.Response(jsonEncode({'status': true}), 200)
        : http.Response(jsonEncode({'code': 'EMAIL_NOT_VERIFIED'}), 403);

    _FakeAuthMethodStore seeded() =>
        _FakeAuthMethodStore({'user@example.com': AuthMethod.password});

    /// Sign in with the right password on an unverified address, landing on the
    /// verification screen with its auto-send already away.
    Future<void> reachVerifyScreen(WidgetTester tester) async {
      await tester.tap(find.text('Sign in'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    testWidgets('the verification resend is paced like every other send', (
      tester,
    ) async {
      final paths = await _openPasswordStep(
        tester,
        store: seeded(),
        respond: unverified,
      );
      await reachVerifyScreen(tester);

      expect(paths.where((p) => p == sendPath), hasLength(1));
      expect(
        find.text('Resend the link (45s)'),
        findsOneWidget,
        reason:
            'the screen itself just sent one, so an instant retry would '
            'race the mail it is meant to replace',
      );

      // Disabled means unhittable, not merely styled.
      await tester.tap(find.text('Resend the link (45s)'), warnIfMissed: false);
      await tester.pump();
      await tester.pump();
      expect(
        paths.where((p) => p == sendPath),
        hasLength(1),
        reason:
            'one send, however many times the label is tapped — the server '
            'bucket behind this is 5 burst, 1 per minute',
      );

      await tester.pump(const Duration(seconds: 45));
      expect(find.text('Resend the link'), findsOneWidget);

      await tester.tap(find.text('Resend the link'));
      await tester.pump();
      await tester.pump();
      expect(paths.where((p) => p == sendPath), hasLength(2));
    });

    testWidgets('stepping off the verification screen clears its cooldown', (
      tester,
    ) async {
      // The second send fails at the transport, which is the only way the
      // arrival stops re-arming the cooldown for us — an HTTP error status is
      // swallowed by design, for enumeration-safety.
      var sends = 0;
      await _openPasswordStep(
        tester,
        store: seeded(),
        respond: (req) async {
          if (req.url.path == sendPath) {
            sends++;
            if (sends > 1) throw http.ClientException('offline');
            return http.Response(jsonEncode({'status': true}), 200);
          }
          return http.Response(jsonEncode({'code': 'EMAIL_NOT_VERIFIED'}), 403);
        },
      );
      await reachVerifyScreen(tester);
      await tester.pump(const Duration(seconds: 6));
      expect(find.text('Resend the link (39s)'), findsOneWidget);

      // Round trip: back to the password step and straight onto the same
      // unverified verdict, which lands here again.
      await tester.tap(find.text("I've verified — sign in"));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      // The failed send leaves the cooldown exactly as it found it, and the
      // ticker self-cancelled the moment the phase left this screen — so a
      // counter carried across the step can never reach zero again, and the
      // resend it disables is the only retry the screen offers.
      expect(
        find.text('Resend the link'),
        findsOneWidget,
        reason: 'a carried-over cooldown has no timer left to tick it down',
      );
    });

    testWidgets('a resend landing after the flow was abandoned is dropped', (
      tester,
    ) async {
      final resend = Completer<void>();
      var sends = 0;
      await _openPasswordStep(
        tester,
        store: seeded(),
        respond: (req) async {
          if (req.url.path != sendPath) return unverified(req);
          // Nothing hides this screen while a resend is outstanding, so holding
          // the second send open here IS the window in which "Use a different
          // email" sits live under the user's thumb.
          if (++sends > 1) await resend.future;
          return unverified(req);
        },
      );
      await reachVerifyScreen(tester);
      await tester.pump(const Duration(seconds: 45));

      await tester.tap(find.text('Resend the link'));
      await tester.pump();
      expect(
        sends,
        2,
        reason:
            'the resend really went out — otherwise the race below is not '
            'the one being tested',
      );

      await tester.tap(find.text('Use a different email'));
      await tester.pump();
      expect(find.text('Continue'), findsOneWidget);

      resend.complete();
      await tester.pump();
      await tester.pump();

      expect(
        find.text('Sent. Check your inbox again in a moment.'),
        findsNothing,
        reason: 'a notice about a verification claims a flow the user has left',
      );
      expect(
        find.text('Continue'),
        findsOneWidget,
        reason: 'the address the user walked away from must not pull them back',
      );
    });
  });
}
