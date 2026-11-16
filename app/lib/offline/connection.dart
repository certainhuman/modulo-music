import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether the server answered the last time the app asked it for something
/// it could otherwise serve from what is saved. While this is `false` the
/// app is offline: it shows saved data and plays saved audio.
class Online extends Notifier<bool> {
  @override
  bool build() => true;

  void set({required bool online}) {
    if (state != online) state = online;
  }
}

final onlineProvider = NotifierProvider<Online, bool>(Online.new);
