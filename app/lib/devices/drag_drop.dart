import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show
        Drag,
        DragEndDetails,
        DragUpdateDetails,
        GestureMultiDragStartCallback,
        ImmediateMultiDragGestureRecognizer,
        MultiDragGestureRecognizer,
        PointerDeviceKind;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/devices/device_glyph.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/device_room.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/playlist_actions.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';

/// Something that can be played, picked up to be dropped where it is to
/// go: on a device, to play there, or on what is to be done with it.
@immutable
class Playable {
  const Playable({
    required this.title,
    required this.items,
    this.art,
    this.count = 1,
    this.share,
    this.radio,
    this.radioFirst,
    this.song,
    this.albumId,
    this.playlistId,
    this.picture,
    this.current = false,
    this.queued,
    this.picked,
  });

  /// A song of the library or of a playlist.
  factory Playable.song(ListedTrack listed) {
    final item = QueueItem.listed(listed);
    return Playable(
      title: listed.track.title,
      items: () => [item],
      art: item.art,
      share: (ShareKind.song, listed.track.id),
      radio: TrackSeed(listed.track.id),
      radioFirst: item,
      song: listed,
    );
  }

  /// Songs picked together in a list, all of them where they are dropped,
  /// in [songs]' order. Radio from them is built around them all, the
  /// first counting most, and starts with the first.
  factory Playable.several(List<Playable> songs) {
    if (songs.length == 1) return songs.single;
    final first = songs.first;
    final seeds = [
      for (final song in songs)
        ?switch (song.radio) {
          TrackSeed(:final trackId) => trackId,
          RecordingSeed(:final musicbrainzId) => musicbrainzId,
          _ => null,
        },
    ].take(_seedsAtMost).toList();
    return Playable(
      title: '${songs.length} songs',
      // Each as it would be on its own, fetched once as it is.
      items: () async => [for (final song in songs) ...await song.forPlaying()],
      queued: () async => [for (final song in songs) ...await song.forQueue()],
      art: first.art,
      count: songs.length,
      // The latest of those it is built around count most.
      radio: seeds.isEmpty ? null : RecentSeed(seeds.reversed.toList()),
      radioFirst: first.radioFirst,
      picked: List.unmodifiable(songs),
    );
  }

  /// How many of several songs radio from them is built around at most.
  static const _seedsAtMost = 25;

  /// What the player has. Dropped on a device, it moves there.
  factory Playable.current(QueueItem item) => Playable(
    title: item.track.title,
    items: () => [item],
    art: item.art,
    share: (ShareKind.song, item.track.id),
    radio: TrackSeed(item.track.id),
    radioFirst: item,
    song: item.listed,
    current: true,
  );

  /// A playlist, or the favorite songs at [place], its songs fetched when
  /// it is dropped.
  factory Playable.playlist(
    ProviderContainer container,
    Place place, {
    required String title,
    CollectionArt? art,
    int count = 2,
  }) {
    final id = switch (place) {
      PlaylistPlace(:final id) => id,
      _ => null,
    };
    return Playable(
      title: title,
      items: () => playlistSongs(container, place),
      picture: art == null
          ? null
          : (size) => CollectionArtView(art: art, size: size),
      count: count,
      share: id == null ? null : (ShareKind.playlist, id),
      radio: id == null ? null : PlaylistSeed(id),
      playlistId: id,
    );
  }

  /// An album, its songs fetched when it is dropped.
  factory Playable.album(ProviderContainer container, Album album) =>
      Playable.catalogAlbum(
        container,
        album.id,
        title: album.title,
        count: album.trackCount ?? 1,
      );

  /// An album of the catalog known by its ID and [title], as one found or
  /// suggested is, its songs fetched when it is dropped.
  factory Playable.catalogAlbum(
    ProviderContainer container,
    String albumId, {
    required String title,
    int count = 1,
  }) => Playable(
    title: title,
    items: () async =>
        albumItems(await container.read(albumProvider(albumId).future)),
    art: ArtSource.album(albumId),
    count: count,
    share: (ShareKind.album, albumId),
    radio: AlbumSeed(albumId),
    albumId: albumId,
  );

  final String title;

  /// Its songs, as the queue holds them, fetched once asked for.
  final FutureOr<List<QueueItem>> Function() items;
  final ArtSource? art;

  /// How many songs it has, as far as known.
  final int count;

  /// What a link to it shares.
  final (ShareKind, String)? share;

  /// Radio from it, and the song that starts it, if any.
  final RadioSeed? radio;
  final QueueItem? radioFirst;

  /// The one song it is, which can be liked.
  final ListedTrack? song;

  /// The album it is, which can be downloaded.
  final String? albumId;

  /// The playlist it is, which can be downloaded.
  final String? playlistId;

