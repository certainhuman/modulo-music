/// What a device has: whether it plays, and whether it has anything to
/// play on with.
typedef Holding = ({bool playing, bool hasQueue});

/// What tapping a device in the list does.
enum TapDoes {
  /// The music in the player goes to it.
  move,

  /// The player becomes its remote, and nothing stops.
  control,
}

/// The other thing a device's row offers, named for what it does.
enum RowOffers {
  nothing,

  /// The player becomes its remote, where tapping it would move the music.
  controlOnly,

  /// This device plays on with what that one has.
  playHere,

  /// That device plays what the player has, in place of its own.
  replace,
}

/// What tapping a device that has [target] does, with [source] in the
/// player.
///
/// The music follows the tap, except onto a device playing something of its
/// own: that is only controlled. What is paused follows it too, unless the
/// device has something of its own paused; but not where what is paused
/// came from that device in the first place ([handedOver]), which takes it
/// back.
TapDoes tapDoes({
  required Holding source,
  required Holding target,
  bool handedOver = false,
}) {
  if (target.playing || !source.hasQueue) return TapDoes.control;
  if (source.playing || !target.hasQueue || handedOver) return TapDoes.move;
  return TapDoes.control;
}

/// The one other thing offered for another device that has [target], with
/// [source] in the player: whichever of the things tapping it does not do
/// is likeliest wanted. Never two that go opposite ways.
RowOffers rowOffers({required Holding source, required Holding target}) {
  if (!target.hasQueue) return RowOffers.nothing;
  if (tapDoes(source: source, target: target) == TapDoes.move) {
    return RowOffers.controlOnly;
  }
  // What plays wins over what is paused.
  if (!source.hasQueue || (target.playing && !source.playing)) {
    return RowOffers.playHere;
  }
  return RowOffers.replace;
}
