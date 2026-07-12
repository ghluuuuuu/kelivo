import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:Kelivo/shared/widgets/mermaid_bridge_stub.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _sendWindowsWebMessage(
  String channel,
  Map<String, Object?> message,
) {
  final event = <String, Object?>{
    'type': 'webMessageReceived',
    'value': jsonEncode(jsonEncode(message)),
  };
  return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        channel,
        const StandardMethodCodec().encodeSuccessEnvelope(event),
        (_) {},
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Windows Mermaid normalizes non-ASCII ER identifiers', (
    tester,
  ) async {
    if (!Platform.isWindows) return;

    const pluginChannel = MethodChannel('io.jns.webview.win');
    const controllerChannel = MethodChannel('io.jns.webview.win/40');
    const eventChannel = MethodChannel('io.jns.webview.win/40/events');
    const pathProviderChannel = MethodChannel(
      'plugins.flutter.io/path_provider',
    );
    String? loadedHtml;
    final controllerMethods = <String>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pluginChannel, (call) async {
          if (call.method == 'initialize') {
            return <String, dynamic>{'textureId': 40};
          }
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(controllerChannel, (call) async {
          controllerMethods.add(call.method);
          if (call.method == 'loadUrl') {
            final path = Uri.parse(call.arguments as String).toFilePath();
            loadedHtml = File(path).readAsStringSync();
          }
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(eventChannel, (_) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
          if (call.method == 'getTemporaryDirectory') {
            return Directory.systemTemp.path;
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pluginChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(controllerChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(eventChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, null);
    });

    const code = '''
erDiagram
  项目 ||--o{ 工作流定义 : "定义"
  ACCOUNT ||--o{ 项目 : "owns"
  "已引用实体" ||--|| ACCOUNT : "keeps"
  含%号 ||--|| 项目 : "invalid stays visible"
  项目 {
    string 中文属性
    uuid 主键
    varchar 租户编码
    string 中文说明 "existing comment"
    string account_id PK "existing comment"
  }
''';
    final handle = createMermaidView(code, false)!;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: handle.widget)));
    for (var i = 0; i < 40 && loadedHtml == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }

    expect(
      loadedHtml,
      isNotNull,
      reason: 'Windows WebView calls: $controllerMethods',
    );
    expect(loadedHtml, contains('"项目" ||--o{ "工作流定义" : "定义"'));
    expect(loadedHtml, contains('ACCOUNT ||--o{ "项目" : "owns"'));
    expect(loadedHtml, contains('"已引用实体" ||--|| ACCOUNT : "keeps"'));
    expect(loadedHtml, contains('含%号 ||--|| "项目" : "invalid stays visible"'));
    expect(
      loadedHtml,
      contains(
        '"项目" {\n'
        '    string field_1 "中文属性"\n'
        '    uuid field_2 "主键"\n'
        '    varchar field_3 "租户编码"\n'
        '    string field_4 "中文说明 | existing comment"\n'
        '    string account_id PK "existing comment"',
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Windows Mermaid export cancels safely when disposed during initialization',
    (tester) async {
      if (!Platform.isWindows) return;

      const pluginChannel = MethodChannel('io.jns.webview.win');
      const controllerChannel = MethodChannel('io.jns.webview.win/41');
      const eventChannel = MethodChannel('io.jns.webview.win/41/events');
      final initialization = Completer<Map<String, dynamic>>();
      final controllerMethods = <String>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pluginChannel, (call) async {
            if (call.method == 'initialize') return initialization.future;
            return null;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(controllerChannel, (call) async {
            controllerMethods.add(call.method);
            return null;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(eventChannel, (_) async => null);
      addTearDown(() {
        if (!initialization.isCompleted) {
          initialization.complete(<String, dynamic>{'textureId': 41});
        }
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pluginChannel, null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(controllerChannel, null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(eventChannel, null);
      });

      final handle = createMermaidView('graph TD\nA-->B', false)!;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: handle.widget)));

      final export = handle.exportPngBytes!();
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      initialization.complete(<String, dynamic>{'textureId': 41});
      await tester.pump();
      await tester.pump(const Duration(seconds: 9));

      expect(await export, isNull);
      expect(controllerMethods, isNot(contains('executeScript')));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Windows Mermaid export cancels one in-flight script when disposed',
    (tester) async {
      if (!Platform.isWindows) return;

      const pluginChannel = MethodChannel('io.jns.webview.win');
      const controllerChannel = MethodChannel('io.jns.webview.win/42');
      const eventChannel = MethodChannel('io.jns.webview.win/42/events');
      final controllerMethods = <String>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pluginChannel, (call) async {
            if (call.method == 'initialize') {
              return <String, dynamic>{'textureId': 42};
            }
            return null;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(controllerChannel, (call) async {
            controllerMethods.add(call.method);
            return null;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(eventChannel, (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pluginChannel, null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(controllerChannel, null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(eventChannel, null);
      });

      final handle = createMermaidView('graph TD\nA-->B', false)!;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: handle.widget)));
      await tester.pump();

      final firstExport = handle.exportPngBytes!();
      final secondExport = handle.exportPngBytes!();
      await tester.pump();
      expect(
        controllerMethods.where((method) => method == 'executeScript'),
        isEmpty,
      );

      await _sendWindowsWebMessage(
        'io.jns.webview.win/42/events',
        <String, Object?>{'type': 'ready', 'generation': 1},
      );
      await tester.pump();
      expect(
        controllerMethods.where((method) => method == 'executeScript'),
        hasLength(1),
        reason: 'controller methods: $controllerMethods',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      expect(await firstExport, isNull);
      expect(await secondExport, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Windows Mermaid export waits for the current document', (
    tester,
  ) async {
    if (!Platform.isWindows) return;

    final previousDebugPrint = debugPrint;
    final logs = <String>[];
    debugPrint = (message, {wrapWidth}) {
      if (message != null) logs.add(message);
    };
    addTearDown(() => debugPrint = previousDebugPrint);

    const pluginChannel = MethodChannel('io.jns.webview.win');
    const controllerChannel = MethodChannel('io.jns.webview.win/43');
    const eventChannel = MethodChannel('io.jns.webview.win/43/events');
    final controllerMethods = <String>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pluginChannel, (call) async {
          if (call.method == 'initialize') {
            return <String, dynamic>{'textureId': 43};
          }
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(controllerChannel, (call) async {
          controllerMethods.add(call.method);
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(eventChannel, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pluginChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(controllerChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(eventChannel, null);
    });

    final handle = createMermaidView('graph TD\nA-->B', false)!;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: handle.widget)));
    await tester.pump();

    final export = handle.exportPngBytes!();
    await tester.pump();
    await _sendWindowsWebMessage(
      'io.jns.webview.win/43/events',
      <String, Object?>{'type': 'ready', 'generation': 0},
    );
    await tester.pump();
    expect(
      controllerMethods.where((method) => method == 'executeScript'),
      isEmpty,
    );

    await _sendWindowsWebMessage(
      'io.jns.webview.win/43/events',
      <String, Object?>{'type': 'ready', 'generation': 1},
    );
    await tester.pump();
    expect(
      controllerMethods.where((method) => method == 'executeScript'),
      hasLength(1),
    );

    await _sendWindowsWebMessage(
      'io.jns.webview.win/43/events',
      <String, Object?>{'type': 'export', 'generation': 1, 'data': 'AQID'},
    );
    await tester.pump();

    expect(await export, <int>[1, 2, 3]);

    final failedExport = handle.exportPngBytes!();
    await tester.pump();
    await _sendWindowsWebMessage(
      'io.jns.webview.win/43/events',
      <String, Object?>{
        'type': 'export',
        'generation': 1,
        'data': '',
        'error': 'svg_missing',
      },
    );
    await tester.pump();

    expect(await failedExport, isNull);
    expect(
      logs,
      contains(
        predicate<String>(
          (log) =>
              log.contains('svg_missing') &&
              log.contains('codeHash=') &&
              log.contains('chars=14'),
        ),
      ),
    );

    final parseFailure = handle.exportPngBytes!();
    final parseFailureExpectation = expectLater(
      parseFailure,
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('Parse error on line 2'),
        ),
      ),
    );
    await tester.pump();
    await _sendWindowsWebMessage(
      'io.jns.webview.win/43/events',
      <String, Object?>{
        'type': 'export',
        'generation': 1,
        'data': '',
        'error': 'mermaid_render_error:Parse error on line 2',
      },
    );
    await tester.pump();
    await parseFailureExpectation;
    expect(
      logs,
      contains(
        predicate<String>(
          (log) =>
              log.contains('Mermaid parse failed') &&
              log.contains('Parse error on line 2'),
        ),
      ),
    );
    debugPrint = previousDebugPrint;
    expect(tester.takeException(), isNull);
  });
}
