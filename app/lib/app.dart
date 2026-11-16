import 'package:material_ui/material_ui.dart';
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
      home: const AdaptiveShell(),
    );
  }
}