  /// Its picture where that is not a cover, as a playlist's covers are.
  final Widget Function(double size)? picture;

  /// Whether it is what the player has.
  final bool current;

  /// The songs it is, where it is several picked together, in their list's
  /// order.
  final List<Playable>? picked;

  /// What it is called where what is done with it is said: its title in
  /// quotes, or how many songs it is where it is several picked together,
  /// as in `Put 3 songs after "Lucky"`.
  String get named => picked == null ? '"$title"' : '$count songs';

  /// Its songs as a queue takes them at once, where that is not [items]: a
  /// song found in a search goes in as one to be streamed, made ready as it
  /// comes up, rather than once the server has made it ready.
  final FutureOr<List<QueueItem>> Function()? queued;

  /// Its songs for a queue, fetched once, from when it is picked up (see
  /// [warm]): where it is dropped need not wait for them.
  Future<List<QueueItem>> forQueue() =>
      _fetched[this] ??= _fetch(queued ?? items);

  /// Its songs to play now, or to keep in a playlist: [items], made ready
  /// where a queue would take them as they are.
  Future<List<QueueItem>> forPlaying() =>
      queued == null ? forQueue() : Future.sync(items);

  /// Starts fetching its songs for a queue, as it is picked up.
  void warm() =>
      unawaited(forQueue().then<void>((_) {}, onError: (Object _) {}));

  Future<List<QueueItem>> _fetch(FutureOr<List<QueueItem>> Function() get) {
    final fetching = Future.sync(get);
    // Not kept where it failed: the next drop asks again.
    fetching.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_fetched[this], fetching)) _fetched[this] = null;
      },
    );
    return fetching;
  }
}

/// The songs of each [Playable] for a queue, once fetched.
final _fetched = Expando<Future<List<QueueItem>>>('songs');

/// What is being dragged, if anything: while it is, the player bar holds
/// the devices it can go to, Radio and Playlist, and what is pinned in the
/// sidebar takes it. Typed keys find a playlist, Enter adds it there, and
/// Esc puts it back.
final draggingProvider = NotifierProvider<Dragging, Playable?>(Dragging.new);

class Dragging extends Notifier<Playable?> {
  /// What was dragged last, for what still shows of it as it lands.
  Playable? last;

  bool _hooked = false;

  @override
  Playable? build() {
    ref.onDispose(() {
      _unhook();
      _putBack?.cancel();
    });
    return null;
  }

  void start(Playable playable) {
    last = playable;
    _reset();
    ref.read(typedProvider.notifier).set('');
    // Opened by the drag before, it stays for this one.
    _putBack?.cancel();
    _putBack = null;
    ref
        .read(shiftHeldProvider.notifier)
        .set(HardwareKeyboard.instance.isShiftPressed);
    state = playable;
    if (!_hooked) {
      HardwareKeyboard.instance.addHandler(_onKey);
      _hooked = true;
    }
  }

  void end() {
    if (state == null) return;
    state = null;
    _unhook();
    _reset();
    if (!_openedUpNext) return;
    // Up next goes back to what was there once what went into it has
    // landed, and at once where nothing did.
    if (ref.read(landedProvider) == upNextDropId) {
      _putBack = Timer(Landed.lasts, _putPanelBack);
    } else {
      _putPanelBack();
    }
  }

  /// What was open at the right before the drag opened Up next there:
  /// `null` where nothing was.
  RightPanel? _panelBefore;
  bool _openedUpNext = false;
  Timer? _putBack;

  /// Opens Up next for the rest of the drag, to drop between its songs:
  /// at the right where nothing is open there, and otherwise beside what
  /// is, which stays. It goes as the drag ends.
  void openUpNext() {
    final panel = ref.read(rightPanelProvider);
    if (state == null || panel == RightPanel.queue) return;
    if (!_openedUpNext) {
      _panelBefore = panel;
      _openedUpNext = true;
    }
    if (panel == null) {
      ref.read(rightPanelProvider.notifier).show(RightPanel.queue);
    } else {
      ref.read(upNextBesideProvider.notifier).set(true);
    }
    lookForDropPlaceAgain();
  }

  void _putPanelBack() {
    _putBack?.cancel();
    _putBack = null;
    if (!_openedUpNext) return;
    _openedUpNext = false;
    final before = _panelBefore;
    _panelBefore = null;
    if (ref.read(upNextBesideProvider)) {
      ref.read(upNextBesideProvider.notifier).set(false);
      return;
    }
    // Not where something else has been opened since.
    if (ref.read(rightPanelProvider) != RightPanel.queue) return;
    final panels = ref.read(rightPanelProvider.notifier);
    before == null ? panels.close() : panels.show(before);
  }

