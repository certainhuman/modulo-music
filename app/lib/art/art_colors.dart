import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/offline_store.dart';

/// The colours a cover gives whatever shows it: the header above an album,
/// the player while it plays.
@immutable
class ArtColors {
  const ArtColors({required this.tint, required this.accent});

  /// Dark enough for light text on it: backgrounds and gradients.
  final Color tint;

  /// Light enough for dark text on it: the play button, what is playing.
  final Color accent;

  /// The tones taken from a cover's main colour, [argb].
  factory ArtColors.from(int argb) {
    final hct = Hct.fromInt(argb);
    // Kept from shouting: a vivid cover still gives a calm backdrop.
    final tint = TonalPalette.of(hct.hue, hct.chroma.clamp(0, 40));
    // A grey cover gives a grey accent; a little colour is kept, so it is
    // not plain white unless the cover is.
    final accent = TonalPalette.of(hct.hue, hct.chroma.clamp(0, 56));
    return ArtColors(tint: Color(tint.get(26)), accent: Color(accent.get(80)));
  }

  List<int> toJson() => [tint.toARGB32(), accent.toARGB32()];

  static ArtColors? fromJson(Object? json) => switch (json) {
    [final int tint, final int accent] => ArtColors(
      tint: Color(tint),
      accent: Color(accent),
    ),
    _ => null,
  };

  @override
  bool operator ==(Object other) =>
      other is ArtColors && other.tint == tint && other.accent == accent;

  @override
  int get hashCode => Object.hash(tint, accent);
}

/// Works out covers' colours once and remembers them, in memory and on the
/// device, so a header is tinted at once the next time, and offline.
///
/// Like [ArtCache], it lets go of what it holds whenever the sign-in
/// changes, so that what signing out removed is not written back.
class ArtColorCache {
  ArtColorCache(this._ref) {
    _ref.listen(
      sessionProvider.select((session) => session.value?.identity),
      (_, _) => _reset(),
    );
  }

  final Ref _ref;

  /// Bumped when the sign-in changes: colours worked out before then are
  /// not remembered after.
  int _era = 0;

  void _reset() {
    _era++;
    _memory.clear();
    _stored = null;
  }

  final _memory = <String, ArtColors>{};
  final _working = <String, Future<ArtColors?>>{};

  /// What is kept on the device, read the first time one is wanted.
  Map<String, ArtColors>? _stored;
  bool _saveQueued = false;

  /// Covers are read at this width: small, and usually loaded already.
  static const size = 250;
  static const _inMemory = 400;
  static const _onDevice = 2000;
  static const _document = 'art-colors';

  /// The colours of [source], if known without waiting.
  ArtColors? peek(ArtSource source) => _memory[source.key(size)];

  /// The colours of [source], or `null` if it has no picture, or none that
  /// can be had now.
  Future<ArtColors?> colorsOf(ArtSource source) {
    final key = source.key(size);
    if (_memory[key] case final known?) return SynchronousFuture(known);
    return _working[key] ??= _work(source, key).whenComplete(() {
      _working.remove(key);
    });
  }

  Future<ArtColors?> _work(ArtSource source, String key) async {
    final era = _era;
    final stored = await _readStored();
    if (stored[key] case final known?) {
      if (era == _era) _remember(key, known);
      return known;
    }
    // Any size already in memory will do: a colour does not need many
    // pixels. Otherwise the smallest, which is quickest to come.
    final art = _ref.read(artCacheProvider);
    final bytes =
        [
          for (final known in const [size, 500, 1200])
            art.peek(source, known)?.bytes,
        ].nonNulls.firstOrNull ??
        await art.load(source, size);
    if (bytes == null) return null;
    final ArtColors colors;
    try {
      colors = ArtColors.from(await mainColorOf(bytes));
    } on Object catch (error) {
      log(
        'Could not tell the colour of a picture',
        name: 'modulo.art',
        error: error,
      );
      return null;
    }
    if (era != _era) return colors;
    _remember(key, colors);
    stored[key] = colors;
    _queueSave();
    return colors;
  }

  Future<Map<String, ArtColors>> _readStored() async {
    if (_stored case final stored?) return stored;
    final era = _era;
    final document = await _ref
        .read(offlineStoreProvider)
        .readDocument(_document);
    final read = {
      for (final MapEntry(:key, :value) in (document ?? const {}).entries)
        key: ?ArtColors.fromJson(value),
    };
    // Read before the sign-in changed: of no use after.
    if (era != _era) return read;
    return _stored ??= read;
  }

  /// Saves what is known, once for everything worked out together, as when
  /// a page of covers comes in.
  void _queueSave() {
    if (_saveQueued) return;
    _saveQueued = true;
    scheduleMicrotask(() async {
      _saveQueued = false;
      final stored = _stored;
      if (stored == null) return;
      while (stored.length > _onDevice) {
        stored.remove(stored.keys.first);
      }
      await _ref.read(offlineStoreProvider).writeDocument(_document, {
        for (final MapEntry(:key, :value) in stored.entries)
          key: value.toJson(),
      });
    });
  }

  void _remember(String key, ArtColors colors) {
    _memory.remove(key);
    _memory[key] = colors;
    while (_memory.length > _inMemory) {
      _memory.remove(_memory.keys.first);
    }
  }
}

final artColorCacheProvider = Provider<ArtColorCache>(ArtColorCache.new);

/// The colours of a cover or photo; `null` while they are worked out, or if
/// there is no picture.
final artColorsProvider = FutureProvider.family<ArtColors?, ArtSource>(
  (ref, source) => ref.read(artColorCacheProvider).colorsOf(source),
);

/// The colour that stands for a picture, as `0xAARRGGBB`: the one a scheme
/// would be built on, chosen from its most common colours by how much of
/// the picture they cover and how colourful they are.
Future<int> mainColorOf(Uint8List encoded) async {
  // Small: a colour does not need many pixels to be told.
  final codec = await ui.instantiateImageCodec(encoded, targetWidth: 64);
  final frame = await codec.getNextFrame();
  codec.dispose();
  final image = frame.image;
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  if (data == null) throw StateError('The picture has no pixels');
  return compute(_mainColor, data.buffer.asUint8List());
}

Future<int> _mainColor(Uint8List rgba) async {
  final pixels = <int>[
    for (var i = 0; i + 3 < rgba.length; i += 4)
      if (rgba[i + 3] >= 255)
        0xFF000000 | rgba[i] << 16 | rgba[i + 1] << 8 | rgba[i + 2],
  ];
  if (pixels.isEmpty) return 0xFF808080;
  final quantized = await QuantizerCelebi().quantize(pixels, 64);
  // Unfiltered: a grey cover should give grey, not a stock blue.
  return Score.score(quantized.colorToCount, desired: 1, filter: false).first;
}
