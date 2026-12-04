import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/player_showing.dart';

/// What the full player in a wide window, the stage, has beside its cover,
/// as left on this device: the lyrics, and what is up next.
class StageColumns {
  const StageColumns({required this.lyrics, required this.queue});

  final bool lyrics;
  final bool queue;
}

class StageColumnsNotifier extends Notifier<StageColumns> {
  static const _lyrics = 'player_lyrics';
  static const _queue = 'player_queue';

  @override
  StageColumns build() {
    final preferences = ref.read(sharedPreferencesProvider);
    return StageColumns(
      lyrics: preferences.getBool(_lyrics) ?? true,
      queue: preferences.getBool(_queue) ?? true,
    );
  }

  void showLyrics(bool shown) {
    state = StageColumns(lyrics: shown, queue: state.queue);
    unawaited(ref.read(sharedPreferencesProvider).setBool(_lyrics, shown));
  }

  void showQueue(bool shown) {
    state = StageColumns(lyrics: state.lyrics, queue: shown);
    unawaited(ref.read(sharedPreferencesProvider).setBool(_queue, shown));
  }
}

final stageColumnsProvider =
    NotifierProvider<StageColumnsNotifier, StageColumns>(
      StageColumnsNotifier.new,
    );

/// What the panel at the stage's right holds.
enum StageSide { queue, devices, party }

/// What the panel at the stage's right holds, if it is there: the devices
/// or the listen party while they are asked for, and otherwise what is up
/// next, where that is kept beside the cover. In the [theater] nothing is
/// beside the cover but what is asked for there.
StageSide? stageSide(
  PlayerShowing showing,
  StageColumns columns, {
  bool theater = false,
}) => switch (showing) {
  PlayerShowing.devices => StageSide.devices,
  PlayerShowing.party => StageSide.party,
  PlayerShowing.queue => StageSide.queue,
  PlayerShowing.cover ||
  PlayerShowing.lyrics => !theater && columns.queue ? StageSide.queue : null,
};

/// Shows what is up next on the stage, or hides it if it is what its panel
/// holds; [theater] as for [stageSide].
void toggleStageQueue(WidgetRef ref, {bool theater = false}) {
  final showing = ref.read(playerShowingProvider.notifier);
  final columns = ref.read(stageColumnsProvider);
  final shown =
      stageSide(ref.read(playerShowingProvider), columns, theater: theater) ==
      StageSide.queue;
  if (theater) {
    // There only for as long as it is asked for.
    showing.show(shown ? PlayerShowing.cover : PlayerShowing.queue);
    return;
  }
  // From the devices or the party, it is back to what is up next.
  showing.show(PlayerShowing.cover);
  ref.read(stageColumnsProvider.notifier).showQueue(!shown);
}

/// The stage the widgets under it are on: what the player bar's buttons do
/// while the full player is up over it in a wide window. See
/// `DesktopPlayer`.
class PlayerStage extends InheritedWidget {
  const PlayerStage({
    super.key,
    required this.theater,
    required this.onTheater,
    required this.onClose,
    required this.lyricsNote,
    required super.child,
  });

  /// Whether the stage has given way to the theater.
  final bool theater;

  /// Goes on to the theater, or back from it.
  final VoidCallback onTheater;

  /// Closes the player.
  final VoidCallback onClose;

  /// Why what is playing has no lyrics to show, in a few words; `null`
  /// where it has.
  final String? lyricsNote;

  static PlayerStage? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PlayerStage>();

  @override
  bool updateShouldNotify(PlayerStage old) =>
      theater != old.theater || lyricsNote != old.lyricsNote;
}

/// Whether the window's own buttons are out of sight: in the theater, once
/// the pointer rests.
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
