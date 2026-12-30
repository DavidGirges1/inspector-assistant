import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/inspection_theme.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('bundled fallback reaches display and editable text', (
    tester,
  ) async {
    // This checks the shipped configuration; the sealed-browser rehearsal is
    // separately required to demonstrate real offline glyph pixels.
    final theme = inspectionTheme();
    final bytes = await tester.runAsync(
      () => rootBundle.load('assets/report/DejaVuSans.ttf'),
    );
    expect(bytes!.lengthInBytes, greaterThan(100000));
    for (final style in [
      theme.textTheme.bodyMedium,
      theme.textTheme.titleMedium,
      theme.textTheme.labelLarge,
      theme.primaryTextTheme.bodyMedium,
      theme.appBarTheme.titleTextStyle,
      theme.snackBarTheme.contentTextStyle,
    ]) {
      expect(style!.fontFamilyFallback, contains('InspectorFallback'));
      expect(style.fontFamily, isNot('InspectorFallback'));
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: const Scaffold(
          body: TextField(
            decoration: InputDecoration(labelText: 'Observation'),
          ),
        ),
      ),
    );
    const note = 'ملاحظة الموقع';
    await tester.enterText(find.byType(TextField), note);
    final input = tester.widget<EditableText>(find.byType(EditableText));
    expect(input.controller.text, note);
    expect(input.style.fontFamilyFallback, contains('InspectorFallback'));
    expect(tester.takeException(), isNull);
  });
}