  /// What is open goes with the drag; what was typed and whose queue is
  /// open stay as it lands, which shows them.
  void _reset() {
    ref.read(dropOverProvider.notifier).clear();
    ref.read(chooserOpenProvider.notifier).set(false);
    ref.read(shiftHeldProvider.notifier).set(false);
    ref.read(dropPointerProvider).value = null;
  }

  void _unhook() {
    if (!_hooked) return;
    HardwareKeyboard.instance.removeHandler(_onKey);
    _hooked = false;
  }

  /// Keys while something is dragged: Shift changes what a device does
  /// with it, as it is said; letters find a playlist among them all, Enter
  /// adds it to the one found, and Esc forgets what was typed, and then
  /// puts what is dragged back.
  bool _onKey(KeyEvent event) {
    final playable = state;
    if (playable == null) return false;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight) {
      ref
          .read(shiftHeldProvider.notifier)
          .set(HardwareKeyboard.instance.isShiftPressed);
      return false;
    }
    if (event is KeyUpEvent) return false;
    final typed = ref.read(typedProvider);
    if (key == LogicalKeyboardKey.escape) {
      if (typed.isNotEmpty) {
        ref.read(typedProvider.notifier).set('');
      } else {
        _trip?.cancel();
      }
      return true;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final enter = _trip?.enter;
      if (enter == null) return false;
      enter();
      return true;
    }
    // What plays goes to a device, and is found among them by eye.
    if (playable.current) return false;
    if (key == LogicalKeyboardKey.backspace) {
      if (typed.isEmpty) return false;
      ref
          .read(typedProvider.notifier)
          .set(typed.substring(0, typed.length - 1));
      return true;
    }
    final keyboard = HardwareKeyboard.instance;
    final character = event.character;
    if (character == null ||
        character.isEmpty ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed ||
        character.codeUnitAt(0) < 0x20 ||
        character.codeUnitAt(0) == 0x7f) {
      return false;
    }
    if (character.trim().isEmpty && typed.isEmpty) return true;
    ref.read(typedProvider.notifier).set(typed + character);
    ref.read(chooserOpenProvider.notifier).set(true);
    return true;
  }
}

/// A value held while something is dragged.
class Held<T> extends Notifier<T> {
  Held(this._initial);

  final T _initial;

  @override
  T build() => _initial;

  void set(T value) => state = value;
}

/// Whether a drag has opened Up next beside the panel open at the right,
/// over the page's edge, rather than in that panel's place.
final upNextBesideProvider = NotifierProvider<Held<bool>, bool>(
  () => Held(false),
);

/// Whether Shift is held while something is dragged: a device then adds
/// it to its queue rather than playing it.
final shiftHeldProvider = NotifierProvider<Held<bool>, bool>(() => Held(false));

/// What has been typed while dragging, to find a playlist by.
final typedProvider = NotifierProvider<Held<String>, String>(() => Held(''));

/// Whether the playlists are open over Playlist in the bar.
final chooserOpenProvider = NotifierProvider<Held<bool>, bool>(
  () => Held(false),
);

/// How the open Up next names itself as a place things are dropped.
const upNextDropId = 'up next';

/// Where the pointer is while something is dragged, in the window.
final dropPointerProvider = Provider<ValueNotifier<Offset?>>((ref) {
  final pointer = ValueNotifier<Offset?>(null);
  ref.onDispose(pointer.dispose);
  return pointer;
});

/// What something dragged is over, which says what dropping it there does.
@immutable
class DropOver {
  const DropOver(this.id, this.says);

  final Object id;
  final String Function(Playable playable, {required bool shift}) says;
}

final dropOverProvider = NotifierProvider<DropOvers, DropOver?>(DropOvers.new);

class DropOvers extends Notifier<DropOver?> {
  @override
  DropOver? build() => null;

  void over(DropOver over) => state = over;

  /// Off [id], if it is what it was over.
  void left(Object id) {
    if (state?.id == id) state = null;
  }

  void clear() => state = null;

  /// Whether it is still kept, rather than gone with the app.
  bool get alive => ref.mounted;
}

/// The place something was just dropped on, while it lands there.
final landedProvider = NotifierProvider<Landed, Object?>(Landed.new);

class Landed extends Notifier<Object?> {
  Timer? _timer;

  /// How long what took it shows that it did.
  static const lasts = Duration(milliseconds: 700);

  @override
  Object? build() {
    ref.onDispose(() => _timer?.cancel());
    return null;
  }

  void land(Object id) {
    _timer?.cancel();
    state = id;
    _timer = Timer(lasts, () => state = null);
  }
}

