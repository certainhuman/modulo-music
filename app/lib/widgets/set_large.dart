import 'package:flutter/widgets.dart';

/// Sets what is under it large, as a list is in the full player in a wide
/// window, where it is read from further away than a page is: its text
/// [by] as much again as usual, and with it what is drawn beside the text
/// and would look small next to it, such as a row's cover, a device's mark
/// or someone's picture, which ask [SetLarge.of] how large to be.
class SetLarge extends StatelessWidget {
  const SetLarge({super.key, required this.by, required this.child});

  /// How many times larger than usual: 1 is as usual.
  final double by;
  final Widget child;

  /// How many times larger than usual things are set around [context]; 1
  /// where they are not.
  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Large>()?.by ?? 1;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      // On top of how large the person has text set already.
      data: media.copyWith(
        textScaler: TextScaler.linear(media.textScaler.scale(by)),
      ),
      child: _Large(by: by, child: child),
    );
  }
}

class _Large extends InheritedWidget {
  const _Large({required this.by, required super.child});

  final double by;

  @override
  bool updateShouldNotify(_Large old) => by != old.by;
}
