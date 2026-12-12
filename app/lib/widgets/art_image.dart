import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';

/// How round the corners of a picture [size] across are cut: a cover's
/// the rounder the larger it is shown, and a photo shown round, all round.
double artCorner(double size, {bool circle = false}) =>
    circle ? size / 2 : (size >= 120 ? 8 : 4);

/// The picture in [bytes], made small enough to draw covering a square
/// [pixels] across without losing its fine lines: at most twice that.
///
/// Shrunk in one go, a picture is sampled rather than averaged: a few of
/// its pixels are read for each one kept, and shrunk to a tenth, a line a
/// pixel or two wide falls mostly between them and comes out dotted, or
/// not at all. A thumbnail kept by a music site can be ten or twenty times
/// the size of a row's cover. Decoders differ in how they shrink, and
/// mipmaps, which would average it, are not made in the browser. So the
/// picture is decoded whole and halved: drawn at exactly half its size,
/// each pixel is the average of four, on every renderer. Less than half is
/// left to drawing it, which then reads every pixel too. Only the last is
/// kept.
///
/// Decoding it at the size shown, as `cacheWidth` asked, also made a wide
/// picture only as tall as its width shrunk, and then blew it up to cover
/// the square.
/// One picture, as [OneFrameImageStreamCompleter] has it, except that one
/// decoded once nothing wants it any more is let go. Flutter's sets it on
/// its stream all the same, which throws once the stream is disposed: as it
/// is when the image cache is cleared while the picture is decoded, as it
/// is when memory runs short, and after each test.
class _OnePicture extends ImageStreamCompleter {
  _OnePicture(Future<ImageInfo> picture) {
    picture.then<void>(
      (info) => _gone ? info.dispose() : setImage(info),
      onError: (Object error, StackTrace stack) {
        if (_gone) return;
        reportError(
          context: ErrorDescription('decoding a picture'),
          exception: error,
          stack: stack,
          silent: true,
        );
      },
    );
  }

  bool _gone = false;

  @override
  void onDisposed() {
    _gone = true;
    super.onDisposed();
  }
}

@immutable
class ShrunkImage extends ImageProvider<ShrunkImage> {
  const ShrunkImage(this.bytes, this.pixels);

  final Uint8List bytes;
  final int pixels;