/// Those of [playlists] that can be added to whose names have [typed] in
/// them, as the playlists over Playlist in the bar show them.
List<Playlist> playlistsFound(List<Playlist>? playlists, String typed) {
  final words = typed.trim().toLowerCase();
  return [
    for (final playlist in playlists ?? const <Playlist>[])
      if (playlist.canEdit &&
          (words.isEmpty || playlist.name.toLowerCase().contains(words)))
        playlist,
  ];
}

/// The drag under way, from being picked up to where it lands.
_Trip? _trip;

class _Trip {
  _Trip({
    required this.container,
    required this.home,
    required this.overlay,
    required this.reduced,
  });

  final ProviderContainer container;

  /// Where it was picked up, in the window: it glides back there if it is
  /// dropped where nothing takes it.
  final Rect? home;
  final OverlayState? overlay;
  final bool reduced;

  _TripDrag? drag;
  Offset? pointer;

  /// Where a place took it, in the window.
  Rect? landedAt;

  /// What Enter does: drops it on the playlist found by what was typed.
  VoidCallback? enter;

  bool _done = false;

  void moved(Offset to) {
    pointer = to;
    container.read(dropPointerProvider).value = to;
  }

  /// Puts it back where it came from.
  void cancel() => drag?.cancel();

  /// Drops it on the place at [rect], [id], as though let go there.
  void dropAt(Rect rect, Object id) {
    landedAt = rect;
    container.read(landedProvider.notifier).land(id);
    drag?.cancel();
  }

  /// Looks again for what is under the pointer, as a list under it has
  /// moved.
  void lookAgain() {
    final at = pointer;
    if (at == null || _done) return;
    drag?.nudge(at);
  }

  void finish() {
    if (_done) return;
    _done = true;
    if (identical(_trip, this)) _trip = null;
    container.read(draggingProvider.notifier).end();
    final overlay = this.overlay;
    final pointer = this.pointer;
    if (reduced || overlay == null || !overlay.mounted || pointer == null) {
      return;
    }
    // From where its cover was, under the pointer.
    const half = PlayableGhost.size / 2;
    final from = pointer - const Offset(half - 2, half - 2);
    final landed = landedAt;
    final home = this.home;
    final playable = container.read(draggingProvider.notifier).last;
    if (playable == null) return;
    if (landed != null) {
      _glide(overlay, playable, from, landed.center, 0.35, 260);
    } else if (home != null) {
      _glide(
        overlay,
        playable,
        from,
        Offset(home.left + math.min(60, home.width / 2), home.center.dy),
        0.8,
        300,
      );
    }
  }
}

/// Looks again for the place under the pointer, as what is under it moved
/// while it stayed: a list scrolled, or opened under it. Once the frame is
/// laid out, so that what is under it is where it shows.
void lookForDropPlaceAgain() {
  if (_trip == null || _lookingAgain) return;
  _lookingAgain = true;
  SchedulerBinding.instance
    ..addPostFrameCallback((_) {
      _lookingAgain = false;
      _trip?.lookAgain();
    })
    ..ensureVisualUpdate();
}

bool _lookingAgain = false;

/// The drag a [_MouseDraggable] gives, which ends the [_Trip] however it
/// ends, even where what was picked up has gone from the screen, and which
/// Esc can call off.
class _TripDrag implements Drag {
  _TripDrag(this._inner, this._trip);

  final Drag _inner;
  final _Trip _trip;
  bool _done = false;

  @override
  void update(DragUpdateDetails details) {
    if (_done) return;
    _inner.update(details);
    _trip.moved(details.globalPosition);
  }

  /// Moves it nowhere, to look again for what is under it.
  void nudge(Offset at) {
    if (_done) return;
    _inner.update(DragUpdateDetails(globalPosition: at));
  }

  @override
  void end(DragEndDetails details) {
    if (_done) return;
    _done = true;
    _inner.end(details);
    _trip.finish();
  }

  @override
  void cancel() {
    if (_done) return;
    _done = true;
    _inner.cancel();
    _trip.finish();
  }
}

/// Glides the cover of [playable] in the [overlay] from [from] to [to],
/// both its middle in the window, to [scale] of its size, fading.
void _glide(
  OverlayState overlay,
  Playable playable,
  Offset from,
  Offset to,
  double scale,
  int milliseconds,
) {
  // In the overlay's own terms, where it is not at the window's corner.
  final box = overlay.context.findRenderObject();
  final origin = box is RenderBox && box.hasSize
      ? box.localToGlobal(Offset.zero)
      : Offset.zero;
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (context) => _Glide(
      playable: playable,
      from: from - origin,
      to: to - origin,
      scale: scale,
      duration: Duration(milliseconds: milliseconds),
      onDone: () {
        if (entry.mounted) entry.remove();
      },
    ),
  );
  overlay.insert(entry);
}

