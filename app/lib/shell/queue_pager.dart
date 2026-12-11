import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/song_cache.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/theme/tokens.dart';

/// The queue as pages side by side, with the track that is playing on
/// screen. Swiping to the one after it, or before, plays that one, and
/// when the player moves on by itself the pages follow.
///
/// The pages are pictures and names, for the eye: the buttons for next and
/// previous are what assistive technology is told about.
class QueuePager extends ConsumerStatefulWidget {
  const QueuePager({
    super.key,
    required this.page,
    this.clipBehavior = Clip.hardEdge,
    this.fades = false,
  });

  /// What stands for [item]. [current] is whether it is the one playing.
  final Widget Function(BuildContext context, QueueItem item, bool current)
  page;

  /// Whether a page is cut off at the edges of these pages' room: not when
  /// what is on one is drawn on its way from somewhere else.
  final Clip clipBehavior;

  /// Whether a page fades, blurs and draws back a little as it leaves the
  /// middle, and comes out of that as it arrives; and, where pages are cut
  /// off at the edges of their room, whether they are cut off softly, so
  /// that one going or coming melts away there rather than being sliced.
  final bool fades;

  @override
  ConsumerState<QueuePager> createState() => _QueuePagerState();
}

class _QueuePagerState extends ConsumerState<QueuePager> {
  late final _pages = PageController(
    initialPage: ref.read(playbackProvider).index,
  );

  /// Whether a finger set the pages moving, so that where they come to rest
  /// is the track to play. Otherwise they are on their way to the one that
  /// is playing, or were stopped on the way.
  bool _swiped = false;

  /// Says whether these pages are in sight. Under the full player they are
  /// not: nothing there is drawn, and nothing there can move.
  ValueListenable<TickerModeData>? _sight;

