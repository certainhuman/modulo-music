import 'package:material_ui/material_ui.dart';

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
  const ArtTakeoff({super.key, required this.size, required this.picture});

  final double size;

  /// The picture, [size] across.
  final Widget Function(double size) picture;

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

  /// Whether the picture has left its place to travel.
  set away(bool away) {
    if (mounted && away != _away) setState(() => _away = away);
  }

  /// The picture as it is drawn in its place, to draw on its way.
  Widget get picture => widget.picture(widget.size);

  @override
  Widget build(BuildContext context) =>
      Opacity(opacity: _away ? 0 : 1, child: picture);
}

/// The picture at the top of a page, where the one tapped to open the page
/// comes to rest.
class ArtLanding extends StatefulWidget {
  const ArtLanding({super.key, required this.child});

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

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: (_page?.flying.value ?? false) ? 0 : 1,
    child: widget.child,
  );
}

/// A picture between where it was tapped, [from], and the top of the page
/// it opened, [to], as far along as [progress] says.
class ArtInFlight extends StatelessWidget {
  const ArtInFlight({
    super.key,
    required this.from,
    required this.to,
    required this.progress,
    required this.picture,
  });

  final Rect from;
  final Rect to;

  /// 0 where it was tapped, 1 at the top of the page.
  final Animation<double> progress;
  final Widget picture;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: IgnorePointer(
      child: ExcludeSemantics(
        child: AnimatedBuilder(
          animation: progress,
          builder: (context, child) => Stack(
            children: [
              Positioned.fromRect(
                rect: Rect.lerp(from, to, progress.value)!,
                child: child!,
              ),
            ],
          ),
          child: FittedBox(fit: BoxFit.fill, child: picture),
        ),
      ),
    ),
  );
}
