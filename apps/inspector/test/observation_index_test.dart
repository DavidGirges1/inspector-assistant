import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:inspector_assistant/observation_index.dart';
import 'package:inspector_assistant/store.dart';

void main() {
  testWidgets('finds the original pin by text, stable number or page', (
    tester,
  ) async {
    const pins = <Pin>[
      (id: 'door', number: 1, page: 7, x: .1, y: .5, note: 'Door frame'),
      (id: 'window', number: 2, page: 2, x: .4, y: .3, note: 'Window seal'),
      (id: 'photo', number: 3, page: 2, x: .3, y: .9, note: ''),
    ];
    late Pin? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                selected = await showModalBottomSheet<Pin>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => const ObservationIndex(pins: pins),
                );
              },
              child: const Text('Open list'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open list'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Page 2');
    await tester.pumpAndSettle();
    expect(find.text('Window seal'), findsOneWidget);
    expect(find.text('Photos only'), findsOneWidget);
    expect(find.text('Door frame'), findsNothing);
    await tester.enterText(find.byType(TextField), 'frame');
    await tester.pumpAndSettle();
    expect(find.text('Door frame'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '#2');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Window seal'));
    await tester.pumpAndSettle();
    expect(selected?.id, 'window');
  });
}