class _Glide extends StatefulWidget {
  const _Glide({
    required this.playable,
    required this.from,
    required this.to,
    required this.scale,
    required this.duration,
    required this.onDone,
  });

  final Playable playable;
  final Offset from;
  final Offset to;
  final double scale;
  final Duration duration;
  final VoidCallback onDone;

  @override
  State<_Glide> createState() => _GlideState();
}

class _GlideState extends State<_Glide> with SingleTickerProviderStateMixin {
  late final _controller =
      AnimationController(vsync: this, duration: widget.duration)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed) widget.onDone();
        });

  @override
  void initState() {
    super.initState();
    unawaited(_controller.forward());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final t = const Cubic(0.3, 0.7, 0.2, 1).transform(_controller.value);
        final at = Offset.lerp(widget.from, widget.to, t)!;
        const half = PlayableGhost.size / 2;
        return Stack(
          children: [
            Positioned(
              left: at.dx - half,
              top: at.dy - half,
              child: Opacity(
                opacity: (1 - t).clamp(0, 1) * 0.9,
                child: Transform.scale(
                  scale: 1 + (widget.scale - 1) * t,
                  child: child,
                ),
              ),
            ),
          ],
        );
      },
      child: GhostCover(playable: widget.playable),
    ),
  );
}

/// A place something dragged can be dropped on: [builder] draws it, told
/// whether something it takes is over it, which [says] what dropping it
/// there does. Taken, it shows so for a moment (see [landedProvider]) and
/// the cover lands in it.
class DropPlace extends ConsumerStatefulWidget {
  const DropPlace({
    super.key,
    required this.id,
    required this.says,
    required this.onDrop,
    required this.builder,
    this.accepts,
    this.onOver,
  });

  /// Which place it is, as [landedProvider] and [dropOverProvider] name
  /// it.
  final Object id;
  final String Function(Playable playable, {required bool shift}) says;
  final FutureOr<void> Function(Playable playable, ProviderReader read) onDrop;
  final bool Function(Playable playable)? accepts;

  /// Told when something it takes comes over it and when it goes.
  final ValueChanged<bool>? onOver;
  final Widget Function(BuildContext context, bool over) builder;

  @override
  ConsumerState<DropPlace> createState() => _DropPlaceState();
}

class _DropPlaceState extends ConsumerState<DropPlace> {
  late final DropOvers _overs = ref.read(dropOverProvider.notifier);

  @override
  void initState() {
    super.initState();
    // Read now: it cannot be once it has gone.
    _overs;
  }

