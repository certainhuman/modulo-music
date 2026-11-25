import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/theme/typography.dart';

/// What Modulo's screens need beyond Material's colour roles.
@immutable
class ModuloColors extends ThemeExtension<ModuloColors> {
  const ModuloColors({
    this.canvas = Palette.canvas,
    this.panel = Palette.panel,
    this.raised = Palette.raised,
    this.hover = Palette.hover,
    this.selected = Palette.selected,
    this.textSecondary = Palette.textSecondary,
    this.textMuted = Palette.textMuted,
    this.accent = Palette.accent,
    this.onAccent = Palette.onAccent,
  });

  final Color canvas;
  final Color panel;
  final Color raised;
  final Color hover;
  final Color selected;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color onAccent;

  static ModuloColors of(BuildContext context) =>
      Theme.of(context).extension<ModuloColors>() ?? const ModuloColors();

  @override
  ModuloColors copyWith({Color? accent, Color? onAccent}) => ModuloColors(
    canvas: canvas,
    panel: panel,
    raised: raised,
    hover: hover,
    selected: selected,
    textSecondary: textSecondary,
    textMuted: textMuted,
    accent: accent ?? this.accent,
    onAccent: onAccent ?? this.onAccent,
  );

  @override
  ModuloColors lerp(ModuloColors? other, double t) {
    if (other == null) return this;
    return ModuloColors(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      panel: Color.lerp(panel, other.panel, t)!,
      raised: Color.lerp(raised, other.raised, t)!,
      hover: Color.lerp(hover, other.hover, t)!,
      selected: Color.lerp(selected, other.selected, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
    );
  }
}

/// A ring around whatever has the keyboard's focus, so it can be seen
/// where Tab has got to; [otherwise], if anything, the rest of the time.
WidgetStateProperty<BorderSide?> focusRing([BorderSide? otherwise]) =>
    WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? const BorderSide(color: Palette.text, width: 2)
          : otherwise,
    );

/// For a button that deletes something for good: in the colour of danger.
ButtonStyle dangerButton(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return FilledButton.styleFrom(
    backgroundColor: scheme.error,
    foregroundColor: scheme.onError,
  );
}

