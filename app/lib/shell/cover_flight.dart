import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// The covers of what is playing outside the full player in a wide window:
/// the player bar's, and the side panel's. Opening, the full player's cover
/// grows out of one of them, and closing it goes back into it; meanwhile
/// that one is not drawn, as it is the one on its way.
class PlayingCovers extends ChangeNotifier {
  final _all = <_RenderCoverOrigin>{};
  _RenderCoverOrigin? _chosen;
  _RenderCoverOrigin? _away;

  /// Chooses the one the player is opened from by a press in [context]:
  /// the one in what was pressed, or else the player bar's.
  void chooseFrom(BuildContext context) {
    final pressed = context.findRenderObject();
    _RenderCoverOrigin? within;
    for (final origin in _all) {
      for (RenderObject? up = origin; up != null; up = up.parent) {
        if (identical(up, pressed)) within = origin;
      }
    }
    _chosen = within ?? _all.where((origin) => origin.inBar).firstOrNull;
  }

  /// The one the player goes from and back to, while it is on screen.
  RenderBox? get _origin {
    final chosen = _chosen;
    if (chosen != null && chosen.attached && chosen.hasSize) return chosen;
    // Gone, as the side panel's when the panel is closed: the bar's.
    final bar = _all.where((origin) => origin.inBar).firstOrNull;
    return bar != null && bar.attached && bar.hasSize ? bar : null;
  }

  /// Whether the cover is on its way between the player and [_origin].
  set flying(bool flying) {
    final away = flying ? _origin as _RenderCoverOrigin? : null;
    if (identical(away, _away)) return;
    _away = away;
    notifyListeners();
  }
}

final playingCoversProvider = Provider<PlayingCovers>((ref) {
  final covers = PlayingCovers();
  ref.onDispose(covers.dispose);
  return covers;
});

/// A cover of what is playing, outside the full player, that the full
/// player's comes out of in a wide window: see [PlayingCovers]. [inBar] for
/// the player bar's, which it comes out of unless another is pressed.
class PlayingCoverOrigin extends ConsumerWidget {
  const PlayingCoverOrigin({
    super.key,
    this.inBar = false,
    required this.child,
  });

  final bool inBar;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _CoverOrigin(
    covers: ref.watch(playingCoversProvider),
    inBar: inBar,
    child: child,
  );
}

class _CoverOrigin extends SingleChildRenderObjectWidget {
  const _CoverOrigin({
    required this.covers,
    required this.inBar,
    required super.child,
  });

  final PlayingCovers covers;
  final bool inBar;

  @override
  _RenderCoverOrigin createRenderObject(BuildContext context) =>
      _RenderCoverOrigin(covers, inBar: inBar);

  @override
  void updateRenderObject(BuildContext context, _RenderCoverOrigin origin) =>
      origin
        ..covers = covers
        ..inBar = inBar;
}

class _RenderCoverOrigin extends RenderProxyBox {
  _RenderCoverOrigin(this._covers, {required this.inBar});

  bool inBar;

  PlayingCovers _covers;
  set covers(PlayingCovers value) {
    if (identical(value, _covers)) return;
    if (attached) _leave();
    _covers = value;
    if (attached) _join();
  }

  void _join() {
    _covers._all.add(this);
    _covers.addListener(markNeedsPaint);
  }

  void _leave() {
    _covers._all.remove(this);
    _covers.removeListener(markNeedsPaint);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _join();
  }

  @override
  void detach() {
    _leave();
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (identical(_covers._away, this)) return;
    super.paint(context, offset);
  }
}

/// The full player's cover in a wide window, drawn as far from the cover
/// it came out of (see [PlayingCovers]) as [progress] says: from there at
/// 0 to its own place at 1. With nowhere to come from it is simply in its
/// place.
class CoverFlight extends SingleChildRenderObjectWidget {
  const CoverFlight({
    super.key,
    required this.progress,
    required this.covers,
    required super.child,
  });

  final Animation<double> progress;
  final PlayingCovers covers;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCoverFlight(progress, covers);

  @override
  void updateRenderObject(
    BuildContext context,
    // ignore: library_private_types_in_public_api
    covariant _RenderCoverFlight renderObject,
  ) => renderObject
    ..progress = progress
    ..covers = covers;
}

class _RenderCoverFlight extends RenderProxyBox {
  _RenderCoverFlight(this._progress, this.covers);

  PlayingCovers covers;

  Animation<double> _progress;
  set progress(Animation<double> value) {
    if (identical(value, _progress)) return;
    if (attached) _progress.removeListener(_moved);
    _progress = value;
    if (attached) _progress.addListener(_moved);
    _moved();
  }

  void _moved() {
    covers.flying = _progress.value > 0 && _progress.value < 1;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _progress.addListener(_moved);
  }

  @override
  void detach() {
    _progress.removeListener(_moved);
    // Gone on the way, as when the player is taken away at once: the cover
    // it came from is drawn again.
    covers.flying = false;
    super.detach();
  }

  /// How it is drawn away from its place now; `null` in it.
  Matrix4? _away() {
    final t = _progress.value;
    final origin = covers._origin;
    if (t >= 1 || origin == null || !hasSize || size.width <= 0) return null;
    final from = MatrixUtils.transformRect(
      origin.getTransformTo(this),
      Offset.zero & origin.size,
    );
    final rect = Rect.lerp(from, Offset.zero & size, t)!;
    final scale = rect.width / size.width;
    return Matrix4.translationValues(rect.left, rect.top, 0)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  final _moving = LayerHandle<TransformLayer>();

  @override
  void paint(PaintingContext context, Offset offset) {
    final away = _away();
    if (away == null) {
      _moving.layer = null;
      return super.paint(context, offset);
    }
    _moving.layer = context.pushTransform(
      needsCompositing,
      offset,
      away,
      super.paint,
      oldLayer: _moving.layer,
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final away = _away();
    if (away != null) transform.multiply(away);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      _away() == null && super.hitTestChildren(result, position: position);

  @override
  void dispose() {
    _moving.layer = null;
    super.dispose();
  }
}
