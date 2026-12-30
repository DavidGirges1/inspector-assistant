import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/main.dart';
import 'package:inspector_assistant/observation_index.dart';
import 'package:inspector_assistant/store.dart';
import 'package:material_ui/material_ui.dart';

const samplePins = <Pin>[
  (id: 'east', number: 10, page: 2, x: .5, y: .2, note: 'East opening'),
  (id: 'north', number: 2, page: 1, x: .3, y: .9, note: 'North frame'),
  (id: 'photo', number: 9, page: 1, x: .1, y: .1, note: ''),
];

void main() {
  testWidgets(
    'the wide register opens the real pin in place and retains search',
    (tester) async {
      Pin? selected;
      var placed = 0;
      final query = TextEditingController();
      addTearDown(query.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: ObservationIndex(
                pins: samplePins,
                inPane: true,
                searchController: query,
                selectedId: 'north',
                onSelected: (p) => selected = p,
                onPlace: () => placed++,
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getTopLeft(find.text('Page 1')).dy,
        lessThan(tester.getTopLeft(find.text('Page 2')).dy),
      );
      expect(find.text('Photos only'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '#10');
      await tester.pump();
      await tester.tap(find.text('East opening'));
      await tester.pump();
      expect(selected?.id, 'east');
      expect(query.text, '#10');
      expect(find.text('Observations'), findsOneWidget);
      expect(find.text('Page 1'), findsNothing);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump();
      expect(query.text, isEmpty);
      await tester.tap(find.byTooltip('Place observation by coordinates'));
      expect(placed, 1);
    },
  );

  testWidgets(
    'a short phone register leaves drawing space and stays still during search',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showModalBottomSheet<Pin>(
                  context: context,
                  showDragHandle: true,
                  isScrollControlled: true,
                  builder: (_) => const ObservationIndex(pins: samplePins),
                ),
                child: const Text('Open register'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open register'));
      await tester.pumpAndSettle();
      final short = tester.getRect(find.byType(CustomScrollView));
      expect(short.top, greaterThan(300));
      expect(
        short.bottom - tester.getRect(find.text('East opening')).bottom,
        lessThan(90),
      );
      await tester.enterText(find.byType(TextField), 'north');
      await tester.pump();
      expect(tester.getRect(find.byType(CustomScrollView)).top, short.top);
      expect(find.text('North frame'), findsOneWidget);
      expect(find.text('East opening'), findsNothing);
    },
  );

  testWidgets(
    'the short keyboard-open register preserves input without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final query = TextEditingController();
      addTearDown(query.dispose);
      Future<void> setInsets(double inset) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(320, 540),
                textScaler: const TextScaler.linear(1.7),
                viewInsets: EdgeInsets.only(bottom: inset),
              ),
              child: Scaffold(
                resizeToAvoidBottomInset: false,
                body: ObservationIndex(
                  pins: samplePins,
                  searchController: query,
                  onPlace: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await setInsets(0);
      await tester.enterText(find.byType(TextField), 'north');
      await setInsets(294);
      expect(
        tester.getRect(find.text('North frame')).bottom,
        lessThanOrEqualTo(540 - 294),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(query.text, 'north');
      expect(find.text('North frame'), findsOneWidget);
      expect(find.text('East opening'), findsNothing);
    },
  );

  testWidgets(
    'keyboard point placement rejects out-of-range positions and returns normalized coordinates',
    (tester) async {
      Offset? point;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  point = await showDialog<Offset>(
                    context: ctx,
                    builder: (_) => const DrawingPositionDialog(page: 7),
                  );
                },
                child: const Text('Place'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Place'));
      await tester.pumpAndSettle();
      expect(
        find.text('Page 7 · position from the top-left corner'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextFormField).first, '101');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Enter 0 to 100.'), findsOneWidget);
      expect(point, isNull);
      await tester.enterText(find.byType(TextFormField).first, '0');
      await tester.enterText(find.byType(TextFormField).last, '87,5');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(point, const Offset(0, .875));
    },
  );

  testWidgets(
    'page jumping accepts only existing pages without altering positions on Cancel',
    (tester) async {
      int? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showDialog<int>(
                    context: ctx,
                    builder: (_) =>
                        const DrawingPageDialog(current: 2, total: 4),
                  );
                },
                child: const Text('Jump'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Jump'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '5');
      await tester.tap(find.widgetWithText(FilledButton, 'Go to page'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a page from 1 to 4.'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      await tester.tap(find.text('Jump'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '4');
      await tester.tap(find.widgetWithText(FilledButton, 'Go to page'));
      await tester.pumpAndSettle();
      expect(result, 4);
    },
  );
}
