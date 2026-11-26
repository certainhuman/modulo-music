import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the full player shows besides the track itself: in the cover's
/// place on a phone, beside the cover in a wide window, which has no
/// [cover] to go back to and shows what is up next instead.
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
