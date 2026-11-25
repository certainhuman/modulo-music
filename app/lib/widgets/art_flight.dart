import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/widgets/art_image.dart';

/// Pictures that travel between the pages of a section: the cover that was
/// tapped grows into the one at the top of the page it opens, and goes
/// back into its place when that page is left.
///
/// A section's host does the moving. A picture that can be tapped is an
/// [ArtTakeoff]; the one at the top of a page is an [ArtLanding].

/// What a section's host keeps, about pictures, for each page it shows.
class PageArt {
  /// The picture that was tapped to open the page, on the page under it.
  ArtTakeoffState? takeoff;

  /// The picture at the top of the page: where the one tapped lands.
  ArtLandingState? landing;

  /// Whether a picture is on its way to or from the top of the page, which
  /// keeps its own out of sight meanwhile.
  final flying = ValueNotifier(false);

  /// The pictures on the page that can be tapped, by [ArtTakeoff.tag]:
  /// where to find one again once its list has changed. The same thing may
  /// be in more than one list on a page.
  final _takeoffs = <Object, Set<ArtTakeoffState>>{};
}

/// Tells the pictures on a page which page that is, and whom to tell when
/// one of them is tapped.
class ArtFlightScope extends InheritedWidget {
  const ArtFlightScope({
    super.key,
    required this.art,
    required this.box,
    required this.onTakeoff,
    required super.child,
  });

  final PageArt art;

  /// The page itself, as it lies when nothing is moving it: what its
  /// pictures' places are measured in.
  final GlobalKey box;

  /// Told which picture was tapped, just before the tap opens a page.
  final ValueChanged<ArtTakeoffState> onTakeoff;

  static ArtFlightScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ArtFlightScope>();

  /// Where [context]'s widget is on its page, at rest; `null` if it is not
  /// on one, or not laid out.
  static Rect? rectOf(BuildContext context) {
    final page = maybeOf(context)?.box.currentContext?.findRenderObject();
    final box = context.findRenderObject();
    if (page is! RenderBox || box is! RenderBox) return null;
    if (!page.attached || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero, ancestor: page) & box.size;
  }

  @override
  bool updateShouldNotify(ArtFlightScope oldWidget) => false;
}

/// A picture that opens a page when tapped: an album's cover in a grid, an
/// artist's photo in a row.
class ArtTakeoff extends StatefulWidget {
  const ArtTakeoff({
    super.key,
    required this.size,
    required this.picture,
    this.circle = false,
    this.tag,
  });

  final double size;

  /// What the picture is of, such as its [ArtSource]: the same on a page
  /// only for the same thing. While the page it opened is on top, its list
  /// may change, as when what it is of is taken out of the library and put
  /// back; going back, the picture goes to where the list has it now.
  final Object? tag;

  /// The picture, `size` across. While it is at a size it has not been
  /// drawn at yet, as on its way, it is drawn as it is at `standIn`
  /// meanwhile: an [ArtImage]'s [ArtImage.standIn].
  final Widget Function(double size, double? standIn) picture;

  /// Whether it is round, as an artist's photo is, rather than a cover
  /// with its corners rounded as [artCorner] has them.
  final bool circle;

  /// Notes the picture under [context] as the one tapped. Called by what
  /// was tapped just before it opens its page; without a page opening in
  /// the same breath, nothing comes of it.
  static void from(BuildContext context) {
    ArtTakeoffState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is ArtTakeoffState) {
        found = element.state as ArtTakeoffState;
      } else {
        element.visitChildren(visit);
      }
    }

    context.visitChildElements(visit);
    final takeoff = found;
    if (takeoff != null) ArtFlightScope.maybeOf(context)?.onTakeoff(takeoff);
  }

  @override
  State<ArtTakeoff> createState() => ArtTakeoffState();
}

class ArtTakeoffState extends State<ArtTakeoff> {
  bool _away = false;

  /// The page the picture is on, and what it is of there.
  PageArt? _page;
  Object? _tag;

  @override
  void initState() {
    super.initState();
    _page = ArtFlightScope.maybeOf(context)?.art;
    _note();
  }

  @override
  void didUpdateWidget(ArtTakeoff oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tag != _tag) {
      _forget();
      _note();
    }
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  void _note() {
    final tag = _tag = widget.tag;
    if (tag != null) _page?._takeoffs.putIfAbsent(tag, () => {}).add(this);
  }

