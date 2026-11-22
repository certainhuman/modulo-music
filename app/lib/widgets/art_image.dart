import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';

/// How round the corners of a picture [size] across are cut: a cover's
/// the rounder the larger it is shown, and a photo shown round, all round.
double artCorner(double size, {bool circle = false}) =>
    circle ? size / 2 : (size >= 120 ? 8 : 4);

/// A cover or a photo, [size] across, or a placeholder with [icon] while it
/// loads or if there is none. Decoration only: whatever it shows is named
/// beside it.
class ArtImage extends ConsumerStatefulWidget {
  const ArtImage({
    super.key,
    required this.source,
    this.size = 48,
    this.icon = Icons.album,
    this.circle = false,
    this.radius,
    this.standIn,
  });

  /// `null` for something with no picture to look for.
  final ArtSource? source;
  final double size;
  final IconData icon;

  /// Round, as artists' photos are shown, rather than a rounded square.
  final bool circle;

  /// How round its corners are, if not as usual for its size: 0 for a
  /// piece of a mosaic.
  final double? radius;

  /// A size the same picture is on screen at already, as the mini player's
  /// is when the full player's comes out of it: that one, which is ready,
  /// stands in for this until it is, rather than the placeholder.
  final double? standIn;

  @override
  ConsumerState<ArtImage> createState() => _ArtImageState();
}

class _ArtImageState extends ConsumerState<ArtImage> {
  Future<Uint8List?>? _loading;
  Uint8List? _bytes;
  ArtSource? _source;
  int? _pixels;

  int _pixelsWanted() =>
      artSizeFor(widget.size * MediaQuery.devicePixelRatioOf(context));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _load();
  }

  @override
  void didUpdateWidget(ArtImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _load();
  }

  void _load() {
    final source = widget.source;
    final pixels = _pixelsWanted();
    if (source == _source && pixels == _pixels) return;
    _source = source;
    _pixels = pixels;
    if (source == null) {
      _loading = null;
      _bytes = null;
      return;
    }
    final cache = ref.read(artCacheProvider);
    // In memory already: shown at once, with no placeholder in between.
    final known = cache.peek(source, pixels);
    if (known != null) {
      _loading = null;
      _bytes = known.bytes;
      return;
    }
    // A smaller copy, as a cover in a grid leaves, stands in until this
    // size comes: a little soft for a moment rather than blank.
    _bytes = [
      for (final smaller in const [500, 250])
        if (smaller < pixels) cache.peek(source, smaller)?.bytes,
    ].nonNulls.firstOrNull;
    final loading = cache.load(source, pixels);
    _loading = loading;
    loading.then((bytes) {
      if (mounted && identical(_loading, loading)) {
        setState(() => _bytes = bytes ?? _bytes);
      }
    });
  }

  /// What shows until the picture is ready: the same picture as it is on
  /// screen elsewhere, if it is, and [placeholder] if not.
  Widget _waiting(Widget placeholder) {
    final source = widget.source;
    final small = widget.standIn;
    if (source == null || small == null) return placeholder;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final cache = ref.read(artCacheProvider);
    final pixels = artSizeFor(small * ratio);
    // As the other shows it: its own size, or a smaller copy standing in
    // while that comes.
    final bytes =
        cache.peek(source, pixels)?.bytes ??
        [
          for (final smaller in const [500, 250])
            if (smaller < pixels) cache.peek(source, smaller)?.bytes,
        ].nonNulls.firstOrNull;
    if (bytes == null) return placeholder;
    return Image.memory(
      bytes,
      width: widget.size,
      height: widget.size,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      // As the other asks for it, which is what makes it ready.
      cacheWidth: (small * ratio).round(),
      frameBuilder: (context, child, frame, synchronous) =>
          frame == null && !synchronous ? placeholder : child,
      errorBuilder: (context, error, stackTrace) => placeholder,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Forgotten, as after its album was refreshed: loaded again, the old
    // picture shown until the new one comes.
    ref.listen(
      artVersionsProvider.select((versions) => versions[widget.source]),
      (_, _) {
        final shown = _bytes;
        setState(() {
          _source = null;
          _load();
          _bytes ??= shown;
        });
      },
    );
    final theme = Theme.of(context);
    final size = widget.size;
    final radius = BorderRadius.circular(
      widget.circle
          ? artCorner(size, circle: true)
          : widget.radius ?? artCorner(size),
    );
    final bytes = _bytes;
    final placeholder = ColoredBox(
      color: theme.colorScheme.surfaceContainerHighest,
      // Sized by the room it has, which is not always [size]: on its way
      // between the mini player and the full one it is drawn at every size
      // between.
      child: LayoutBuilder(
        builder: (context, constraints) => Icon(
          widget.icon,
          size: constraints.biggest.shortestSide * 0.45,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
    final waiting = _waiting(placeholder);
    return ClipRRect(
      borderRadius: radius,
      child: SizedBox.square(
        dimension: size,
        child: bytes == null
            ? waiting
            : Image.memory(
                bytes,
                width: size,
                height: size,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                excludeFromSemantics: true,
                cacheWidth: (size * MediaQuery.devicePixelRatioOf(context))
                    .round(),
                // Decoding takes a moment, in which there would otherwise be
                // nothing where the picture goes.
                frameBuilder: (context, child, frame, synchronous) =>
                    frame == null && !synchronous ? waiting : child,
                errorBuilder: (context, error, stackTrace) => placeholder,
              ),
      ),
    );
  }
}
