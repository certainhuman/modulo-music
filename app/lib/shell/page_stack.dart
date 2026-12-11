import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/admin/admin_page.dart';
import 'package:modulo/features/artist/artist_screen.dart';
import 'package:modulo/features/collections/collection_view.dart';
import 'package:modulo/features/imports/imports_page.dart';
import 'package:modulo/features/library/album_page.dart';
import 'package:modulo/features/library/favorites_view.dart';
import 'package:modulo/features/library/playlists_view.dart';
import 'package:modulo/features/listening/listening_page.dart';
import 'package:modulo/features/search/album_preview_page.dart';
import 'package:modulo/features/search/search.dart';
import 'package:modulo/features/search/search_page.dart';
import 'package:modulo/features/search/youtube_music_lists.dart';
import 'package:modulo/features/settings/settings_page.dart';
import 'package:modulo/features/share/shared_links_page.dart';
import 'package:modulo/features/upgrades/upgrades_page.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_flight.dart';
import 'package:modulo/widgets/finger_drag.dart';

/// A page that can be opened on top of a section: an album, an artist or a
/// playlist.
@immutable
sealed class Place {
  const Place();
}

/// An album, in the library or not. At least one of the two is set.
final class AlbumPlace extends Place {
  const AlbumPlace({this.catalogId, this.musicbrainzId})
    : assert(catalogId != null || musicbrainzId != null);

  /// The album in the library.
  final String? catalogId;

  /// Its MusicBrainz release group, by which an album not in the library
  /// is looked at.
  final String? musicbrainzId;

  @override
  bool operator ==(Object other) =>
      other is AlbumPlace &&
      other.catalogId == catalogId &&
      other.musicbrainzId == musicbrainzId;

  @override
  int get hashCode => Object.hash(AlbumPlace, catalogId, musicbrainzId);
}

/// An artist. At least one of the two IDs is set.
final class ArtistPlace extends Place {
  const ArtistPlace({required this.name, this.catalogId, this.musicbrainzId})
    : assert(catalogId != null || musicbrainzId != null);

  /// The artist of a credit, if it leads anywhere.
  static ArtistPlace? of(ArtistCredit credit) => credit.canOpen
      ? ArtistPlace(
          name: credit.name,
          catalogId: credit.artistId,
          musicbrainzId: credit.musicbrainzId,
        )
      : null;

  /// Shown while the page loads, and for an artist only the library knows.
  final String name;
  final String? catalogId;

  /// What their page in MusicBrainz is found by. `null` for an artist only
  /// the library knows, as of music from the server's own folder.
  final String? musicbrainzId;

  // The same artist whatever name they were credited by.
  @override
  bool operator ==(Object other) =>
      other is ArtistPlace &&
      (musicbrainzId != null
          ? other.musicbrainzId == musicbrainzId
          : other.musicbrainzId == null && other.catalogId == catalogId);

  @override
  int get hashCode => Object.hash(ArtistPlace, musicbrainzId ?? catalogId);
}

/// The signed-in person's favorite songs.
final class FavoritesPlace extends Place {
  const FavoritesPlace();

  @override
  bool operator ==(Object other) => other is FavoritesPlace;

  @override
  int get hashCode => (FavoritesPlace).hashCode;
}

/// Settings: the account, the server, how things play and downloads.
final class SettingsPlace extends Place {
  const SettingsPlace();

  @override
  bool operator ==(Object other) => other is SettingsPlace;

  @override
  int get hashCode => (SettingsPlace).hashCode;
}

/// Administration: the server, its accounts and where audio comes from.
/// For administrators.
final class AdminPlace extends Place {
  const AdminPlace();

  @override
  bool operator ==(Object other) => other is AdminPlace;

  @override
  int get hashCode => (AdminPlace).hashCode;
}

/// The upgrades the signed-in person asked for, and how each is going.
final class UpgradesPlace extends Place {
  const UpgradesPlace();

  @override
  bool operator ==(Object other) => other is UpgradesPlace;

