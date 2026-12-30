import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/main.dart';
import 'package:inspector_assistant/store.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const first = (
    id: 'first',
    page: 1,
    x: .4,
    y: .25,
    number: 1,
    note: 'First observation',
  );
  const second = (
    id: 'second',
    page: 1,
    x: .42,
    y: .25,
    number: 12,
    note: 'Nearby observation',
  );
  const edge = (
    id: 'edge',
    page: 1,
    x: .97,
    y: .95,
    number: 123,
    note: 'Edge observation',
  );
  final List<Pin> pins = [first, second, edge];

  testWidgets('every selected marker remains circular and exactly anchored', (
    tester,
  ) async {
    for (final size in [const Size(360, 240), const Size(620, 400)]) {
      for (final selected in <String?>[null, 'first', 'second', 'edge']) {
        await tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox.fromSize(
                size: size,
                child: DrawingPinMarkers(
                  pageSize: size,
                  pins: pins,
                  selectedId: selected,
                ),
              ),
            ),
          ),
        );
        for (final pin in pins) {
          final marker = find.byKey(ValueKey('drawing-marker-${pin.id}'));
          expect(
            tester.getCenter(marker),
            Offset(pin.x * size.width, pin.y * size.height),
          );
          expect(tester.getSize(marker), const Size.square(40));
          final decorations = tester
              .widgetList<Container>(
                find.descendant(of: marker, matching: find.byType(Container)),
              )
              .map((w) => w.decoration! as BoxDecoration)
              .toList();
          expect(decorations.length, pin.id == selected ? 2 : 1);
          expect(decorations.every((d) => d.shape == BoxShape.circle), isTrue);
          final core = tester.getSize(
            find.descendant(of: marker, matching: find.byType(Container)).last,
          );
          expect(core, const Size.square(32));
          expect(
            find.descendant(of: marker, matching: find.text('${pin.number}')),
            findsOneWidget,
          );
        }
        // The selected marker is painted last without moving its anchor or
        // mutating the canonical pin list (including two overlapping centers).
        final layer = tester.widget<Stack>(
          find
              .descendant(
                of: find.byType(DrawingPinMarkers),
                matching: find.byType(Stack),
              )
              .first,
        );
        if (selected != null) {
          expect(layer.children.last.key, ValueKey('drawing-marker-$selected'));
        }
        expect(pins.map((p) => p.id), ['first', 'second', 'edge']);
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets(
    'drawing marker layer never receives or steals taps at overlaps',
    (tester) async {
      var taps = 0;
      const size = Size(360, 240);
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox.fromSize(
              size: size,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => taps++,
                  ),
                  DrawingPinMarkers(
                    pageSize: size,
                    pins: pins,
                    selectedId: first.id,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tapAt(const Offset(150, 60));
      await tester.pump();
      expect(taps, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
