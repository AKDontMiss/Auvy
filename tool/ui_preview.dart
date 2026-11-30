// Renders screens to PNG files without a device or an account, for looking
// at a layout while working on it:
//
//   flutter test tool/ui_preview.dart            -> build/ui_preview/*.png
//
// It runs in the test environment: empty preferences, no network (pictures
// from the web stay on their placeholders), and the fonts the phones use
// loaded from the Flutter SDK. Not part of `flutter test` (the name doesn't
// end in _test.dart).
// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:auvy/presentation/pages/login_gate_page.dart';
import 'package:auvy/presentation/pages/onboarding_page.dart';
import 'package:auvy/presentation/widgets/share_postcard.dart';
import 'package:auvy/data/dummy_data.dart';

const _out = 'build/ui_preview';

/// A phone about the size of the test devices, in logical pixels.
const _phone = Size(412, 892);
const _smallPhone = Size(360, 640);

Future<void> _loadFonts() async {
  final dir = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  ByteData bytes(String name) => ByteData.view(File('$dir/$name').readAsBytesSync().buffer);
  final roboto = FontLoader('Roboto');
  for (final f in ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf']) {
    roboto.addFont(Future.value(bytes(f)));
  }
  await roboto.load();
  await (FontLoader('MaterialIcons')..addFont(Future.value(bytes('materialicons-regular.otf'))))
      .load();
}

/// Pumps [page] at [size] and writes what it draws to [name].png.
Future<void> _shoot(
  WidgetTester tester,
  String name,
  Widget page, {
  Size size = _phone,
  Future<void> Function(WidgetTester)? then,
}) async {
  const ratio = 2.0;
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = size * ratio;
  // A status bar and a gesture bar, as on a phone.
  tester.view.padding = const FakeViewPadding(top: 32 * ratio, bottom: 20 * ratio);
  addTearDown(tester.view.reset);

  final key = GlobalKey();
  await tester.pumpWidget(ProviderScope(
    child: RepaintBoundary(
      key: key,
      // The app has black behind every page; without it the picture would be
      // transparent where a page draws a translucent wash.
      child: ColoredBox(
        color: Colors.black,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
              brightness: Brightness.dark,
              useMaterial3: true,
              fontFamily: 'Roboto',
              scaffoldBackgroundColor: Colors.black),
          home: page,
        ),
      ),
    ),
  ));
  // Asset pictures decode off the test's fake clock.
  await tester.runAsync(() async {
    for (final element in find.byType(Image).evaluate()) {
      await precacheImage((element.widget as Image).image, element);
    }
  });
  await tester.pump(const Duration(seconds: 2));
  if (then != null) {
    await then(tester);
    await tester.pump(const Duration(seconds: 1));
  }

  final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final png = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: ratio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  });
  File('$_out/$name.png')
    ..createSync(recursive: true)
    ..writeAsBytesSync(png!);

  // Let anything the page started (lookups that fail without a network, their
  // timeouts) run out, so the next screen starts clean.
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(minutes: 2));
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadFonts();
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('sign in', (tester) async {
    await _shoot(tester, 'login', const LoginGatePage(hasOnboarded: false));
  });

  testWidgets('sign in, small phone', (tester) async {
    await _shoot(tester, 'login_small', const LoginGatePage(hasOnboarded: false),
        size: _smallPhone);
  });

  testWidgets('sign in, waiting for approval', (tester) async {
    await _shoot(
        tester,
        'login_pending',
        const LoginGatePage(
            hasOnboarded: false, initialStatus: 'pending', initialIdentity: 'someone@example.com'));
  });

  testWidgets('sign in, invite code', (tester) async {
    await _shoot(tester, 'login_invite',
        const LoginGatePage(hasOnboarded: false, initialStatus: 'invite_required'));
  });

  testWidgets('sign in, computer', (tester) async {
    await _shoot(tester, 'login_computer', const LoginGatePage(hasOnboarded: false),
        size: const Size(1280, 800));
  });

  testWidgets('artists', (tester) async {
    await _shoot(tester, 'onboarding', const OnboardingPage());
  });

  testWidgets('artists, some picked', (tester) async {
    await _shoot(tester, 'onboarding_picked', const OnboardingPage(), then: (tester) async {
      final rows = find.byIcon(Icons.add_rounded);
      for (var i = 0; i < 5; i++) {
        await tester.tap(rows.at(0));
        await tester.pump(const Duration(milliseconds: 400));
      }
    });
  });

  testWidgets('share postcard', (tester) async {
    final song = Song(id: 'x', title: 'Scars To Your Beautiful', artist: 'Alessia Cara', image: 'assets/icons/app_icon.webp');
    await _shoot(tester, 'postcard', Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SharePostcard(song: song, themeColor: const Color(0xFF9C4DCC), repaintKey: GlobalKey()),
        ]),
      ),
    ));
  });
}