  @override
  void dispose() {
    // Gone from under what is dragged, as a list found by what was typed
    // changes, it is not what that is over any more: once this frame is
    // done, as nothing can change while it is built.
    final id = widget.id;
    final overs = _overs;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (overs.alive) overs.left(id);
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DragTarget<Playable>(
    onWillAcceptWithDetails: (details) {
      if (!(widget.accepts?.call(details.data) ?? true)) return false;
      _overs.over(DropOver(widget.id, widget.says));
      widget.onOver?.call(true);
      return true;
    },
    onLeave: (_) {
      _overs.left(widget.id);
      widget.onOver?.call(false);
    },
    onAcceptWithDetails: (details) {
      _overs.left(widget.id);
      widget.onOver?.call(false);
      landOn(context, ref, widget.id);
      // Through what outlives this place, which may go as it lands.
      final read = ProviderScope.containerOf(context, listen: false).read;
      unawaited(Future.sync(() => widget.onDrop(details.data, read)));
    },
    builder: (context, candidates, _) =>
        widget.builder(context, candidates.isNotEmpty),
  );
}

/// Shows that the place [id], drawn at [context], took what was dropped:
/// the cover lands in it.
void landOn(BuildContext context, WidgetRef ref, Object id) {
  final box = context.findRenderObject();
  if (box is RenderBox && box.hasSize) {
    landAt(ref, box.localToGlobal(Offset.zero) & box.size, id);
  } else {
    ref.read(landedProvider.notifier).land(id);
  }
}

/// Shows that the place [id] took what was dropped, at [rect] in the
/// window: the cover lands there.
void landAt(WidgetRef ref, Rect rect, Object id) {
  _trip?.landedAt = rect;
  ref.read(landedProvider.notifier).land(id);
}

/// Drops what is dragged on the place [id] drawn at [context], as though
/// let go there: as Enter does on the playlist found.
void dropOnPlaceAt(BuildContext context, Object id) {
  final box = context.findRenderObject();
  final trip = _trip;
  if (trip == null || box is! RenderBox || !box.hasSize) return;
  trip.dropAt(box.localToGlobal(Offset.zero) & box.size, id);
}

/// Sets what Enter does while something is dragged, or none.
set dropOnEnter(VoidCallback? enter) {
  final trip = _trip;
  if (trip != null) trip.enter = enter;
}

/// What Enter does while something is dragged.
VoidCallback? get dropOnEnter => _trip?.enter;

/// What a drop has just done, said where what plays is named, with the way
/// to undo it where there is one.
void sayDropped(ProviderReader read, String text, {void Function()? undo}) =>
    read(dropNoticeProvider.notifier).say(text, undo: undo);

/// The songs of [playable], for a queue where [queue], or `null` where
/// they could not be had, which is said. Where they take a moment, that
/// they are coming is said at once.
Future<List<QueueItem>?> _itemsOf(
  ProviderReader read,
  Playable playable, {
  required bool queue,
}) async {
  final slow = Timer(
    const Duration(milliseconds: 300),
    () => sayDropped(read, 'Getting ${playable.named}…'),
  );
  try {
    final items = await (queue ? playable.forQueue() : playable.forPlaying());
    return items.isEmpty ? null : items;
  } on ServerException catch (error) {
    sayDropped(read, error.message);
    return null;
  } finally {
    slow.cancel();
  }
}

/// Puts [playable] at [index] in [device]'s queue.
Future<void> dropIntoQueue(
  ProviderReader read,
  Playable playable,
  RoomDevice device,
  int index,
) async {
  final items = await _itemsOf(read, playable, queue: true);
  if (items == null) return;
  if (device.here) {
    await read(playbackProvider.notifier)
        .enqueue(items, next: false, here: true, at: index);
  } else {
    read(playbackSyncProvider).command(device.device!, 'enqueue', {
      'items': [for (final item in items) queueItemToJson(item)],
      'at': index,
    });
  }
  sayDropped(
    read,
    device.here
        ? 'Put ${playable.named} in the queue'
        : 'Put ${playable.named} in ${device.name}\'s queue',
  );
}

/// Puts [playable] at [index] in the player's queue: this device's, or
/// that of the one it controls.
Future<void> dropIntoPlayerQueue(
  ProviderReader read,
  Playable playable,
  int index,
) async {
  final items = await _itemsOf(read, playable, queue: true);
  if (items == null) return;
  await read(playbackProvider.notifier).enqueue(items, next: false, at: index);
  sayDropped(read, 'Put ${playable.named} in the queue');
}

/// Adds [playable]'s songs to [playlist].
Future<void> dropOnPlaylist(
  ProviderReader read,
  Playable playable,
  Playlist playlist,
) async {
  final items = await _itemsOf(read, playable, queue: false);
  if (items == null) return;
  try {
    await read(playlistEditorProvider)
        .addAll(playlist.id, await catalogTrackIdsBy(read, items));
    sayDropped(read, 'Added ${playable.named} to "${playlist.name}"');
  } on ServerException catch (error) {
    sayDropped(read, error.message);
  }
}

/// What a new playlist made of [playable] is called: [typed], where a
/// name was typed for it, and otherwise what it is, or "New playlist" for
/// several songs picked together.
String newPlaylistName(Playable playable, String typed) {
  if (typed.trim().isNotEmpty) return typed.trim();
  return playable.picked == null ? playable.title : 'New playlist';
}

/// Makes a playlist of [playable]'s songs, called [name].
Future<void> dropOnNewPlaylist(
  ProviderReader read,
  Playable playable,
  String name,
) async {
  final items = await _itemsOf(read, playable, queue: false);
  if (items == null) return;
  try {
    final editor = read(playlistEditorProvider);
    final playlist = await editor.create(name);
    await editor.addAll(playlist.id, await catalogTrackIdsBy(read, items));
    sayDropped(read, 'Made the playlist "$name"');
  } on ServerException catch (error) {
    sayDropped(read, error.message);
  }
}

/// The songs [playable] is that can be liked: the one it is, or those of
/// several picked together, each once.
List<ListedTrack> _likable(Playable playable) {
  final seen = <String>{};
  return [
    for (final part in playable.picked ?? [playable])
      if (part.song case final song? when seen.add(song.track.id)) song,
  ];
}

/// Whether [playable] can be liked: a song, or songs picked together.
bool canLike(Playable playable) => _likable(playable).isNotEmpty;

/// Likes the songs [playable] is that are not liked yet.
Future<void> dropOnFavorites(ProviderReader read, Playable playable) async {
  final songs = _likable(playable);
  if (songs.isEmpty) return;
  final liked = {
    for (final listed in read(favoritesProvider).value ?? const [])
      listed.track.id,
  };
  final fresh = [
    for (final song in songs)
      if (!liked.contains(song.track.id)) song,
  ];
  final several = playable.picked != null;
  if (fresh.isEmpty) {
    sayDropped(
      read,
      '${playable.named} ${several ? 'are' : 'is'} in your favorites '
      'already',
    );
    return;
  }
  try {
    for (final song in fresh) {
      await read(favoritesProvider.notifier).toggle(song);
    }
    final already = songs.length - fresh.length;
    sayDropped(
      read,
      !several
          ? 'Liked ${playable.named}'
          : already == 0
          ? 'Liked ${fresh.length} songs'
          : 'Liked ${fresh.length} songs; $already '
                '${already == 1 ? 'was' : 'were'} liked already',
    );
  } on ServerException catch (error) {
    sayDropped(read, error.message);
  }
}

/// Starts radio from [playable].
Future<void> dropOnRadio(ProviderReader read, Playable playable) async {
  final radio = playable.radio;
  if (radio == null) return;
  try {
    await read(playbackProvider.notifier)
        .startRadio(radio, title: playable.title, first: playable.radioFirst);
    sayDropped(read, 'Started radio from ${playable.named}');
  } on ServerException catch (error) {
    sayDropped(read, error.message);
  }
}

/// What a drop has just done, said for a moment where what plays is named,
/// with the way to undo it where it replaced something.
@immutable
class DropNotice {
  const DropNotice(this.text, {this.undo});

