import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the full player shows besides the track itself: in the cover's
/// place on a phone; in a wide window, in a panel beside the cover and the
/// lyrics, which is there for [queue], [devices] and [party] only.
enum PlayerShowing { cover, lyrics, queue, devices, party }

/// What the full player shows. Kept outside it so that what leads to the
/// devices or the listen party, by the player or in the account menu, can
/// open it on them.
class PlayerShowingNotifier extends Notifier<PlayerShowing> {
  @override
  PlayerShowing build() => PlayerShowing.cover;

  void show(PlayerShowing showing) => state = showing;

  /// Shows [showing], or the cover again if that is what is shown.
  void toggle(PlayerShowing showing) =>
      state = state == showing ? PlayerShowing.cover : showing;
}

final playerShowingProvider =
    NotifierProvider<PlayerShowingNotifier, PlayerShowing>(
      PlayerShowingNotifier.new,
    );