  void _forget() {
    final takeoffs = _page?._takeoffs;
    final same = takeoffs?[_tag];
    if (same == null || !same.remove(this)) return;
    if (same.isEmpty) takeoffs!.remove(_tag);
  }

  /// This picture while it is on its page, or else those of the same thing
  /// there now, one of which took its place, as when its list changed.
  Iterable<ArtTakeoffState> get current => mounted
      ? [this]
      : [...?_page?._takeoffs[_tag]?.where((same) => same.mounted)];

  /// Whether the picture has left its place to travel.
  set away(bool away) {
    if (mounted && away != _away) setState(() => _away = away);
  }

  /// How round its corners are, in its place.
  double get corner => artCorner(widget.size, circle: widget.circle);

  /// The picture as it is drawn [size] across, to draw on its way there:
  /// the one in its place until it is ready at that size.
  Widget drawnAt(double size) => widget.picture(size, widget.size);

  @override
  Widget build(BuildContext context) =>
      Opacity(opacity: _away ? 0 : 1, child: widget.picture(widget.size, null));
}

/// The picture at the top of a page, where the one tapped to open the page
/// comes to rest.
class ArtLanding extends StatefulWidget {
  const ArtLanding({
    super.key,
    this.circle = false,
    this.shadow = const [],
    required this.child,
  });

  /// Whether the picture is round, as an artist's photo is, rather than a
  /// cover with its corners rounded as [artCorner] has them.
  final bool circle;

  /// The shadow under the picture, which comes in with the one tapped.
  final List<BoxShadow> shadow;

  final Widget child;

  @override
  State<ArtLanding> createState() => ArtLandingState();
}

class ArtLandingState extends State<ArtLanding> {
  PageArt? _page;

  @override
  void initState() {
    super.initState();
    final page = _page = ArtFlightScope.maybeOf(context)?.art;
    page?.landing = this;
    page?.flying.addListener(_changed);
  }

  @override
  void dispose() {
    final page = _page;
    if (page != null) {
      page.flying.removeListener(_changed);
      if (page.landing == this) page.landing = null;
    }
    super.dispose();
  }

  void _changed() => setState(() {});

  /// How round its corners are, [size] across.
  double cornerAt(double size) => artCorner(size, circle: widget.circle);

  List<BoxShadow> get shadow => widget.shadow;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: (_page?.flying.value ?? false) ? 0 : 1,
    child: DecoratedBox(
      decoration: BoxDecoration(boxShadow: widget.shadow),
      child: widget.child,
    ),
  );
}

/// A picture between where it was tapped, [from], and the top of the page
/// it opened, [to], as far along as [progress] says. Where it was tapped
/// may change on the way, as the list it was in does.
///
/// It is the picture as the page has it, scaled down, so that it is as
/// sharp as that one when it gets there. Its corners are cut as round as
/// they are where it was tapped and at the top of the page, [corners],
/// and in between, between the two; and the page's [shadow] comes in
/// under it.
class ArtInFlight extends StatelessWidget {
  const ArtInFlight({
    super.key,
    required this.from,
    required this.to,
    required this.progress,
    required this.picture,
    required this.corners,
    this.shadow = const [],
  });

  final ValueListenable<Rect> from;
  final Rect to;

  /// 0 where it was tapped, 1 at the top of the page.
  final Animation<double> progress;

  /// The picture, drawn as large as it is at the top of the page.
  final Widget picture;
  final (double, double) corners;
  final List<BoxShadow> shadow;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: IgnorePointer(
      child: ExcludeSemantics(
        child: AnimatedBuilder(
          animation: Listenable.merge([progress, from]),
          builder: (context, child) {
            final t = progress.value;
            final rect = Rect.lerp(from.value, to, t)!;
            final scale = to.width > 0 ? rect.width / to.width : 1.0;
            return Stack(
              children: [
                Positioned.fromRect(
                  rect: rect,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      boxShadow: [
                        for (final shadow in shadow)
                          shadow
                              .scale(scale)
                              .copyWith(
                                color: shadow.color.withValues(
                                  alpha: shadow.color.a * t,
                                ),
                              ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        lerpDouble(corners.$1, corners.$2, t)!,
                      ),
                      child: child,
                    ),
                  ),
                ),
              ],
            );
          },
          child: FittedBox(
            fit: BoxFit.fill,
            child: SizedBox.fromSize(size: to.size, child: picture),
          ),
        ),
      ),
    ),
  );
}