  final String text;
  final void Function()? undo;
}

final dropNoticeProvider = NotifierProvider<DropNotices, DropNotice?>(
  DropNotices.new,
);

class DropNotices extends Notifier<DropNotice?> {
  Timer? _timer;

  /// How long a notice stays.
  static const lasts = Duration(seconds: 6);

  @override
  DropNotice? build() {
    ref.onDispose(() => _timer?.cancel());
    return null;
  }

  void say(String text, {void Function()? undo}) {
    _timer?.cancel();
    state = DropNotice(text, undo: undo);
    _timer = Timer(lasts, clear);
  }

  void clear() {
    _timer?.cancel();
    _timer = null;
    state = null;
  }
}

/// Plays [playable] on [device], in place of what it plays, or, with
/// Shift held, adds it to the end of its queue. What the player has moves
/// there instead. What a drop did is said where what plays is named, with
/// Undo where it replaced something.
Future<void> dropOnDevice(
  ProviderReader read,
  Playable playable,
  RoomDevice device, {
  required void Function(String message) say,
}) async {
  final sync = read(playbackSyncProvider);
  final controller = read(playbackProvider.notifier);
  final notices = read(dropNoticeProvider.notifier);
  if (playable.current) {
    final remote = read(playbackProvider).remote;
    if (device.here) {
      if (remote != null) await sync.moveHere(remote, play: true);
    } else {
      await sync.moveTo(device.device!);
    }
    return;
  }
  // Added to its queue, it goes in as a queue takes it, at once.
  final shift = HardwareKeyboard.instance.isShiftPressed;
  final List<QueueItem> items;
  try {
    items = await (shift ? playable.forQueue() : playable.forPlaying());
  } on ServerException catch (error) {
    say(error.message);
    return;
  }
  if (items.isEmpty) return;
  if (shift) {
    if (device.here) {
      await controller.enqueue(items, next: false, here: true);
    } else {
      sync.command(device.device!, 'enqueue', {
        'items': [for (final item in items) queueItemToJson(item)],
        'next': false,
      });
    }
    notices.say('Added ${playable.named} to ${device.name}');
    return;
  }
  // From the first song that has audio, as an album or a playlist plays.
  final first = items.indexWhere((item) => item.track.isPlayable);
  final undo = await sync.playOn(
    device.device,
    items,
    startAt: first < 0 ? 0 : first,
  );
  notices.say(
    device.here
        ? 'Playing ${playable.named} here'
        : 'Started on ${device.name}',
    undo: undo,
  );
}

/// [child], which can be picked up as [playable] with a pointer, in a
/// window: while it is dragged, the player bar holds where it can go. On a
/// phone, where holding it opens its menu, it is only [child].
class PlayableDrag extends ConsumerStatefulWidget {
  const PlayableDrag({super.key, required this.playable, required this.child});

  final Playable playable;
  final Widget child;

  @override
  ConsumerState<PlayableDrag> createState() => _PlayableDragState();
}

class _PlayableDragState extends ConsumerState<PlayableDrag> {
  void _started() {
    final box = context.findRenderObject();
    _trip = _Trip(
      container: ProviderScope.containerOf(context),
      home: box is RenderBox && box.hasSize
          ? box.localToGlobal(Offset.zero) & box.size
          : null,
      overlay: Overlay.maybeOf(context, rootOverlay: true),
      reduced: Motion.reduced(context),
    );
    ref.read(draggingProvider.notifier).start(widget.playable);
    // Wherever it goes, its songs are on their way.
    widget.playable.warm();
  }

