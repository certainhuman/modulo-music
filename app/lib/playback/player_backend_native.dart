import 'package:media_kit/media_kit.dart';
import 'package:modulo/playback/player_backend_types.dart';

export 'package:modulo/playback/player_backend_types.dart';

/// libmpv under [player].
Mpv? mpvOf(Player player) {
  final platform = player.platform;
  return platform is NativePlayer ? _NativeMpv(platform) : null;
}

/// Only a web browser's player has a [WebOutput].
WebOutput? webOutputFor(Player player) => null;

/// Only a web browser calls cutting the start of a track short a failure.
void allowInterruptedPlay(Player player) {}

class _NativeMpv implements Mpv {
  _NativeMpv(this._player);

  final NativePlayer _player;

  @override
  Future<void> setProperty(String name, String value) =>
      _player.setProperty(name, value);

  @override
  Future<String> getProperty(String name) => _player.getProperty(name);

  @override
  Future<void> command(List<String> words) => _player.command(words);

  @override
  Future<void> observe(String name, void Function(String value) onChange) =>
      _player.observeProperty(name, (value) async => onChange(value));
}
