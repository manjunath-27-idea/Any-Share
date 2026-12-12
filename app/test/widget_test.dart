import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peershare_app/app_controller.dart';
import 'package:peershare_app/main.dart';
import 'package:peershare_app/screens/home_screen.dart';
import 'package:peershare_app/util/format.dart';

void main() {
  test('format helpers render human-readable values', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1024), '1.0 KB');
    expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
    expect(relativeTime(null), 'never');
    expect(relativeTime(DateTime.now().millisecondsSinceEpoch), 'just now');
    expect(formatDuration(const Duration(seconds: 42)), '42s');
    expect(formatDuration(const Duration(minutes: 3)), '3m');
  });

  testWidgets('home shell shows the startup state before initialization', (
    tester,
  ) async {
    final controller = AppController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      AppScope(
        controller: controller,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();
    expect(find.text('Starting local service…'), findsOneWidget);
    expect(find.text('Any-Share'), findsOneWidget);
  });
}
