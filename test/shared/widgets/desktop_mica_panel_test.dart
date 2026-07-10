import 'package:Kelivo/shared/widgets/desktop_mica_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const windowManagerChannel = MethodChannel('window_manager');
  var focused = true;

  setUp(() {
    focused = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowManagerChannel, (call) async {
          if (call.method == 'isFocused') return focused;
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowManagerChannel, null);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'uses a clearly translucent active background in ${brightness.name} mode',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: const DesktopMicaPanel(child: SizedBox.expand()),
          ),
        );
        await tester.pump();

        final color = _panelColor(tester);
        expect(color.a, lessThanOrEqualTo(0.57));
      },
    );
  }

  testWidgets('keeps the inactive background opaque', (tester) async {
    focused = false;

    await tester.pumpWidget(
      MaterialApp(home: const DesktopMicaPanel(child: SizedBox.expand())),
    );
    await tester.pumpAndSettle();

    expect(_panelColor(tester).a, 1);
  });
}

Color _panelColor(WidgetTester tester) {
  final container = tester.widget<AnimatedContainer>(
    find.byType(AnimatedContainer),
  );
  final decoration = container.decoration! as BoxDecoration;
  return decoration.color!;
}
