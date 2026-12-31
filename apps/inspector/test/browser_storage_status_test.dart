import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/main.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> open(
    WidgetTester tester,
    Future<bool?> Function(bool) check,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BrowserStorageStatus(check: check)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('storage query never requests permission without a tap', (
    tester,
  ) async {
    final calls = <bool>[];
    await open(tester, (request) async {
      calls.add(request);
      return request;
    });
    expect(calls, [false]);
    await tester.tap(find.text('Request storage protection'));
    await tester.pumpAndSettle();
    expect(calls, [false, true]);
    expect(find.textContaining('This is not a backup'), findsOneWidget);
    expect(find.text('Request storage protection'), findsNothing);
  });

  testWidgets('a denial stays actionable without a repeated prompt', (
    tester,
  ) async {
    await open(tester, (_) async => false);
    await tester.tap(find.text('Request storage protection'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Protection was not granted'), findsOneWidget);
    expect(find.text('Request storage protection'), findsNothing);
  });

  testWidgets('unavailable storage APIs never claim protection', (
    tester,
  ) async {
    await open(tester, (_) async => null);
    expect(
      find.textContaining('cannot report storage protection'),
      findsOneWidget,
    );
    expect(find.text('Request storage protection'), findsNothing);
  });
}