  @override
  int get hashCode => (UpgradesPlace).hashCode;
}

/// The share links the signed-in person made, and for an administrator
/// everyone's.
final class SharedLinksPlace extends Place {
  const SharedLinksPlace();

  @override
  bool operator ==(Object other) => other is SharedLinksPlace;

  @override
  int get hashCode => (SharedLinksPlace).hashCode;
}

/// Bringing in what the signed-in person had on another service, from its
/// export, and how each thing brought in is going.
final class ImportsPlace extends Place {
  const ImportsPlace();

  @override
  bool operator ==(Object other) => other is ImportsPlace;

  @override
  int get hashCode => (ImportsPlace).hashCode;
}

/// What the signed-in person has listened to lately: the last four weeks
/// or six months.
final class ListeningPlace extends Place {
  const ListeningPlace();

  @override
  bool operator ==(Object other) => other is ListeningPlace;

  @override
  int get hashCode => (ListeningPlace).hashCode;
}

/// An album or a playlist on YouTube Music that a search found, looked at
/// by reading its page.
final class LinkPlace extends Place {
  const LinkPlace({
    required this.link,
    required this.title,
    this.artist,
    this.picture,
    this.year,
    this.kind = 'Album',
    this.isPlaylist = false,
  });

  /// Its page.
  final String link;

  /// Shown while its page is read.
  final String title;

  /// An album's artist, or who made a playlist.
  final String? artist;
  final String? picture;

  /// An album's, as the search said.
  final String? year;

  /// Album, Single, EP or Playlist.
  final String kind;
  final bool isPlaylist;

  @override
  bool operator ==(Object other) => other is LinkPlace && other.link == link;

  @override
  int get hashCode => Object.hash(LinkPlace, link);
}

final class PlaylistPlace extends Place {
  const PlaylistPlace(this.id);

  final String id;

  @override
  bool operator ==(Object other) => other is PlaylistPlace && other.id == id;

  @override
  int get hashCode => Object.hash(PlaylistPlace, id);
}

/// A collection of albums and playlists.
final class CollectionPlace extends Place {
  const CollectionPlace(this.id);

  final String id;

  @override
  bool operator ==(Object other) => other is CollectionPlace && other.id == id;

  @override
  int get hashCode => Object.hash(CollectionPlace, id);
}

/// What each section has opened on top of itself, most recent last. Each
/// section keeps its own, so going elsewhere and back finds it as it was.
/// Whoever signs in next starts afresh.
class PageStacks extends Notifier<Map<Destination, List<Place>>> {
  @override
  Map<Destination, List<Place>> build() {
    ref.watch(sessionProvider.select((session) => session.value?.identity));
    return const {};
  }

  List<Place> of(Destination section) => state[section] ?? const [];

  /// Opens [place] on top of [section]. Opening what is already on top
  /// changes nothing.
  void push(Destination section, Place place) {
    final stack = of(section);
    if (stack.lastOrNull == place) return;
    state = {
      ...state,
      section: [...stack, place],
    };
  }

  /// Goes back to what was under the page on top of [section].
  void pop(Destination section) {
    final stack = of(section);
    if (stack.isEmpty) return;
    state = {...state, section: stack.sublist(0, stack.length - 1)};
  }

  /// Goes back to [section]'s own page.
  void popToRoot(Destination section) {
    if (of(section).isEmpty) return;
    state = {...state}..remove(section);
  }

  /// Takes [place] out of every section, as when a playlist is deleted.
  void forget(Place place) {
    state = {
      for (final MapEntry(key: section, value: stack) in state.entries)
        section: [
          for (final open in stack)
            if (open != place) open,
        ],
    };
  }
}

final pageStacksProvider =
    NotifierProvider<PageStacks, Map<Destination, List<Place>>>(PageStacks.new);

/// Opens [place] on top of the section on screen.
void openPlace(WidgetRef ref, Place place) {
  final section = ref.read(selectedDestinationProvider);
  ref.read(pageStacksProvider.notifier).push(section, place);
}

