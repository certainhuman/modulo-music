import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/sign_in_page.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/app_shortcuts.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/widgets/wheel_glide.dart';
import 'package:modulo/widgets/wordmark.dart';

/// The system's navigation bar, where a phone has one with buttons, is
/// whatever the app has at the foot of its screen, with the system's
/// buttons light on it, rather than a strip of the system's own color.
/// The app is drawn behind it (see [drawBehindSystemBars]), and every
/// screen keeps what can be pressed clear of it.
const _systemBars = SystemUiOverlayStyle(
  systemNavigationBarColor: Colors.transparent,
  systemNavigationBarDividerColor: Colors.transparent,
  systemNavigationBarIconBrightness: Brightness.light,
  // Android otherwise puts a veil of its own behind the buttons.
  systemNavigationBarContrastEnforced: false,
);

/// Has the app drawn from edge to edge of the screen, behind the system's
/// bars, as newer Androids do in any case: called once as the app starts.
Future<void> drawBehindSystemBars() =>
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

class ModuloApp extends StatefulWidget {
  const ModuloApp({super.key});

  @override
  State<ModuloApp> createState() => _ModuloAppState();
}

class _ModuloAppState extends State<ModuloApp> {
  // Built once: the theme never changes while the app runs.
  static final _theme = moduloTheme();

  final _navigator = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Modulo',
      debugShowCheckedModeBanner: false,
      // Dark only, whatever the system prefers: covers carry the color.
      theme: _theme,
      darkTheme: _theme,
      themeMode: ThemeMode.dark,
      // A mouse wheel glides every list rather than jump it.
      scrollBehavior: const GlidingScrollBehavior(),
      navigatorKey: _navigator,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: _systemBars,
        child: WindowFrame(
          child: AppShortcuts(navigatorKey: _navigator, child: child!),
        ),
      ),
      home: const _Gate(),
    );
  }
}

/// Shows the app to someone who is signed in, and the sign-in page to
/// everyone else.
class _Gate extends ConsumerWidget {
  const _Gate();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref
        .watch(sessionProvider)
        .when(
          // Restoring a saved sign-in at start-up, which is quick.
          loading: () => const Scaffold(
            body: Center(child: ExcludeSemantics(child: Wordmark(size: 40))),
          ),
          error: (error, _) => SignInPage(restoreError: error),
          data: (session) =>
              session == null ? const SignInPage() : const AdaptiveShell(),
        );
  }
}
