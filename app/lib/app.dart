import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/sign_in_page.dart';
import 'package:modulo/shell/adaptive_shell.dart';

class ModuloApp extends StatelessWidget {
  const ModuloApp({super.key});

  static const _seed = Color(0xFF5B5BD6);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Modulo',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: _seed, brightness: Brightness.light),
      darkTheme: ThemeData(colorSchemeSeed: _seed, brightness: Brightness.dark),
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
          // Restoring a saved sign-in at start-up.
          loading: () =>
              const Scaffold(body: Center(child: CircularProgressIndicator())),
          error: (error, _) => SignInPage(restoreError: error),
          data: (session) =>
              session == null ? const SignInPage() : const AdaptiveShell(),
        );
  }
}