/// Opens [place] in the library, whatever is on screen: what the sidebar's
/// list of the library opens.
void openInLibrary(WidgetRef ref, Place place) {
  ref.read(pageStacksProvider.notifier).push(Destination.library, place);
  ref.read(selectedDestinationProvider.notifier).select(Destination.library);
}

/// Shows Search's own page, ready to type in.
void goToSearch(WidgetRef ref) {
  ref.read(pageStacksProvider.notifier).popToRoot(Destination.search);
  ref.read(selectedDestinationProvider.notifier).select(Destination.search);
  ref.read(searchFieldRequestsProvider.notifier).request();
}

/// Shows the library's own page.
void goToLibrary(WidgetRef ref) {
  ref.read(pageStacksProvider.notifier).popToRoot(Destination.library);
  ref.read(selectedDestinationProvider.notifier).select(Destination.library);
}

/// Goes back from the page on top of the section on screen.
void goBack(WidgetRef ref) => ref
    .read(pageStacksProvider.notifier)
    .pop(ref.read(selectedDestinationProvider));

/// A page open over a section, kept for as long as it is: under whatever
/// is opened over it, it stays scrolled where it was.
class _OpenPage {
  _OpenPage(this.place);

  final Place place;
  final art = PageArt();
  final box = GlobalKey();
}

/// How a page of a section is drawn just now.
enum _Showing {
  /// Under other pages, or the section's own page under them: kept, not
  /// drawn.
  hidden,

  /// On top, and still.
  still,

  /// Coming in over another, going back off it, or held by a finger
  /// between the two.
  moving,

  /// What the page on the move is over.
  under,
}

/// A cover on its way between the tile that was tapped and the top of the
/// page it opened.
class _Flight {
  _Flight(this.page, this.takeoff, ArtLandingState landing, Rect from, this.to)
    : from = ValueNotifier(from),
      corners = (takeoff.corner, landing.cornerAt(to.width)),
      shadow = landing.shadow;

  final _OpenPage page;

  /// The picture that was tapped, kept out of sight while this is on its
  /// way: or the one that has taken its place, as when its list changed.
  ArtTakeoffState takeoff;

  /// Where that is.
  final ValueNotifier<Rect> from;
  final Rect to;

  /// How round its corners are where it was tapped, and at the top of the
  /// page.
  final (double, double) corners;

  /// The shadow under the picture at the top of the page.
  final List<BoxShadow> shadow;
}

/// Shows [section]'s own page, [root], and what has been opened on top of
/// it. Everything under the page on top is kept, so that going back finds it
/// scrolled where it was.
///
/// On a phone a page slides in from the side over the one before, and back
/// off it. It can be dragged back by a finger anywhere on it, and Android's
/// own back gesture shows what is under it before letting go. In a wide
/// window pages fade, and only the back button, the keys and the system's
/// back go back.
class SectionHost extends ConsumerStatefulWidget {
  const SectionHost({super.key, required this.section, required this.root});

  final Destination section;
  final Widget root;

  @override
  ConsumerState<SectionHost> createState() => _SectionHostState();
}