  @override
  Future<ShrunkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    ShrunkImage key,
    ImageDecoderCallback decode,
  ) => _OnePicture(_load(decode));

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    ui.Image image;
    try {
      image = (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
    final scale = pixels / math.min(image.width, image.height);
    final width = math.max(1, (image.width * scale).round());
    final height = math.max(1, (image.height * scale).round());
    while (image.width > 2 * width || image.height > 2 * height) {
      final ui.Image smaller;
      try {
        smaller = await _drawn(
          image,
          math.max(width, (image.width / 2).ceil()),
          math.max(height, (image.height / 2).ceil()),
        );
      } finally {
        image.dispose();
      }
      image = smaller;
    }
    return ImageInfo(image: image);
  }

  static Future<ui.Image> _drawn(ui.Image image, int width, int height) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      // Between the four pixels nearest, with no mipmaps: the same
      // everywhere.
      Paint()..filterQuality = FilterQuality.low,
    );
    final picture = recorder.endRecording();
    try {
      // Not toImageSync, whose picture would keep the larger one alive.
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ShrunkImage &&
      identical(other.bytes, bytes) &&
      other.pixels == pixels;

  @override
  int get hashCode => Object.hash(identityHashCode(bytes), pixels);

  @override
  String toString() => 'ShrunkImage(${describeIdentity(bytes)}, $pixels px)';
}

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
    this.overlay,
    this.shaded = false,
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

  /// Drawn over the picture and cut to the same shape, such as the mark on
  /// the cover of the track playing. Its own corners, rounded apart from
  /// the picture's, let the picture's show round them.
  final Widget? overlay;

  /// Darkened, as under the mark on the cover of the track playing: see
  /// [CoverShade].
  final bool shaded;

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
    // Another size, as a cover in a grid leaves, stands in until this size
    // comes: a little soft for a moment rather than blank.
    _bytes = cache.peekOtherSize(source, pixels);
    var loaded = false;
    final loading = cache.load(source, pixels);
    _loading = loading;
    loading.then((bytes) {
      loaded = true;
      if (mounted && identical(_loading, loading)) {
        setState(() => _bytes = bytes ?? _bytes);
      }
    });
    // Or one on the device, while the server is asked for this size.
    if (_bytes == null) {
      cache.standIn(source, pixels)?.then((bytes) {
        if (bytes != null &&
            !loaded &&
            mounted &&
            identical(_loading, loading) &&
            _bytes == null) {
          setState(() => _bytes = bytes);
        }
      });
    }
  }

  /// Whether [child], what an [Image] draws, has a picture to draw while
  /// the one it was last given is made ready: the one it drew before, which
  /// it keeps until then (`gaplessPlayback`). It says nothing of that to
  /// its `frameBuilder`, which is told only that the new one has no frame
  /// yet, the same as the first time, when there is nothing to draw.
  static bool _drawsOne(Widget child) =>
      child is RawImage && child.image != null;

  /// What shows until the picture is ready: the same picture as it is on
  /// screen elsewhere, if it is, and [placeholder] if not.
  Widget _waiting(Widget placeholder) {
    final source = widget.source;
    final small = widget.standIn;
    if (source == null || small == null) return placeholder;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final cache = ref.read(artCacheProvider);
    final pixels = artSizeFor(small * ratio);
    // As the other shows it: its own size, or another standing in while
    // that comes.
    final bytes =
        cache.peek(source, pixels)?.bytes ??
        cache.peekOtherSize(source, pixels);
    if (bytes == null) return placeholder;
    return Image(
      // As the other asks for it, which is what makes it ready.
      image: ShrunkImage(bytes, (small * ratio).round()),
      width: widget.size,
      height: widget.size,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      excludeFromSemantics: true,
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
    final picture = bytes == null
        ? waiting
        : Image(
            image: ShrunkImage(
              bytes,
              (size * MediaQuery.devicePixelRatioOf(context)).round(),
            ),
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            excludeFromSemantics: true,
            // Decoding takes a moment, in which there would otherwise be
            // nothing where the picture goes. Not when it takes the place
            // of one drawn already, as a sharper copy of the same does on
            // arriving, or the same at another size: that one is drawn
            // until this is ready.
            frameBuilder: (context, child, frame, synchronous) =>
                frame == null && !synchronous && !_drawsOne(child)
                ? waiting
                : child,
            errorBuilder: (context, error, stackTrace) => placeholder,
          );
    return ClipRRect(
      borderRadius: radius,
      child: SizedBox.square(
        dimension: size,
        // A stack whether or not there is an overlay, so the picture stays
        // where it is in the tree as one comes and goes.
        child: Stack(
          fit: StackFit.expand,
          children: [
            CoverShade(shaded: widget.shaded, child: picture),
            ?widget.overlay,
          ],
        ),
      ),
    );
  }
}

/// Darkens [child] while [shaded], as a cover is under the mark of the
/// track playing: the picture itself, by a color filter, rather than a box
/// laid over it. Off the pixel grid, as at 125%, the picture and a box over
/// it each covered the pixels along the edges by a little more or less,
/// and a strip of picture showed undarkened above and below the box. Not
/// shaded, it paints as its child alone.
class CoverShade extends SingleChildRenderObjectWidget {
  const CoverShade({super.key, required this.shaded, super.child});

  final bool shaded;

  /// Black at 60%: white comes out at 40%.
  static const color = Color(0x99000000);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCoverShade(shaded);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderCoverShade).shaded = shaded;
}

class _RenderCoverShade extends RenderProxyBox {
  _RenderCoverShade(this._shaded);

  bool _shaded;
  set shaded(bool value) {
    if (value == _shaded) return;
    _shaded = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  static const _filter = ColorFilter.mode(CoverShade.color, BlendMode.srcATop);

  @override
  bool get alwaysNeedsCompositing => _shaded && child != null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_shaded || child == null) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushColorFilter(
      offset,
      _filter,
      super.paint,
      oldLayer: layer is ColorFilterLayer ? layer! as ColorFilterLayer : null,
    );
  }
}
