// Visual tokens shared by the local drawing register and the field workbench.
import 'package:material_ui/material_ui.dart';

abstract final class FieldColors {
  static const ink = Color(0xff172e3c);
  static const accent = Color(0xff17528a);
  static const accentContainer = Color(0xffdceaf8);
  static const secondaryInk = Color(0xff435b68);
  static const paper = Color(0xfff5f7f9);
  static const surface = Color(0xffffffff);
  static const outline = Color(0xff71838d);
  static const divider = Color(0xffcad5dc);
  static const error = Color(0xff9f2c25);
}

const inspectorTextFallback = <String>['InspectorFallback'];

ThemeData inspectionTheme() {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: FieldColors.accent,
        brightness: Brightness.light,
      ).copyWith(
        primary: FieldColors.accent,
        onPrimary: Colors.white,
        primaryContainer: FieldColors.accentContainer,
        onPrimaryContainer: const Color(0xff0e3559),
        secondary: FieldColors.secondaryInk,
        surface: FieldColors.surface,
        onSurface: FieldColors.ink,
        onSurfaceVariant: FieldColors.secondaryInk,
        surfaceContainerLowest: FieldColors.surface,
        surfaceContainerLow: FieldColors.paper,
        surfaceContainer: const Color(0xffedf2f5),
        surfaceContainerHigh: const Color(0xffe5ecef),
        surfaceContainerHighest: const Color(0xffdce5e9),
        outline: FieldColors.outline,
        outlineVariant: FieldColors.divider,
        error: FieldColors.error,
      );
  final base = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    // Keep the platform's Material typography for supported glyphs while using
    // the app-owned, offline-cached font for (e.g.) Arabic notes and filenames.
    fontFamilyFallback: inspectorTextFallback,
  );
  final text = base.textTheme.apply(
    bodyColor: FieldColors.ink,
    displayColor: FieldColors.ink,
  );
  final type = text.copyWith(
    headlineMedium: text.headlineMedium?.copyWith(
      fontWeight: FontWeight.w600,
      letterSpacing: -0.8,
    ),
    headlineSmall: text.headlineSmall?.copyWith(
      fontWeight: FontWeight.w600,
      letterSpacing: -0.45,
    ),
    titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w600),
    titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
    labelLarge: text.labelLarge?.copyWith(
      fontWeight: FontWeight.w600,
      letterSpacing: 0.1,
    ),
  );
  const controlShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(8)),
  );
  const dialogShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(16)),
  );
  const fieldOutline = OutlineInputBorder(
    borderRadius: BorderRadius.all(Radius.circular(8)),
    borderSide: BorderSide(color: FieldColors.outline),
  );
  return base.copyWith(
    textTheme: type,
    scaffoldBackgroundColor: FieldColors.paper,
    dividerTheme: const DividerThemeData(
      thickness: 1,
      space: 1,
      color: FieldColors.divider,
    ),
    appBarTheme: AppBarThemeData(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleSpacing: 16,
      titleTextStyle: type.titleLarge,
      shape: const Border(bottom: BorderSide(color: FieldColors.divider)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        shape: controlShape,
        textStyle: type.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: controlShape,
        textStyle: type.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: controlShape,
        textStyle: type.labelLarge,
      ),
    ),
    inputDecorationTheme: const InputDecorationThemeData(
      filled: true,
      fillColor: FieldColors.surface,
      border: fieldOutline,
      enabledBorder: fieldOutline,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(8)),
        borderSide: BorderSide(color: FieldColors.accent, width: 2),
      ),
      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: FieldColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      dragHandleColor: FieldColors.outline,
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: FieldColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: dialogShape,
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: FieldColors.ink,
      contentTextStyle: TextStyle(
        color: Colors.white,
        fontSize: 14,
        fontFamilyFallback: inspectorTextFallback,
      ),
      actionTextColor: Color(0xffc7e3ff),
      behavior: SnackBarBehavior.floating,
      shape: controlShape,
    ),
  );
}

/// The drawing frame and the point of observation form a single, compact mark.
/// The adjacent product name provides the accessible label.
class InspectorMark extends StatelessWidget {
  const InspectorMark({super.key, this.size = 32});
  final double size;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox.square(
      dimension: size,
      child: const CustomPaint(painter: _MarkPainter()),
    ),
  );
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 100, size.height / 100);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 100, 100),
        const Radius.circular(18),
      ),
      Paint()..color = FieldColors.accent,
    );
    final wall = Paint()
      ..color = const Color(0xffb9d9eb)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.square
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(68, 23)
        ..lineTo(23, 23)
        ..lineTo(23, 76)
        ..lineTo(46, 76)
        ..moveTo(23, 54)
        ..lineTo(39, 54),
      wall,
    );
    canvas.drawPath(
      Path()
        ..moveTo(65, 79)
        ..cubicTo(60, 72, 45, 57, 45, 47)
        ..cubicTo(45, 35, 54, 28, 65, 28)
        ..cubicTo(76, 28, 85, 35, 85, 47)
        ..cubicTo(85, 57, 70, 72, 65, 79)
        ..close(),
      Paint()..color = Colors.white,
    );
    canvas.drawCircle(
      const Offset(65, 47),
      7.5,
      Paint()..color = FieldColors.accent,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter oldDelegate) => false;
}