class _SectionHostState extends ConsumerState<SectionHost>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  /// What is open, the first opened first, as [PageStacks] has it.
  late List<_OpenPage> _open;

  /// The page gone back from, drawn over the rest until it is out of sight.
  _OpenPage? _leaving;

  /// How far in the page on the move is: 1 in its place, 0 out of sight.
  late final _slide = AnimationController(vsync: this, value: 1)
    ..addListener(_follow);

  /// How far Android's back gesture has pulled the page on top away.
  late final _peek = AnimationController(vsync: this);

  /// Whether two pages show: one moving, and the one under it.
  bool _between = false;

  /// Whether a finger has hold of the page on top.
  bool _dragging = false;

  /// Whether Android's back gesture has.
  bool _peeking = false;

  /// Whether the finger now down is where the system's own gestures start.
  bool _atEdge = false;
  SwipeEdge _edge = SwipeEdge.left;

  /// The picture tapped a moment ago, in case the tap opens a page.
  ArtTakeoffState? _tapped;
  _Flight? _flight;

  final _rootArt = PageArt();
  final _rootBox = GlobalKey();
  double _width = 0;

  /// The size the section was last laid out at: what is on screen.
  Size _size = Size.zero;
  ModalRoute<Object?>? _route;

  PageStacks get _stacks => ref.read(pageStacksProvider.notifier);

  bool get _shown => ref.read(selectedDestinationProvider) == widget.section;

  bool get _narrow => MediaQuery.sizeOf(context).width < desktopBreakpoint;

  @override
  void initState() {
    super.initState();
    _open = [for (final place in _stacks.of(widget.section)) _OpenPage(place)];
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _slide.dispose();
    _peek.dispose();
    super.dispose();
  }

  /// Leaves everything where it ends up, at once.
  void _settle() {
    _slide
      ..stop()
      ..value = 1;
    _peek
      ..stop()
      ..value = 0;
    _leaving = null;
    _between = false;
    _dragging = false;
    _peeking = false;
    _land();
  }

  void _settled() {
    if (mounted) setState(_settle);
  }

  /// Long enough to be seen to move, however little is left to do.
  static Duration _time(Duration wanted) =>
      wanted < Motion.hover ? Motion.hover : wanted;

  /// Shows what [PageStacks] now has open on this section.
  void _sync(List<Place> next) {
    final now = [for (final page in _open) page.place];
    if (listEquals(now, next)) return;
    var same = 0;
    while (same < now.length && same < next.length && now[same] == next[same]) {
      same++;
    }
    final moves = !Motion.reduced(context);
    if (same == now.length && next.length == now.length + 1) {
      // One more: it comes in over the rest.
      final page = _OpenPage(next.last)..art.takeoff = _tapped;
      _tapped = null;
      setState(() {
        _settle();
        _open = [..._open, page];
        _between = moves;
      });
      if (!moves) return;
      _slide.value = 0;
      _slide
          .animateTo(1, duration: Motion.slide, curve: Motion.enter)
          .then((_) => _settled());
      // Once it is laid out, and its picture's place is known.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _open.lastOrNull != page || !_slide.isAnimating) return;
        setState(() => _takeOff(page));
      });
    } else if (same == next.length) {
      // Back, a page or all the way: the page on top leaves, and any
      // between it and where back leads go with it.
      final leaving = _open.last;
      final held = _dragging || _peeking;
      final from = _leaving == null ? _slide.value : 1.0;
      setState(() {
        if (!moves) {
          _settle();
        } else {
          _slide.stop();
          _dragging = false;
          _peeking = false;
          if (_flight?.page != leaving) _land();
          _leaving = leaving;
          _between = true;
        }
        _open = _open.sublist(0, same);
      });
      if (!moves) return;
      _slide.value = from;
      // A finger that had hold of it has its picture on the way already.
      if (!held && next.length == now.length - 1) _takeOff(leaving);
      _slide
          .animateTo(
            0,
            duration: _time(Motion.slide * from),
            curve: held ? Curves.easeOut : Motion.leave,
          )
          .then((_) => _settled());
    } else {
      // Something else, as when a playlist that was open is deleted.
      setState(() {
        _settle();
        _open = [
          ..._open.take(same),
          for (final place in next.skip(same)) _OpenPage(place),
        ];
      });
    }
  }

  // --- Pictures ----------------------------------------------------------

  void _noteTapped(ArtTakeoffState takeoff) {
    _tapped = takeoff;
    // Only a page opened by this very tap takes it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_tapped == takeoff) _tapped = null;
    });
  }

  /// Sends the picture that opened [page] on its way between where it was
  /// tapped and the top of the page, if both are there to be seen.
  void _takeOff(_OpenPage page) {
    _land();
    final tapped = page.art.takeoff;
    final landing = page.art.landing;
    if (tapped == null || landing == null || !_narrow) return;
    if (!landing.mounted || _peek.value > 0) return;
    final to = _onScreen(landing);
    final (takeoff, from) = _find(tapped) ?? (null, null);
    if (takeoff == null || from == null || to == null) return;
    _flight = _Flight(page, takeoff, landing, from, to);
    takeoff.away = true;
    page.art.flying.value = true;
  }

  /// Keeps a picture on its way going to where the one tapped is now. The
  /// page under one going back may only now be catching up with what
  /// changed while it was out of sight, as the library does when an album
  /// was taken out of it and put back: the tile tapped moves, or another
  /// takes its place.
  void _follow() {
    final flight = _flight;
    // Only on the way: not as everything is put where it ends up.
    if (flight == null || !(_slide.isAnimating || _dragging)) return;
    final (now, rect) = _find(flight.takeoff) ?? (null, null);
    if (now == null || rect == null) {
      // Gone from its list, or out of sight: the page's own picture stays
      // on it.
      setState(_land);
      return;
    }
    if (now != flight.takeoff) {
      flight.takeoff.away = false;
      now.away = true;
      flight.takeoff = now;
    }
    flight.from.value = rect;
  }

  /// The picture [tapped], or the one on screen that took its place, and
  /// where it is.
  (ArtTakeoffState, Rect)? _find(ArtTakeoffState tapped) {
    for (final takeoff in tapped.current) {
      if (_onScreen(takeoff) case final rect?) return (takeoff, rect);
    }
    return null;
  }

  /// Where [art] is on its page, if that is on screen at all.
  Rect? _onScreen(State art) {
    final rect = ArtFlightScope.rectOf(art.context);
    if (rect == null) return null;
    return (Offset.zero & _size).overlaps(rect) ? rect : null;
  }

  /// Puts a picture that was on its way back in its place.
  void _land() {
    final flight = _flight;
    if (flight == null) return;
    _flight = null;
    flight.takeoff.away = false;
    flight.page.art.flying.value = false;
  }

  // --- A finger dragging the page on top back -----------------------------

  void _dragDown(DragDownDetails details) {
    // Where the system has a gesture of its own, as Android's back gesture
    // from either edge of the screen, the drag is the system's: it shows
    // what is under the page in its own way.
    final edges = MediaQuery.systemGestureInsetsOf(context);
    final across = details.globalPosition.dx;
    _atEdge =
        across < edges.left ||
        across > MediaQuery.sizeOf(context).width - edges.right;
  }

  void _dragStart(DragStartDetails details) {
    if (_open.isEmpty || _leaving != null || _peeking || _atEdge) return;
    _slide.stop();
    setState(() {
      _dragging = true;
      _between = true;
      _takeOff(_open.last);
    });
  }

  void _dragUpdate(DragUpdateDetails details) {
    if (!_dragging || _width <= 0) return;
    _slide.value = (_slide.value - (details.primaryDelta ?? 0) / _width).clamp(
      0.0,
      1.0,
    );
  }

  void _dragEnd(DragEndDetails details) {
    if (!_dragging) return;
    final speed = details.primaryVelocity ?? 0;
    final back = speed.abs() > Motion.flick ? speed > 0 : _slide.value < 0.5;
    if (back) {
      // It leaves from where the finger left it.
      _stacks.pop(widget.section);
    } else {
      _dragCancel();
    }
  }

  void _dragCancel() {
    if (!_dragging) return;
    _dragging = false;
    if (Motion.reduced(context) || _slide.value == 1) {
      setState(_settle);
      return;
    }
    _slide
        .animateTo(
          1,
          duration: _time(Motion.slide * (1 - _slide.value)),
          curve: Motion.enter,
        )
        .then((_) => _settled());
  }

  // --- Android's back gesture ---------------------------------------------

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (!mounted || !_shown || _open.isEmpty || _leaving != null) return false;
    // Something over the shell, such as the player, goes back first.
    if (!(_route?.isCurrent ?? true)) return false;
    // Without the preview, the gesture still goes back when let go.
    if (Motion.reduced(context)) return false;
    _edge = backEvent.swipeEdge;
    setState(() {
      // From a finger too, if it had begun to drag the page: the gesture
      // is the system's from here.
      _settle();
      _peeking = true;
      _between = true;
    });
    _peek.value = backEvent.progress;
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (_peeking) _peek.value = backEvent.progress;
  }

  @override
  void handleCommitBackGesture() {
    if (_peeking) _stacks.pop(widget.section);
  }

  @override
  void handleCancelBackGesture() {
    if (!_peeking) return;
    _peeking = false;
    _peek
        .animateBack(0, duration: Motion.page, curve: Motion.enter)
        .then((_) => _settled());
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      pageStacksProvider.select((stacks) => stacks[widget.section]),
      (_, next) => _sync(next ?? const []),
    );
    // Kept while another section shows, when back is not this one's to
    // answer.
    final shown = ref.watch(
      selectedDestinationProvider.select((it) => it == widget.section),
    );
    final narrow = _narrow;
    final top = _open.lastOrNull;
    final moving = _leaving ?? (_between ? top : null);
    // What the page on the move is over; `null` is the section's own page.
    final under = _leaving != null
        ? top
        : _open.length >= 2
        ? _open[_open.length - 2]
        : null;
    _Showing showing(_OpenPage? page) {
      if (moving == null) return page == top ? _Showing.still : _Showing.hidden;
      if (page == moving) return _Showing.moving;
      return page == under ? _Showing.under : _Showing.hidden;
    }

    Widget layer(_OpenPage? page) => _PageLayer(
      key: page == null ? const ValueKey('root') : ObjectKey(page),
      showing: showing(page),
      // Where back and forward lead is what can be pressed, and what
      // assistive technology is told about, from the moment they lead
      // there.
      active: page == top,
      slide: _slide,
      peek: _peek,
      edge: _edge,
      narrow: narrow,
      art: page?.art ?? _rootArt,
      box: page?.box ?? _rootBox,
      onTakeoff: _noteTapped,
      child: page == null ? widget.root : PlaceView(place: page.place),
    );

    return PopScope(
      // The system back gesture goes back a page before it leaves.
      canPop: !shown || top == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && shown && top != null) _stacks.pop(widget.section);
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          _width = constraints.maxWidth;
          _size = constraints.biggest;
          return FingerDrag(
            axis: Axis.horizontal,
            // Only with a page to go back from: a section's own page
            // keeps its sideways drags to itself. And only on a phone,
            // where pages slide.
            enabled: shown && top != null && narrow,
            onDown: _dragDown,
            onStart: _dragStart,
            onUpdate: _dragUpdate,
            onEnd: _dragEnd,
            onCancel: _dragCancel,
            child: Stack(
              fit: StackFit.expand,
              children: [
                layer(null),
                for (final page in _open) layer(page),
                if (_leaving case final leaving?) layer(leaving),
                if (_flight case final flight?)
                  ArtInFlight(
                    key: ObjectKey(flight),
                    from: flight.from,
                    to: flight.to,
                    progress: _slide,
                    picture: flight.takeoff.drawnAt(flight.to.width),
                    corners: flight.corners,
                    shadow: flight.shadow,
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// One page of a section, drawn as [showing] says: where the slide and
/// Android's back gesture have it, or not at all.
class _PageLayer extends StatelessWidget {
  const _PageLayer({
    super.key,
    required this.showing,
    required this.active,
    required this.slide,
    required this.peek,
    required this.edge,
    required this.narrow,
    required this.art,
    required this.box,
    required this.onTakeoff,
    required this.child,
  });

  final _Showing showing;

  /// Whether it is where the section now is.
  final bool active;
  final Animation<double> slide;
  final Animation<double> peek;

  /// The side Android's back gesture came from.
  final SwipeEdge edge;
  final bool narrow;
  final PageArt art;
  final GlobalKey box;
  final ValueChanged<ArtTakeoffState> onTakeoff;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hidden = showing == _Showing.hidden;
    // The same widgets around the page whatever it is doing, so that it
    // keeps its state from one to the next.
    return Offstage(
      offstage: hidden,
      child: TickerMode(
        enabled: !hidden,
        child: ExcludeFocus(
          excluding: !active,
          child: IgnorePointer(
            ignoring: !active,
            child: ExcludeSemantics(
              excluding: !active,
              child: LayoutBuilder(
                builder: (context, constraints) => AnimatedBuilder(
                  animation: Listenable.merge([slide, peek]),
                  builder: (context, child) =>
                      _placed(constraints.maxWidth, child),
                  child: RepaintBoundary(
                    // Pages have no background of their own: one over
                    // another would show through. Material rather than a
                    // plain color: rows' ink shows on it.
                    child: Material(
                      key: box,
                      color: ModuloColors.of(context).panel,
                      child: ArtFlightScope(
                        art: art,
                        box: box,
                        onTakeoff: onTakeoff,
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _placed(double width, Widget? child) {
    final arrived = slide.value;
    final pulled = peek.value;
    var across = 0.0;
    var scale = 1.0;
    var opacity = 1.0;
    var shade = 0.0;
    switch (showing) {
      case _Showing.moving:
        if (narrow) {
          across = (1 - arrived) * width;
        } else {
          opacity = arrived;
        }
        // Pulled by the system's gesture: a little smaller, and toward
        // the finger, so that what is under it shows around it.
        scale = 1 - 0.1 * pulled;
        across += (edge == SwipeEdge.left ? 1 : -1) * pulled * (width / 20 - 8);
      case _Showing.under when narrow:
        // Set back and in shadow, the more so the more it is covered.
        across = -0.25 * width * arrived * (1 - pulled);
        shade = 0.5 * arrived * (1 - 0.6 * pulled);
      case _Showing.under || _Showing.still || _Showing.hidden:
        break;
    }
    return Transform.translate(
      offset: Offset(across, 0),
      child: Transform.scale(
        scale: scale,
        child: Opacity(
          opacity: opacity,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28 * pulled),
            clipBehavior: pulled > 0 ? Clip.antiAlias : Clip.none,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(color: Color.fromRGBO(0, 0, 0, shade)),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// The page for [place].
class PlaceView extends StatelessWidget {
  const PlaceView({super.key, required this.place});

  final Place place;

  @override
  Widget build(BuildContext context) => switch (place) {
    final AlbumPlace album => AlbumScreen(place: album),
    final ArtistPlace artist => ArtistScreen(place: artist),
    PlaylistPlace(:final id) => PlaylistPage(playlistId: id),
    CollectionPlace(:final id) => CollectionView(collectionId: id),
    final LinkPlace found => LinkPreviewPage(place: found),
    FavoritesPlace() => const FavoritesPage(),
    SettingsPlace() => const SettingsPage(),
    AdminPlace() => const AdminPage(),
    UpgradesPlace() => const UpgradesPage(),
    SharedLinksPlace() => const SharedLinksPage(),
    ImportsPlace() => const ImportsPage(),
    ListeningPlace() => const ListeningPage(),
  };
}

/// An album: its page in the library if it is there, and otherwise as
/// adding it would bring it in. Adding it from here, or finding it was added
/// meanwhile, turns the one into the other.
class AlbumScreen extends ConsumerWidget {
  const AlbumScreen({super.key, required this.place});

  final AlbumPlace place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final musicbrainzId = place.musicbrainzId;
    final catalogId =
        place.catalogId ??
        catalogIdOf(
          ref,
          musicbrainzId!,
          ref.watch(albumPreviewProvider(musicbrainzId)).value?.catalogId,
        );
    return catalogId != null
        ? AlbumPage(key: ValueKey(catalogId), albumId: catalogId)
        : AlbumPreviewPage(musicbrainzId: musicbrainzId!);
  }
}