/// Modulo's one theme: dark, quiet chrome, with colour from the music.
ThemeData moduloTheme() {
  final text = moduloTextTheme();
  const scheme = ColorScheme(
    brightness: Brightness.dark,
    primary: Palette.accent,
    onPrimary: Palette.onAccent,
    primaryContainer: Color(0xFF3D2E0B),
    onPrimaryContainer: Color(0xFFFFDFA3),
    secondary: Palette.text,
    onSecondary: Palette.panel,
    secondaryContainer: Palette.selected,
    onSecondaryContainer: Palette.text,
    tertiary: Color(0xFF9BD1C3),
    onTertiary: Color(0xFF00201A),
    tertiaryContainer: Color(0xFF3A2F14),
    onTertiaryContainer: Color(0xFFFFE2A8),
    error: Palette.danger,
    onError: Palette.onDanger,
    errorContainer: Color(0xFF4A1520),
    onErrorContainer: Color(0xFFFFD9DC),
    surface: Palette.panel,
    onSurface: Palette.text,
    onSurfaceVariant: Palette.textSecondary,
    surfaceDim: Palette.canvas,
    surfaceBright: Palette.selected,
    surfaceContainerLowest: Palette.canvas,
    surfaceContainerLow: Color(0xFF161616),
    surfaceContainer: Palette.raised,
    surfaceContainerHigh: Palette.hover,
    surfaceContainerHighest: Palette.selected,
    outline: Color(0xFF6A6A6A),
    outlineVariant: Palette.line,
    inverseSurface: Palette.text,
    onInverseSurface: Palette.panel,
    inversePrimary: Color(0xFF7A5A12),
    shadow: Colors.black,
    scrim: Colors.black,
    // Material tints raised surfaces with the primary colour; Modulo's
    // surfaces stay neutral, so covers carry the colour.
    surfaceTint: Colors.transparent,
  );

  const pill = StadiumBorder();
  final label = text.labelLarge!;
  final rowTitle = text.titleSmall!;
  final meta = text.bodySmall!;
  const whiteWash = Color(0x14FFFFFF);

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    fontFamily: fontFamily,
    textTheme: text,
    scaffoldBackgroundColor: Palette.panel,
    canvasColor: Palette.panel,
    hoverColor: const Color(0x0FFFFFFF),
    focusColor: const Color(0x33FFFFFF),
    highlightColor: const Color(0x0AFFFFFF),
    splashColor: whiteWash,
    splashFactory: InkRipple.splashFactory,
    dividerColor: Palette.line,
    disabledColor: Palette.textMuted,
    visualDensity: VisualDensity.standard,
    extensions: const [ModuloColors()],
    appBarTheme: AppBarTheme(
      backgroundColor: Palette.panel,
      foregroundColor: Palette.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: text.titleLarge,
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: Palette.canvas,
      indicatorColor: Palette.selected,
      selectedIconTheme: const IconThemeData(color: Palette.text),
      unselectedIconTheme: const IconThemeData(color: Palette.textSecondary),
      selectedLabelTextStyle: label.copyWith(color: Palette.text),
      unselectedLabelTextStyle: label.copyWith(color: Palette.textSecondary),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Palette.canvas,
      surfaceTintColor: Colors.transparent,
      indicatorColor: Colors.transparent,
      height: 64,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => text.labelMedium!.copyWith(
          color: states.contains(WidgetState.selected)
              ? Palette.text
              : Palette.textSecondary,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 26,
          color: states.contains(WidgetState.selected)
              ? Palette.text
              : Palette.textSecondary,
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: pill,
        minimumSize: const Size(64, 44),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        textStyle: label,
      ).copyWith(side: focusRing()),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: pill,
        foregroundColor: Palette.text,
        minimumSize: const Size(64, 40),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        textStyle: label,
      ).copyWith(side: focusRing(const BorderSide(color: Color(0xFF7A7A7A)))),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: pill,
        foregroundColor: Palette.text,
        textStyle: label,
      ).copyWith(side: focusRing()),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: Palette.textSecondary,
        hoverColor: const Color(0x14FFFFFF),
        highlightColor: const Color(0x1FFFFFFF),
      ).copyWith(side: focusRing()),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: Palette.textSecondary,
      textColor: Palette.text,
      selectedColor: Palette.accent,
      titleTextStyle: rowTitle,
      subtitleTextStyle: meta,
      leadingAndTrailingTextStyle: meta.copyWith(fontFeatures: tabularFigures),
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.lg),
      minVerticalPadding: 6,
      horizontalTitleGap: Space.md,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.cover),
      ),
    ),
    chipTheme: ChipThemeData(
      color: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? Palette.text
            : states.contains(WidgetState.hovered)
            ? const Color(0xFF333333)
            : Palette.selected,
      ),
      // Chips look up the state of their label's colour, but not of its
      // whole style.
      labelStyle: text.labelMedium!.copyWith(
        fontSize: 13,
        color: WidgetStateColor.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Palette.panel
              : Palette.text,
        ),
      ),
      side: WidgetStateBorderSide.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? const BorderSide(color: Palette.accent, width: 2)
            : BorderSide.none,
      ),
      shape: pill,
      showCheckmark: false,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: Palette.text,
        selectedForegroundColor: Palette.panel,
        foregroundColor: Palette.text,
        side: const BorderSide(color: Palette.line),
        textStyle: text.labelMedium!.copyWith(fontSize: 13),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: Palette.menu,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.cover),
      ),
      textStyle: text.bodyMedium!.copyWith(fontWeight: FontWeight.w500),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => text.bodyMedium!.copyWith(
          fontWeight: FontWeight.w500,
          color: states.contains(WidgetState.disabled)
              ? Palette.textMuted
              : Palette.text,
        ),
      ),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: const WidgetStatePropertyAll(Palette.menu),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Radii.cover),
          ),
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      // Swiped off to either side, as Android's own are.
      dismissDirection: DismissDirection.horizontal,
      backgroundColor: Palette.text,
      contentTextStyle: text.bodyMedium!.copyWith(
        color: Palette.panel,
        fontWeight: FontWeight.w500,
      ),
      actionTextColor: const Color(0xFF6B4700),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.card),
      ),
      insetPadding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Palette.menu,
      modalBackgroundColor: Palette.menu,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: Color(0xFF6A6A6A),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Palette.menu,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.sheet),
      ),
      titleTextStyle: text.titleLarge,
      contentTextStyle: text.bodyMedium!.copyWith(color: Palette.textSecondary),
      actionsPadding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
      barrierColor: const Color(0xB3000000),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: const Color(0xFF3A3A3A),
        borderRadius: BorderRadius.circular(4),
      ),
      textStyle: text.labelMedium!.copyWith(color: Palette.text),
      waitDuration: const Duration(milliseconds: 400),
    ),
    sliderTheme: const SliderThemeData(
      trackHeight: 4,
      activeTrackColor: Palette.text,
      inactiveTrackColor: Color(0xFF4D4D4D),
      thumbColor: Palette.text,
      overlayColor: Color(0x1FFFFFFF),
      disabledActiveTrackColor: Color(0xFF5A5A5A),
      disabledInactiveTrackColor: Color(0xFF333333),
      disabledThumbColor: Color(0xFF5A5A5A),
      trackShape: RoundedRectSliderTrackShape(),
      thumbShape: RoundSliderThumbShape(
        enabledThumbRadius: 6,
        elevation: 0,
        pressedElevation: 0,
      ),
      overlayShape: RoundSliderOverlayShape(overlayRadius: 14),
      showValueIndicator: ShowValueIndicator.never,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? Palette.onAccent
            : Palette.textSecondary,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? Palette.accent
            : const Color(0xFF3A3A3A),
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: Palette.hover,
      hoverColor: const Color(0xFF2A2A2A),
      hintStyle: text.bodyMedium!.copyWith(color: Palette.textMuted),
      labelStyle: text.bodyMedium!.copyWith(color: Palette.textSecondary),
      prefixIconColor: Palette.textSecondary,
      suffixIconColor: Palette.textSecondary,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: Space.lg,
        vertical: 14,
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Radii.card),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Radii.card),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Radii.card),
        borderSide: const BorderSide(color: Palette.text, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Radii.card),
        borderSide: const BorderSide(color: Palette.danger),
      ),
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: Palette.text,
      selectionColor: Color(0x66F2B544),
      selectionHandleColor: Palette.accent,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.dragged)
            ? const Color(0x99FFFFFF)
            : const Color(0x4DFFFFFF),
      ),
      radius: const Radius.circular(4),
      thickness: const WidgetStatePropertyAll(8),
    ),
    dividerTheme: const DividerThemeData(
      color: Palette.line,
      thickness: 1,
      space: 1,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Palette.text,
      linearTrackColor: Color(0xFF3A3A3A),
      circularTrackColor: Colors.transparent,
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: Palette.text,
      unselectedLabelColor: Palette.textSecondary,
      indicatorColor: Palette.text,
      dividerColor: Colors.transparent,
      labelStyle: label,
      unselectedLabelStyle: label,
      overlayColor: const WidgetStatePropertyAll(Color(0x0FFFFFFF)),
    ),
    cardTheme: CardThemeData(
      color: Palette.raised,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.card),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? Palette.accent
            : Colors.transparent,
      ),
      checkColor: const WidgetStatePropertyAll(Palette.onAccent),
    ),
    iconTheme: const IconThemeData(color: Palette.text),
  );
}
