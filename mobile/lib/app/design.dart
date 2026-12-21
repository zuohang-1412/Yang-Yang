import 'package:material_ui/material_ui.dart';

abstract final class Leaf {
  static const ink = Color(0xFF203D33);
  static const soft = Color(0xFF566C62);
  static const green = Color(0xFF206B4C);
  static const canvas = Color(0xFFF6F8F3);
  static const line = Color(0xFFDFE8DE);
  static const mint = Color(0xFFE5F2E6);
  static const cream = Color(0xFFFCF0D8);
  static const ochre = Color(0xFF945420);
  static const sky = Color(0xFFE1F0F3);
  static const lake = Color(0xFF286173);
  static const blush = Color(0xFFFCE9E1);
  static const clay = Color(0xFFA34230);
  static const title = TextStyle(
    fontSize: 19,
    fontWeight: FontWeight.w700,
    height: 1.4,
    color: ink,
  );
  static const caption = TextStyle(fontSize: 14, height: 1.55, color: soft);
}

ThemeData yangTheme() {
  final colors = ColorScheme.fromSeed(seedColor: Leaf.green).copyWith(
    primary: Leaf.green,
    onPrimary: Colors.white,
    primaryContainer: Leaf.mint,
    onPrimaryContainer: Leaf.green,
    secondaryContainer: Leaf.mint,
    onSecondaryContainer: Leaf.green,
    surface: Colors.white,
    onSurface: Leaf.ink,
    surfaceContainerLow: Colors.white,
    surfaceContainerHighest: Leaf.mint,
    onSurfaceVariant: Leaf.soft,
    outlineVariant: Leaf.line,
    outline: const Color(0xFF97AEA0),
    error: Leaf.clay,
  );
  final base = ThemeData(colorScheme: colors);
  const action = TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w600,
    letterSpacing: 0,
    height: 1.35,
  );
  final round = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: BorderSide(color: color, width: width),
      );
  return base.copyWith(
    scaffoldBackgroundColor: Leaf.canvas,
    textTheme: base.textTheme.copyWith(
      bodyMedium: const TextStyle(fontSize: 16, height: 1.55, color: Leaf.ink),
      bodyLarge: const TextStyle(fontSize: 17, height: 1.5, color: Leaf.ink),
      bodySmall: Leaf.caption,
      titleLarge: Leaf.title.copyWith(fontSize: 22),
      titleMedium: Leaf.title.copyWith(fontSize: 17),
    ),
    appBarTheme: const AppBarThemeData(
      backgroundColor: Leaf.canvas,
      foregroundColor: Leaf.ink,
      centerTitle: true,
      titleTextStyle: Leaf.title,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    dividerTheme: const DividerThemeData(
      space: 26,
      thickness: 1,
      color: Leaf.line,
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 14),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(21),
        side: const BorderSide(color: Leaf.line),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        textStyle: action,
        minimumSize: const Size(80, 50),
        shape: round,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: Colors.white,
        minimumSize: const Size(72, 48),
        textStyle: action,
        shape: round,
        side: const BorderSide(color: Color(0xFFCFDFD3)),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(44, 44),
        shape: round,
        textStyle: action.copyWith(fontSize: 15),
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: Colors.white,
      border: border(Leaf.line),
      enabledBorder: border(const Color(0xFFCBDCCF)),
      focusedBorder: border(Leaf.green, 1.7),
      disabledBorder: border(Leaf.line),
      errorBorder: border(Leaf.clay),
      contentPadding: const EdgeInsets.symmetric(horizontal: 17, vertical: 17),
      labelStyle: const TextStyle(fontSize: 16, color: Leaf.soft),
      hintStyle: Leaf.caption,
      errorMaxLines: 4,
    ),
    expansionTileTheme: ExpansionTileThemeData(
      backgroundColor: Colors.white,
      collapsedBackgroundColor: Colors.white,
      shape: round,
      collapsedShape: round,
      childrenPadding: const EdgeInsets.fromLTRB(14, 4, 14, 16),
      iconColor: Leaf.green,
    ),
    chipTheme: const ChipThemeData(
      side: BorderSide(color: Leaf.line),
      backgroundColor: Colors.white,
      selectedColor: Leaf.mint,
      labelStyle: TextStyle(
        fontSize: 15,
        color: Leaf.ink,
        fontWeight: FontWeight.w500,
      ),
      showCheckmark: true,
      checkmarkColor: Leaf.green,
      shape: StadiumBorder(),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: Leaf.ink,
      behavior: SnackBarBehavior.floating,
      shape: round,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Leaf.canvas,
      showDragHandle: true,
    ),
  );
}

class Surface extends StatelessWidget {
  const Surface({
    required this.child,
    this.color = Colors.white,
    this.padding = 16,
    this.onTap,
    super.key,
  });
  final Widget child;
  final Color color;
  final double padding;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final content = Padding(padding: EdgeInsets.all(padding), child: child);
    return Material(
      color: color,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(21),
        side: color == Colors.white
            ? const BorderSide(color: Leaf.line)
            : BorderSide.none,
      ),
      child: onTap == null ? content : InkWell(onTap: onTap, child: content),
    );
  }
}

class Mark extends StatelessWidget {
  const Mark(
    this.icon, {
    this.tone = Leaf.green,
    this.tint = Leaf.mint,
    super.key,
  });
  final IconData icon;
  final Color tone, tint;
  @override
  Widget build(BuildContext context) => Container(
    width: 42,
    height: 42,
    decoration: BoxDecoration(
      color: tint,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Icon(icon, color: tone, size: 23),
  );
}

class Note extends StatelessWidget {
  const Note(
    this.icon,
    this.text, {
    this.title,
    this.tint = Leaf.mint,
    this.tone = Leaf.green,
    super.key,
  });
  final String? title;
  final String text;
  final Color tint, tone;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Surface(
      color: tint,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: tone, size: 23),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null) ...[
                  Semantics(
                    header: true,
                    child: Text(title!, style: Leaf.title),
                  ),
                  const SizedBox(height: 5),
                ],
                Text(
                  text,
                  style: Leaf.caption.copyWith(fontSize: 15, color: Leaf.ink),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class Section extends StatelessWidget {
  const Section(this.title, {this.trailing, super.key});
  final String title;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 10),
    child: Row(
      children: [
        Expanded(
          child: Semantics(header: true, child: Text(title, style: Leaf.title)),
        ),
        ?trailing,
      ],
    ),
  );
}

// 首页、家庭、个人空间复用评审稿中的矢量插画。文字独立排版，大字号时卡片自然增高。
class Landscape extends StatelessWidget {
  const Landscape({
    required this.child,
    this.asset = 'cottage',
    this.color = const Color(0xFFEDF4DF),
    super.key,
  });
  final String asset;
  final Widget child;
  final Color color;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(24),
    child: ColoredBox(
      color: color,
      child: Stack(
        children: [
          Positioned.fill(
            child: Image.asset(
              'assets/$asset.png',
              fit: BoxFit.cover,
              alignment: const Alignment(.26, 0),
              excludeFromSemantics: true,
            ),
          ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    color,
                    color.withValues(alpha: .96),
                    color.withValues(alpha: 0),
                  ],
                  stops: const [0, .33, .76],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(19, 19, 16, 19),
            child: child,
          ),
        ],
      ),
    ),
  );
}
