import 'package:Kelivo/desktop/window_title_bar.dart';
import 'package:Kelivo/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const windowManagerChannel = MethodChannel('window_manager');
  var failToReadMaximizedState = false;

  setUp(() {
    failToReadMaximizedState = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowManagerChannel, (call) async {
          if (call.method == 'isMaximized') {
            if (failToReadMaximizedState) {
              throw PlatformException(code: 'unavailable');
            }
            return false;
          }
          if (call.method == 'isFocused') return true;
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowManagerChannel, null);
  });

  testWidgets('shows the app icon and localized app title', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: WindowTitleBar()),
      ),
    );
    await tester.pump();

    expect(find.text('Kelivo'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is AssetImage &&
            (widget.image as AssetImage).assetName == 'assets/app_icon.png',
      ),
      findsOneWidget,
    );
    expect(tester.getSize(find.byType(WindowTitleBar)).height, 40);
    expect(
      tester.widget<Text>(find.text('Kelivo')).style!.decoration,
      TextDecoration.none,
    );
  });

  testWidgets('does not overflow at a narrow desktop window width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_testApp());
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Kelivo'), findsOneWidget);
  });

  testWidgets('still renders when the maximized state is unavailable', (
    tester,
  ) async {
    failToReadMaximizedState = true;

    await tester.pumpWidget(_testApp());
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Kelivo'), findsOneWidget);
  });
}

Widget _testApp() {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: const Scaffold(body: WindowTitleBar()),
  );
}