  bool get _inSight => _sight?.value.enabled ?? true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sight = TickerMode.getValuesNotifier(context);
    if (identical(sight, _sight)) return;
    _sight?.removeListener(_seen);
    _sight = sight..addListener(_seen);
  }

  @override
  void dispose() {
    _sight?.removeListener(_seen);
    _pages.dispose();
    super.dispose();
  }

  /// Back in sight, they are on the playing track at once: whatever kept
  /// them from it while they could not move, there is no catching up to
  /// be seen doing as the full player goes back into the mini player.
  void _seen() {
    if (!_inSight) return;
    // Once this frame is built and laid out: it is being built now.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _swiped || !_pages.hasClients) return;
      final index = ref.read(playbackProvider).index;
      if (_pages.page != index) _pages.jumpToPage(index);
    });
  }

  /// Shows the track now playing, as when the one before it ended.
  void _follow(int index) {
    if (!_pages.hasClients) return;
    final at = _pages.page?.round();
    if (at == index) return;
    // The player has moved on, whatever a finger was doing: the pages stop
    // where they were, which is no choice of track, and go to its new one.
    // With the screen off they cannot move, so where they stop can be any
    // track before it.
    _swiped = false;
    // They slide to the next track or the one before, where that can be
    // seen. Out of sight they are simply put on it, ready to be seen.
    if (_inSight &&
        at != null &&
        (at - index).abs() == 1 &&
        !Motion.reduced(context)) {
      _pages.animateToPage(index, duration: Motion.slide, curve: Motion.enter);
    } else {
      _pages.jumpToPage(index);
    }
  }

  bool _moved(ScrollNotification notification) {
    // Only these pages, not anything scrolling on one of them.
    if (notification.depth != 0) return false;

    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _swiped = true;
    } else if (notification is ScrollEndNotification && _swiped) {
      _swiped = false;
      _play();
    }
    return false;
  }

  /// Plays the track whose page a swipe came to rest on.
  void _play() {
    if (!_pages.hasClients) return;
    final page = _pages.page?.round();
    final playback = ref.read(playbackProvider);
    if (page == null || page == playback.index) return;
    // Without the server, a song that needs it is passed over for the next
    // this device has, the way the swipe went. With none that way, nothing
    // plays, and the pages go back to the one playing.
    if (playback.remote == null && !ref.read(onlineProvider)) {
      final audio = ref.read(audioOnDeviceProvider);
      final queue = playback.queue;
      final index = playback.index;
      bool has(int at) => at != index && audio.has(queue[at].track.id);
      final goes = switch (page - index) {
        1 => [
          for (var at = page; at < queue.length; at++) at,
          if (playback.repeat == Repeat.all)
            for (var at = 0; at < index; at++) at,
        ].any(has),
        -1 => [for (var at = page; at >= 0; at--) at].any(has),
        _ => has(page),
      };
      if (!goes) {
        _follow(index);
        return;
      }
    }
    final controller = ref.read(playbackProvider.notifier);
    if (page == playback.index + 1) {
      controller.next();
    } else if (page == playback.index - 1) {
      controller.stepBack();
    } else {
      controller.jumpTo(page);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      playbackProvider.select((state) => state.index),
      (_, index) => _follow(index),
    );
    final queue = ref.watch(playbackProvider.select((state) => state.queue));
    final index = ref.watch(playbackProvider.select((state) => state.index));
    return ExcludeSemantics(
      child: NotificationListener<ScrollNotification>(
        onNotification: _moved,
        // By a finger only: a mouse drags nothing here.
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context)
              .copyWith(dragDevices: touchOnly, scrollbars: false),
          child: _SoftEdges(
            pages: _pages,
            // Only where they are cut off at all.
            enabled: widget.fades && widget.clipBehavior != Clip.none,
            child: PageView.builder(
              controller: _pages,
              physics: _Paging(
                parent: ScrollConfiguration.of(context)
                    .getScrollPhysics(context),
              ),
              clipBehavior: widget.clipBehavior,
              itemCount: queue.length,
              itemBuilder: (context, at) {
                final page = widget.page(context, queue[at], at == index);
                return widget.fades
                    ? _Leaving(pages: _pages, at: at, child: page)
                    : page;
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// The spring a page is let go to: the player's own, which brings it into
/// place at the pace it was let go at, with no long ease at the end in
/// which it looks there already but its track has yet to play.
final _settling = SpringDescription.withDampingRatio(mass: 1, stiffness: 450);

class _Paging extends ScrollPhysics {
  const _Paging({super.parent});

  @override
  _Paging applyTo(ScrollPhysics? ancestor) =>
      _Paging(parent: buildParent(ancestor));

  @override
  SpringDescription get spring => _settling;
}

/// A page as far from the middle as it is: faded, blurred and drawn back a
/// little, the more so the further it is, until it is a page away. In the
/// middle it is as it is, with nothing put over it, so that what is drawn
/// on it on its way from somewhere else goes there as it would anyway.
class _Leaving extends StatelessWidget {
  const _Leaving({required this.pages, required this.at, required this.child});

  final PageController pages;
  final int at;
  final Widget child;

  /// How blurred a page a page away is, and how far it is drawn back.
  static const _blur = 12.0;
  static const _back = 0.06;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: pages,
    builder: (context, child) {
      final position = pages.hasClients && pages.position.haveDimensions
          ? pages.page
          : null;
      final away = position == null
          ? 0.0
          : (position - at).abs().clamp(0.0, 1.0);
      // Slowly at first and more quickly as it goes, so that halfway both
      // the one going and the one coming are still plainly there.
      final gone = Curves.easeIn.transform(away);
      return Opacity(
        opacity: 1 - gone,
        child: ImageFiltered(
          enabled: gone > 0,
          imageFilter: ui.ImageFilter.blur(
            sigmaX: _blur * gone,
            sigmaY: _blur * gone,
          ),
          child: Transform.scale(scale: 1 - _back * away, child: child),
        ),
      );
    },
    child: child,
  );
}

/// The pages cut off softly at their sides: what is on them fades out
/// towards each side, over a width that grows as they leave a page, to
/// [_RenderSoftEdges.feather] by when they are a little way off it, and
/// shrinks again as they come to rest on one. On a page they are drawn as
/// they are, so nothing changes as they start or stop.
class _SoftEdges extends SingleChildRenderObjectWidget {
  const _SoftEdges({
    required this.pages,
    required this.enabled,
    required super.child,
  });

  final PageController pages;
  final bool enabled;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSoftEdges(pages, enabled);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSoftEdges renderObject,
  ) => renderObject
    ..pages = pages
    ..enabled = enabled;
}

class _RenderSoftEdges extends RenderProxyBox {
  _RenderSoftEdges(this._pages, this._enabled);

  PageController _pages;
  set pages(PageController value) {
    if (identical(value, _pages)) return;
    if (attached) _pages.removeListener(markNeedsPaint);
    _pages = value;
    if (attached) _pages.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  bool _enabled;
  set enabled(bool value) {
    if (value == _enabled) return;
    _enabled = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  /// How far in from each side what is on the pages fades in, once they
  /// are [_full] of a page or more from one.
  static const feather = 48.0;
  static const _full = 0.15;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _pages.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _pages.removeListener(markNeedsPaint);
    super.detach();
  }

  /// How wide the fade at each side is now: none on a page.
  double get _width {
    if (!_enabled || !_pages.hasClients) return 0;
    final position = _pages.position;
    if (!position.haveDimensions) return 0;
    final page = _pages.page ?? 0;
    final off = (page - page.roundToDouble()).abs();
    final width = feather * Curves.easeOut.transform((off / _full).clamp(0, 1));
    return math.min(width, size.width / 2);
  }

  final _mask = LayerHandle<ShaderMaskLayer>();

  @override
  bool get alwaysNeedsCompositing => child != null && _enabled;

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    final width = _width;
    if (width < 0.5) {
      _mask.layer = null;
      return context.paintChild(child, offset);
    }
    final edge = width / size.width;
    final layer = _mask.layer ??= ShaderMaskLayer();
    layer
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width, 0),
        const [
          Color(0x00000000),
          Color(0xFF000000),
          Color(0xFF000000),
          Color(0x00000000),
        ],
        [0, edge, 1 - edge, 1],
      )
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(layer, (context, offset) {
      context.paintChild(child, offset);
    }, offset);
  }

  @override
  void dispose() {
    _mask.layer = null;
    super.dispose();
  }
}
