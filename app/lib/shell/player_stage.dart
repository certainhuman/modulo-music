import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/player_showing.dart';

/// Whether the full player in a wide window has the lyrics beside its
/// cover, as left on this device.
class StageLyrics extends Notifier<bool> {
  static const _key = 'player_lyrics';

  @override
  bool build() => ref.read(sharedPreferencesProvider).getBool(_key) ?? true;

  void show(bool shown) {
    state = shown;
    unawaited(ref.read(sharedPreferencesProvider).setBool(_key, shown));
  }
}

final stageLyricsProvider = NotifierProvider<StageLyrics, bool>(
  StageLyrics.new,
);

/// What the panel at the right of the full player in a wide window holds.
enum StageSide { queue, devices, party }

/// What that panel holds, if it is there: what is up next, the devices or
/// the listen party, for as long as one is asked for.
StageSide? stageSide(PlayerShowing showing) => switch (showing) {
  PlayerShowing.queue => StageSide.queue,
  PlayerShowing.devices => StageSide.devices,
  PlayerShowing.party => StageSide.party,
  PlayerShowing.cover || PlayerShowing.lyrics => null,
};

/// The full player in a wide window, for the widgets in it: what its
/// buttons do and say. See `DesktopPlayer`.
class PlayerStage extends InheritedWidget {
  const PlayerStage({
    super.key,
    required this.onClose,
    required this.lyricsNote,
    required super.child,
  });

  /// Closes the player.
  final VoidCallback onClose;

  /// Why what is playing has no lyrics to show, in a few words; `null`
  /// where it has.
  final String? lyricsNote;

  static PlayerStage? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PlayerStage>();

  @override
  bool updateShouldNotify(PlayerStage old) => lyricsNote != old.lyricsNote;
}

/// Whether the window's own buttons are out of sight: with the controls of
/// the full player in a wide window, once the pointer rests.
class WindowButtonsAway extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool away) {
    if (ref.mounted && state != away) state = away;
  }
}

final windowButtonsAwayProvider = NotifierProvider<WindowButtonsAway, bool>(
  WindowButtonsAway.new,
);
