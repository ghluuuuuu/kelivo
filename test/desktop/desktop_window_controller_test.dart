import 'package:Kelivo/desktop/desktop_window_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_acrylic/window.dart';
import 'package:flutter_acrylic/window_effect.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const acrylicChannel = MethodChannel('com.alexmercerind/flutter_acrylic');
  const windowManagerChannel = MethodChannel('window_manager');
  final acrylicMethodCalls = <MethodCall>[];
  final windowMethodCalls = <MethodCall>[];
  var failMinimize = false;

  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(acrylicChannel, (call) async {
          acrylicMethodCalls.add(call);
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowManagerChannel, (call) async {
          windowMethodCalls.add(call);
          if (call.method == 'isMinimized') return false;
          if (failMinimize && call.method == 'minimize') {
            throw PlatformException(code: 'minimize_failed');
          }
          return null;
        });
    await Window.initialize();
  });

  setUp(() {
    acrylicMethodCalls.clear();
    windowMethodCalls.clear();
    failMinimize = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(acrylicChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowManagerChannel, null);
  });

  test('syncs Windows acrylic with the active theme brightness', () async {
    await DesktopWindowController.instance.syncWindowsAcrylicBrightness(
      Brightness.dark,
    );
    expect(acrylicMethodCalls.last.arguments, containsPair('dark', true));

    acrylicMethodCalls.clear();
    await DesktopWindowController.instance.syncWindowsAcrylicBrightness(
      Brightness.light,
    );

    expect(acrylicMethodCalls, hasLength(1));
    expect(acrylicMethodCalls.single.method, 'SetEffect');
    expect(
      acrylicMethodCalls.single.arguments,
      containsPair('effect', WindowEffect.acrylic.index),
    );
    expect(acrylicMethodCalls.single.arguments, containsPair('dark', false));
  });

  test('does not apply Windows acrylic on another platform', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;

    await DesktopWindowController.instance.syncWindowsAcrylicBrightness(
      Brightness.dark,
    );

    expect(acrylicMethodCalls, isEmpty);
  });

  test('minimizes to tray without hiding the Windows window', () async {
    await DesktopWindowController.instance.minimizeToTray();
    await DesktopWindowController.instance.showFromTray();

    expect(windowMethodCalls.map((call) => call.method), [
      'setSkipTaskbar',
      'minimize',
      'setSkipTaskbar',
      'restore',
      'focus',
    ]);
    expect(
      windowMethodCalls.first.arguments,
      containsPair('isSkipTaskbar', true),
    );
    expect(
      windowMethodCalls[2].arguments,
      containsPair('isSkipTaskbar', false),
    );
  });

  test('restores the taskbar entry when minimizing fails', () async {
    failMinimize = true;

    await expectLater(
      DesktopWindowController.instance.minimizeToTray(),
      throwsA(isA<PlatformException>()),
    );

    expect(windowMethodCalls.map((call) => call.method), [
      'setSkipTaskbar',
      'minimize',
      'setSkipTaskbar',
    ]);
    expect(
      windowMethodCalls.last.arguments,
      containsPair('isSkipTaskbar', false),
    );
  });

  test('uses hide and show outside Windows', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;

    await DesktopWindowController.instance.minimizeToTray();
    await DesktopWindowController.instance.showFromTray();

    expect(windowMethodCalls.map((call) => call.method), [
      'hide',
      'isMinimized',
      'show',
      'focus',
    ]);
  });
}