  @override
  Widget build(BuildContext context) {
    if (isPhone(context)) return widget.child;
    return _MouseDraggable<Playable>(
      data: widget.playable,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: _started,
      feedback: PlayableGhost(playable: widget.playable),
      // Several picked together dim their own rows as they are carried.
      childWhenDragging: widget.playable.picked != null
          ? null
          : Opacity(opacity: 0.4, child: widget.child),
      child: widget.child,
    );
  }
}

/// A [Draggable] picked up by a mouse alone: a finger on it scrolls what it
/// is in, as on a tablet, which has a window's layout. Its drag ends the
/// [_Trip] however it ends, and Esc can call it off.
class _MouseDraggable<T extends Object> extends Draggable<T> {
  const _MouseDraggable({
    super.data,
    super.dragAnchorStrategy,
    super.onDragStarted,
    required super.feedback,
    super.childWhenDragging,
    required super.child,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) =>
      ImmediateMultiDragGestureRecognizer(
          supportedDevices: const {PointerDeviceKind.mouse},
          allowedButtonsFilter: allowedButtonsFilter,
        )
        ..onStart = (position) {
          final drag = onStart(position);
          final trip = _trip;
          if (drag == null || trip == null || trip.drag != null) return drag;
          trip.moved(position);
          return trip.drag = _TripDrag(drag, trip);
        };
}

/// What is dragged, under the pointer: its cover, up and to the left of
/// the pointer, so what it is over shows, a little see-through, with how
/// many songs it is where it is more than one.
class PlayableGhost extends StatelessWidget {
  const PlayableGhost({super.key, required this.playable});

  final Playable playable;

  static const size = 56.0;

  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: const Offset(-size + 2, -size + 2),
    child: Opacity(opacity: 0.9, child: GhostCover(playable: playable)),
  );
}

/// The cover of what is dragged, as it is carried, with how many songs it
/// is where it is more than one.
class GhostCover extends StatelessWidget {
  const GhostCover({super.key, required this.playable});

  final Playable playable;

  static const size = PlayableGhost.size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: size + 12,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              // The cover's own corners, or its shadow's show round them.
              borderRadius: BorderRadius.circular(artCorner(size)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.55),
                  blurRadius: 24,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child:
                playable.picture?.call(size) ??
                ArtImage(
                  source: playable.art,
                  size: size,
                  icon: Icons.music_note,
                ),
          ),
          if (playable.count > 1)
            Positioned(
              right: 4,
              top: -8,
              child: Container(
                constraints: const BoxConstraints(minWidth: 22),
                height: 22,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.primary,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Text(
                  '${playable.count}',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.onPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// "Play on", over the menu of something that can be played on a phone:
/// the other devices it can play on, a tap each. The one the player plays
/// on is left out, as the menu's own rows play it there.
class PlayOnRow extends ConsumerWidget {
  const PlayOnRow({super.key, required this.playable});

  final Playable playable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final all = roomDevicesOf(
      ref.watch(playbackProvider),
      ref.watch(devicesProvider),
      hereName: 'This phone',
    );
    // Not the one the player plays on, where the menu's own rows play it.
    final targets = [
      for (final device in all)
        if (device.takes && !device.controlled) device,
    ];
    if (targets.isEmpty) return const SizedBox.shrink();
    void play(RoomDevice device) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      final read = ProviderScope.containerOf(context, listen: false).read;
      // The menu closes, and then it plays.
      Navigator.of(context).pop(
        () => dropOnDevice(
          read,
          playable,
          device,
          say: (message) => messenger
            ?..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(message))),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.xl,
            Space.sm,
            Space.xl,
            Space.xs,
          ),
          child: Text(
            'PLAY ON',
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.textMuted,
              letterSpacing: 1,
            ),
          ),
        ),
        SizedBox(
          height: 96,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: Space.md),
            children: [
              for (final device in targets)
                SizedBox(
                  width: 84,
                  child: Semantics(
                    button: true,
                    label: 'Play ${playable.named} on ${device.name}',
                    excludeSemantics: true,
                    onTap: () => play(device),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(Radii.panel),
                      onTap: () => play(device),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 52,
                            height: 52,
                            decoration: ShapeDecoration(
                              color: colors.hover,
                              shape: CircleBorder(
                                side: BorderSide(
                                  color: colors.selected,
                                  width: 1.5,
                                ),
                              ),
                            ),
                            child: Center(
                              child: DeviceGlyph(
                                device.platform,
                                color: theme.colorScheme.onSurface,
                              ),
                            ),
                          ),
                          const SizedBox(height: Space.xs),
                          Text(
                            device.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
