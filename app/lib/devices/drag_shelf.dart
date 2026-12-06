import 'dart:async';

import 'package:flutter/gestures.dart'
    show
        GestureMultiDragStartCallback,
        ImmediateMultiDragGestureRecognizer,
        MultiDragGestureRecognizer,
        PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/device_glyph.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/device_room.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/album_actions.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/features/library/playlist_actions.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/features/share/share_links.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/playback/start_radio.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/actions_menu.dart';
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
}

/// What is being dragged, if anything: the shelf rises while it is.
final draggingProvider = NotifierProvider<Dragging, Playable?>(Dragging.new);

class Dragging extends Notifier<Playable?> {
  @override
  Playable? build() => null;

  void start(Playable playable) => state = playable;
  void end() => state = null;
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
  WidgetRef ref,
  Playable playable,
  RoomDevice device, {
  required void Function(String message) say,
}) async {
  final sync = ref.read(playbackSyncProvider);
  final controller = ref.read(playbackProvider.notifier);
  final notices = ref.read(dropNoticeProvider.notifier);
  if (playable.current) {
    final remote = ref.read(playbackProvider).remote;
    if (device.here) {
      if (remote != null) await sync.moveHere(remote, play: true);
    } else {
      await sync.moveTo(device.device!);
    }
    return;
  }
  final List<QueueItem> items;
  try {
    items = await playable.items();
  } on ServerException catch (error) {
    say(error.message);
    return;
  }
  if (items.isEmpty) return;
  if (HardwareKeyboard.instance.isShiftPressed) {
    if (device.here) {
      await controller.enqueue(items, next: false, here: true);
    } else {
      sync.command(device.device!, 'enqueue', {
        'items': [for (final item in items) queueItemToJson(item)],
        'next': false,
      });
    }
    notices.say('Added "${playable.title}" to ${device.name}');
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
        ? 'Playing "${playable.title}" here'
        : 'Started on ${device.name}',
    undo: undo,
  );
}

/// [child], which can be picked up as [playable] with a pointer, in a
/// window: the shelf rises while it is dragged. On a phone, where holding
/// it opens its menu, it is only [child].
class PlayableDrag extends ConsumerWidget {
  const PlayableDrag({super.key, required this.playable, required this.child});

  final Playable playable;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (isPhone(context)) return child;
    final dragging = ref.read(draggingProvider.notifier);
    return _MouseDraggable<Playable>(
      data: playable,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: () => dragging.start(playable),
      onDragEnd: (_) => dragging.end(),
      feedback: PlayableGhost(playable: playable),
      childWhenDragging: Opacity(opacity: 0.4, child: child),
      child: child,
    );
  }
}

/// A [Draggable] picked up by a mouse alone: a finger on it scrolls what it
/// is in, as on a tablet, which has a window's layout.
class _MouseDraggable<T extends Object> extends Draggable<T> {
  const _MouseDraggable({
    super.data,
    super.dragAnchorStrategy,
    super.onDragStarted,
    super.onDragEnd,
    required super.feedback,
    super.childWhenDragging,
    required super.child,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => ImmediateMultiDragGestureRecognizer(
    supportedDevices: const {PointerDeviceKind.mouse},
    allowedButtonsFilter: allowedButtonsFilter,
  )..onStart = onStart;
}

/// What is dragged, under the pointer: its cover, up and to the left of
/// the pointer, so what it is over shows, a little see-through, with how
/// many songs it is where it is more than one.
class PlayableGhost extends StatelessWidget {
  const PlayableGhost({super.key, required this.playable});

  final Playable playable;

  static const size = 56.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Transform.translate(
      offset: const Offset(-size + 2, -size + 2),
      child: Opacity(
        opacity: 0.9,
        child: SizedBox.square(
          dimension: size + 12,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Radii.cover),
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
        ),
      ),
    );
  }
}

/// Where something being dragged can go, risen over the foot of the page
/// while it is dragged: the devices that can take it, those playing first,
/// and under them what else can be done with it. Resting on a device for a
/// moment opens its queue, to put it at a place in it; resting on Add to
/// playlist opens the playlists. With Shift held, a device adds it to its
/// queue rather than playing it.
class DragShelf extends ConsumerStatefulWidget {
  const DragShelf({super.key});

  @override
  ConsumerState<DragShelf> createState() => _DragShelfState();
}

/// What the shelf has open below the devices, in place of what can be done.
sealed class _Open {
  const _Open();
}

class _Queue extends _Open {
  const _Queue(this.device);

  final String device;

  @override
  bool operator ==(Object other) => other is _Queue && other.device == device;

  @override
  int get hashCode => device.hashCode;
}

class _Playlists extends _Open {
  const _Playlists();

  @override
  bool operator ==(Object other) => other is _Playlists;

  @override
  int get hashCode => 0;
}

class _DragShelfState extends ConsumerState<DragShelf> {
  /// What the dragged thing is over, said at the shelf's top.
  String? _says;
  _Open? _open;
  Timer? _hold;

  /// How long resting on a device or on Add to playlist takes to open it.
  static const holdFor = Duration(milliseconds: 700);

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  void _over(String says, {_Open? opens}) {
    setState(() => _says = says);
    _hold?.cancel();
    if (opens != null && _open != opens) {
      _hold = Timer(holdFor, () {
        if (mounted) setState(() => _open = opens);
      });
    }
  }

  void _left() {
    _hold?.cancel();
    setState(() => _says = null);
  }

  void _say(String message) => ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));

  Future<void> _onDevice(Playable playable, RoomDevice device) =>
      dropOnDevice(ref, playable, device, say: _say);

  /// Puts [playable] at [index] in [device]'s queue.
  Future<void> _intoQueue(
    Playable playable,
    RoomDevice device,
    int index,
  ) async {
    final List<QueueItem> items;
    try {
      items = await playable.items();
    } on ServerException catch (error) {
      _say(error.message);
      return;
    }
    if (items.isEmpty) return;
    if (device.here) {
      await ref
          .read(playbackProvider.notifier)
          .enqueue(items, next: false, here: true, at: index);
    } else {
      ref.read(playbackSyncProvider).command(device.device!, 'enqueue', {
        'items': [for (final item in items) queueItemToJson(item)],
        'at': index,
      });
    }
    ref
        .read(dropNoticeProvider.notifier)
        .say('Put "${playable.title}" in ${device.name}\'s queue');
  }

  Future<void> _toPlaylist(Playable playable, Playlist playlist) async {
    try {
      final items = await playable.items();
      await ref
          .read(playlistEditorProvider)
          .addAll(playlist.id, await catalogTrackIds(ref, items));
      _say('Added "${playable.title}" to "${playlist.name}".');
    } on ServerException catch (error) {
      _say(error.message);
    }
  }

  List<_Action> _actions(Playable playable) {
    final controller = ref.read(playbackProvider.notifier);
    Future<void> queue({required bool next}) async {
      final List<QueueItem> items;
      try {
        items = await playable.items();
      } on ServerException catch (error) {
        _say(error.message);
        return;
      }
      await controller.enqueueAndSay(
        items,
        next: next,
        what: playable.title,
        say: _say,
      );
    }

    final song = playable.song;
    final share = playable.share;
    final radio = playable.radio;
    final albumId = playable.albumId;
    final acting = actingOf(context);
    return [
      if (!playable.current) ...[
        _Action(
          'Play next',
          playNextIcon,
          'Play "${playable.title}" next',
          () => queue(next: true),
        ),
        _Action(
          'Add to queue',
          addToQueueIcon,
          'Add "${playable.title}" to the queue',
          () => queue(next: false),
        ),
      ],
      _Action(
        'Add to playlist',
        Icons.playlist_add,
        'Add "${playable.title}" to a playlist',
        () async {
          final items = await playable.items();
          if (!mounted) return;
          await showAddToPlaylist(context, (
            what: playable.title,
            trackIds: () => catalogTrackIds(ref, items),
          ));
        },
        opens: const _Playlists(),
      ),
      if (song != null)
        _Action(
          'Like',
          Icons.favorite_border,
          'Like "${playable.title}"',
          () async {
            final favorites = ref.read(favoritesProvider.notifier);
            final liked = (ref.read(favoritesProvider).value ?? const []).any(
              (listed) => listed.track.id == song.track.id,
            );
            if (liked) {
              _say('"${playable.title}" is in your favorites already.');
            } else {
              await favorites.toggle(song);
            }
          },
        ),
      if (albumId != null)
        _Action(
          'Download',
          Icons.download_outlined,
          'Download "${playable.title}"',
          () async {
            try {
              final detail = await ref.read(albumProvider(albumId).future);
              await downloadAlbum(acting, detail);
            } on ServerException catch (error) {
              _say(error.message);
            }
          },
        ),
      if (playable.playlistId case final playlistId?)
        _Action(
          'Download',
          Icons.download_outlined,
          'Download "${playable.title}"',
          () async {
            try {
              final detail = await ref.read(
                playlistProvider(playlistId).future,
              );
              await downloadPlaylist(acting, detail);
            } on ServerException catch (error) {
              _say(error.message);
            }
          },
        ),
      if (share != null)
        _Action(
          'Share link',
          Icons.link,
          'Make a link to "${playable.title}"',
          () => makeShareLink(acting, share.$1, share.$2),
        ),
      if (radio != null)
        _Action(
          'Start radio',
          Icons.radio,
          'Start radio from "${playable.title}"',
          () => startRadioAndSay(
            context,
            ref,
            radio,
            title: playable.title,
            first: playable.radioFirst,
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final playable = ref.watch(draggingProvider);
    if (playable == null) {
      // Ready for the next, closed.
      _hold?.cancel();
      _open = null;
      _says = null;
    }
    final reduced = Motion.reduced(context);
    return IgnorePointer(
      ignoring: playable == null,
      child: AnimatedSlide(
        offset: playable == null ? const Offset(0, 0.25) : Offset.zero,
        duration: reduced ? Duration.zero : Motion.page,
        curve: Motion.enter,
        child: AnimatedOpacity(
          opacity: playable == null ? 0 : 1,
          duration: reduced ? Duration.zero : Motion.page,
          child: playable == null
              ? const SizedBox(height: 1)
              : _shelf(playable),
        ),
      ),
    );
  }

  Widget _shelf(Playable playable) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final playback = ref.watch(playbackProvider);
    final devices = ref.watch(devicesProvider);
    final all = roomDevicesOf(playback, devices, hereName: 'This device');
    // Those that can take it, those playing first; not the one it is on.
    final where = musicSource(playback);
    final targets = [
      for (final device in all)
        if (device.takes &&
            !(playable.current &&
                (where == null ? device.here : device.key == where.id)))
          device,
    ]..sort((a, b) => (b.playing ? 1 : 0) - (a.playing ? 1 : 0));
    final open = _open;
    final actions = _actions(playable);
    final Widget below = switch (open) {
      _Queue(:final device) when all.any((one) => one.key == device) =>
        _QueueDrop(
          device: all.firstWhere((one) => one.key == device),
          playback: playback,
          onDrop: (index) => _intoQueue(
            playable,
            all.firstWhere((one) => one.key == device),
            index,
          ),
          onOver: _over,
          onLeft: _left,
        ),
      _Playlists() => _PlaylistsDrop(
        onDrop: (playlist) => _toPlaylist(playable, playlist),
        onOver: _over,
        onLeft: _left,
      ),
      _ => SizedBox(
        height: 104,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: Space.md),
          children: [
            for (final action in actions)
              _Target(
                label: action.label,
                says: action.says,
                icon: action.icon,
                square: true,
                opens: action.opens,
                onOver: _over,
                onLeft: _left,
                onDrop: (_) => action.run(),
              ),
          ],
        ),
      ),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.md),
      child: Material(
        color: colors.raised,
        elevation: 12,
        shadowColor: Colors.black,
        borderRadius: BorderRadius.circular(Radii.sheet),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.lg,
                Space.md,
                Space.lg,
                Space.xs,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _says ?? 'Play "${playable.title}" on',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _says == null
                          ? theme.textTheme.labelMedium?.copyWith(
                              color: colors.textMuted,
                              letterSpacing: 0.5,
                            )
                          : theme.textTheme.titleSmall?.copyWith(
                              color: theme.colorScheme.primary,
                            ),
                    ),
                  ),
                  if (!playable.current)
                    Text(
                      'Shift adds it to the queue',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.textMuted,
                      ),
                    ),
                ],
              ),
            ),
            SizedBox(
              height: 104,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: Space.md),
                children: [
                  for (final device in targets)
                    _Target(
                      key: ValueKey('device ${device.key}'),
                      label: device.name,
                      says: playable.current
                          ? 'Move it to ${device.name}'
                          : device.song != null &&
                                device.playing &&
                                !device.here
                          ? '${device.name} · replaces its song'
                          : 'Play on ${device.name}',
                      icon: Icons.devices,
                      device: device,
                      opens: playable.current ? null : _Queue(device.key),
                      onOver: _over,
                      onLeft: _left,
                      onDrop: (_) => _onDevice(playable, device),
                    ),
                ],
              ),
            ),
            Divider(
              height: 1,
              color: colors.hover,
              indent: Space.lg,
              endIndent: Space.lg,
            ),
            // At once where less movement is asked for: an AnimatedSize of
            // no time is laid out twice in one frame.
            if (Motion.reduced(context))
              below
            else
              AnimatedSize(
                duration: Motion.page,
                curve: Motion.enter,
                child: below,
              ),
          ],
        ),
      ),
    );
  }
}

class _Action {
  const _Action(this.label, this.icon, this.says, this.run, {this.opens});

  final String label;
  final IconData icon;
  final String says;
  final FutureOr<void> Function() run;
  final _Open? opens;
}

/// A place on the shelf to drop on: a device, round, with the cover of
/// what it has; or something to do, square. It grows while something is
/// over it, and, where resting on it opens more, fills a ring as it does.
class _Target extends StatefulWidget {
  const _Target({
    super.key,
    required this.label,
    required this.says,
    required this.icon,
    required this.onOver,
    required this.onLeft,
    required this.onDrop,
    this.device,
    this.square = false,
    this.opens,
    this.picture,
  });

  final String label;
  final String says;
  final IconData icon;

  /// Drawn in place of [icon], as a playlist's covers are.
  final Widget? picture;
  final RoomDevice? device;
  final bool square;
  final _Open? opens;
  final void Function(String says, {_Open? opens}) onOver;
  final VoidCallback onLeft;
  final void Function(Playable playable) onDrop;

  @override
  State<_Target> createState() => _TargetState();
}

class _TargetState extends State<_Target> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final accent = theme.colorScheme.primary;
    final device = widget.device;
    final song = device?.song;
    return SizedBox(
      width: 108,
      child: DragTarget<Playable>(
        onWillAcceptWithDetails: (_) {
          widget.onOver(widget.says, opens: widget.opens);
          return true;
        },
        onLeave: (_) => widget.onLeft(),
        onAcceptWithDetails: (details) {
          widget.onLeft();
          widget.onDrop(details.data);
        },
        builder: (context, candidates, _) {
          final over = candidates.isNotEmpty;
          final here = device != null && device.here;
          final shape = widget.square
              ? RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(
                    color: over ? accent : colors.hover,
                    width: over ? 2 : 1.5,
                  ),
                )
              : CircleBorder(
                  side: BorderSide(
                    color: over || here ? accent : colors.hover,
                    width: over ? 2 : 1.5,
                  ),
                );
          final reduced = Motion.reduced(context);
          return Semantics(
            label: widget.says,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 72,
                  height: 64,
                  child: Stack(
                    alignment: Alignment.center,
                    clipBehavior: Clip.none,
                    children: [
                      if (over && widget.opens != null)
                        SizedBox.square(
                          dimension: 64,
                          child: TweenAnimationBuilder<double>(
                            tween: Tween(begin: 0, end: 1),
                            duration: _DragShelfState.holdFor,
                            builder: (context, value, _) =>
                                CircularProgressIndicator(
                                  value: reduced ? null : value,
                                  strokeWidth: 2.5,
                                  color: accent,
                                ),
                          ),
                        ),
                      AnimatedScale(
                        scale: over ? 1.12 : 1,
                        duration: reduced ? Duration.zero : Motion.hover,
                        child: Container(
                          width: 56,
                          height: 56,
                          decoration: ShapeDecoration(
                            color: over || here
                                ? accent.withValues(alpha: 0.16)
                                : colors.hover,
                            shape: shape,
                          ),
                          clipBehavior: widget.picture == null
                              ? Clip.none
                              : Clip.antiAlias,
                          child:
                              widget.picture ??
                              switch (widget.device) {
                                final device? => Center(
                                  child: DeviceGlyph(
                                    device.platform,
                                    color: over || here
                                        ? accent
                                        : theme.colorScheme.onSurface,
                                  ),
                                ),
                                null => Icon(
                                  widget.icon,
                                  color: over || here
                                      ? accent
                                      : theme.colorScheme.onSurface,
                                ),
                              },
                        ),
                      ),
                      if (song != null)
                        Positioned(
                          right: 2,
                          top: -4,
                          child: Transform.rotate(
                            angle: 0.1,
                            child: ArtImage(
                              source: song.art,
                              size: 24,
                              icon: Icons.music_note,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: Space.xs),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: over || (device?.here ?? false) ? accent : null,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// A device's queue, opened on the shelf: what plays, and what comes next.
/// Dropped on a song's upper half, it goes in before that song, and on its
/// lower half after it, as a line between them shows; never before what
/// plays.
class _QueueDrop extends StatefulWidget {
  const _QueueDrop({
    required this.device,
    required this.playback,
    required this.onDrop,
    required this.onOver,
    required this.onLeft,
  });

  final RoomDevice device;
  final PlaybackState playback;
  final void Function(int index) onDrop;
  final void Function(String says, {_Open? opens}) onOver;
  final VoidCallback onLeft;

  @override
  State<_QueueDrop> createState() => _QueueDropState();
}

class _QueueDropState extends State<_QueueDrop> {
  /// Where it would go, as a place in the queue, while it is over one.
  int? _at;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final device = widget.device;
    final playback = widget.playback;
    final (queue, index) = switch (device.device) {
      null => (
        (playback.here ?? playback).queue,
        (playback.here ?? playback).index,
      ),
      final other => (
        other.state?.queue ?? const <QueueItem>[],
        other.state?.index ?? 0,
      ),
    };
    final from = index.clamp(0, queue.length);
    final shown = queue.skip(from).take(6).toList();

    // A place to drop: it goes in at [at], which is after [after].
    Widget place(int at, String after, {Widget? child}) => DragTarget<Playable>(
      onWillAcceptWithDetails: (_) {
        setState(() => _at = at);
        widget.onOver('Put them after $after');
        return true;
      },
      onLeave: (_) {
        if (_at == at) setState(() => _at = null);
        widget.onLeft();
      },
      onAcceptWithDetails: (_) {
        setState(() => _at = null);
        widget.onLeft();
        widget.onDrop(at);
      },
      builder: (context, _, _) => child ?? const SizedBox.expand(),
    );

    // The line where it would go.
    Widget line(int at) => AnimatedContainer(
      duration: Motion.reduced(context) ? Duration.zero : Motion.hover,
      height: _at == at ? 14 : 6,
      alignment: Alignment.center,
      child: _at == at
          ? Container(
              height: 3,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary,
                borderRadius: BorderRadius.circular(2),
              ),
            )
          : null,
    );

    final rows = <Widget>[];
    for (final (offset, item) in shown.indexed) {
      final at = from + offset;
      final title = Row(
        children: [
          SizedBox(
            width: 20,
            child: offset == 0
                ? PlayingMark(playing: device.playing, size: 14)
                : Text(
                    '$offset',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textMuted,
                    ),
                  ),
          ),
          ArtImage(source: item.art, size: 26, icon: Icons.music_note),
          const SizedBox(width: Space.md),
          Expanded(
            child: Text(
              item.track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: offset == 0 ? theme.colorScheme.primary : null,
              ),
            ),
          ),
          Text(
            item.track.artist,
            style: theme.textTheme.bodySmall?.copyWith(color: colors.textMuted),
          ),
        ],
      );
      // Before the one playing is after it, as nothing goes ahead of it.
      final before = offset == 0 ? at + 1 : at;
      final beforeSays = offset == 0
          ? item.track.title
          : shown[offset - 1].track.title;
      rows
        ..add(
          Stack(
            children: [
              title,
              Positioned.fill(
                child: Column(
                  children: [
                    Expanded(child: place(before, beforeSays)),
                    Expanded(child: place(at + 1, item.track.title)),
                  ],
                ),
              ),
            ],
          ),
        )
        ..add(place(at + 1, item.track.title, child: line(at + 1)));
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.lg,
        Space.sm,
        Space.lg,
        Space.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${device.name} · up next'.toUpperCase(),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.primary,
              letterSpacing: 1,
            ),
          ),
          if (shown.isEmpty)
            place(from, 'nothing: it starts', child: line(from))
          else
            ...rows,
        ],
      ),
    );
  }
}

/// The playlists that can be added to, opened on the shelf, and a new one.
class _PlaylistsDrop extends ConsumerWidget {
  const _PlaylistsDrop({
    required this.onDrop,
    required this.onOver,
    required this.onLeft,
  });

  final void Function(Playlist playlist) onDrop;
  final void Function(String says, {_Open? opens}) onOver;
  final VoidCallback onLeft;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mine = [
      for (final playlist
          in ref.watch(playlistsProvider).value ?? const <Playlist>[])
        if (playlist.canEdit) playlist,
    ];
    return SizedBox(
      height: 104,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: Space.md),
        children: [
          for (final playlist in mine)
            _Target(
              label: playlist.name,
              says: 'Add them to "${playlist.name}"',
              icon: Icons.queue_music,
              picture: CollectionArtView(art: playlist.art, size: 56),
              square: true,
              onOver: onOver,
              onLeft: onLeft,
              onDrop: (_) => onDrop(playlist),
            ),
        ],
      ),
    );
  }
}

/// The rows of a song's menu that take a song: on a phone, while it is
/// held and moved, it can be dropped on them.
const _takesASong = {
  'Play next',
  'Add to queue',
  'Start radio',
  'Add to playlist',
  'Share link',
};

/// For a phone's menu of something that can be played: while it is held
/// and moved, the rows that take a song are places to drop it, outlined in
/// the accent and filled while it is over one, and the others fade.
Widget playableMenuRow(String label, VoidCallback run, Widget row) =>
    _MenuRowTarget(label: label, run: run, row: row);

class _MenuRowTarget extends ConsumerWidget {
  const _MenuRowTarget({
    required this.label,
    required this.run,
    required this.row,
  });

  final String label;
  final VoidCallback run;
  final Widget row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Only once what is held is moved: held still, it is the menu as ever.
    return ValueListenableBuilder<Offset?>(
      valueListenable: heldAt,
      builder: (context, at, _) => _build(
        context,
        dragging: ref.watch(draggingProvider) != null && at != null,
      ),
    );
  }

  Widget _build(BuildContext context, {required bool dragging}) {
    if (!_takesASong.contains(label)) {
      return AnimatedOpacity(
        opacity: dragging ? 0.35 : 1,
        duration: Motion.reduced(context) ? Duration.zero : Motion.hover,
        child: row,
      );
    }
    final accent = Theme.of(context).colorScheme.primary;
    return DragTarget<Playable>(
      onAcceptWithDetails: (_) => run(),
      builder: (context, candidates, _) {
        final over = candidates.isNotEmpty;
        return AnimatedContainer(
          duration: Motion.reduced(context) ? Duration.zero : Motion.hover,
          margin: EdgeInsets.symmetric(
            horizontal: dragging ? Space.sm : 0,
            vertical: dragging ? 2 : 0,
          ),
          decoration: BoxDecoration(
            color: over ? accent.withValues(alpha: 0.16) : null,
            borderRadius: BorderRadius.circular(Radii.panel),
            border: dragging
                ? Border.all(
                    color: over ? accent : accent.withValues(alpha: 0.45),
                    width: over ? 2 : 1.5,
                  )
                : null,
          ),
          child: row,
        );
      },
    );
  }
}

/// "Play on", over the menu of something that can be played on a phone:
/// the devices it can play on, a tap each, which are also places to drop
/// it on while it is held and moved.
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
    final targets = [
      for (final device in all)
        if (device.takes) device,
    ];
    // Only this phone: nowhere else to play it.
    if (targets.length < 2) return const SizedBox.shrink();
    void play(RoomDevice device) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      PhoneMenuScope.close(
        context,
        () => dropOnDevice(
          ref,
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
                DragTarget<Playable>(
                  onAcceptWithDetails: (_) => play(device),
                  builder: (context, candidates, _) {
                    final over = candidates.isNotEmpty;
                    final accent = theme.colorScheme.primary;
                    final lit = over || device.here && device.controlled;
                    return SizedBox(
                      width: 84,
                      child: Semantics(
                        button: true,
                        label: 'Play "${playable.title}" on ${device.name}',
                        excludeSemantics: true,
                        onTap: () => play(device),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(Radii.panel),
                          onTap: () => play(device),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              AnimatedScale(
                                scale: over ? 1.15 : 1,
                                duration: Motion.reduced(context)
                                    ? Duration.zero
                                    : Motion.hover,
                                child: Container(
                                  width: 52,
                                  height: 52,
                                  decoration: ShapeDecoration(
                                    color: lit
                                        ? accent.withValues(alpha: 0.16)
                                        : colors.hover,
                                    shape: CircleBorder(
                                      side: BorderSide(
                                        color: lit ? accent : colors.selected,
                                        width: over ? 2 : 1.5,
                                      ),
                                    ),
                                  ),
                                  child: Center(
                                    child: DeviceGlyph(
                                      device.platform,
                                      color: lit
                                          ? accent
                                          : theme.colorScheme.onSurface,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: Space.xs),
                              Text(
                                device.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: lit ? accent : null,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// What is held on a phone, under the finger: the row lifted, its cover
/// and its name.
class LiftedRow extends StatelessWidget {
  const LiftedRow({super.key, required this.playable, required this.width});

  final Playable playable;
  final double width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Transform.rotate(
      angle: -0.03,
      child: Material(
        color: ModuloColors.of(context).selected,
        elevation: 12,
        shadowColor: Colors.black,
        borderRadius: BorderRadius.circular(Radii.panel),
        child: SizedBox(
          width: width,
          height: 56,
          child: Row(
            children: [
              const SizedBox(width: Space.md),
              playable.picture?.call(36) ??
                  ArtImage(
                    source: playable.art,
                    size: 36,
                    icon: Icons.music_note,
                  ),
              const SizedBox(width: Space.md),
              Expanded(
                child: Text(
                  playable.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
              ),
              const SizedBox(width: Space.md),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the finger holding something on a phone is, while it moves it.
final heldAt = ValueNotifier<Offset?>(null);

/// What is held on a phone, drawn under the finger as it moves: over the
/// menu opened by holding it, which is over where a drag draws its own.
class HeldGhost extends StatelessWidget {
  const HeldGhost({super.key, required this.playable});

  final Playable playable;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ValueListenableBuilder<Offset?>(
      valueListenable: heldAt,
      builder: (context, at, _) {
        if (at == null) return const SizedBox.shrink();
        final width = MediaQuery.sizeOf(context).width - Space.lg * 2;
        return Stack(
          children: [
            // Above the finger, so what it is over shows.
            Positioned(
              left: Space.lg,
              top: at.dy - 96,
              child: LiftedRow(playable: playable, width: width),
            ),
          ],
        );
      },
    ),
  );
}

/// On a phone: [child], whose menu [openHeld] opens when it is held, as
/// ever, over the page; moved while still held, it is picked up as
/// [playable], to drop on the devices at the menu's top or on its rows.
/// [openMenu] opens the menu as assistive technology holds it.
class HeldDrag extends ConsumerWidget {
  const HeldDrag({
    super.key,
    required this.playable,
    required this.openHeld,
    required this.child,
  });

  final Playable playable;
  final VoidCallback openHeld;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dragging = ref.read(draggingProvider.notifier);
    return LongPressDraggable<Playable>(
      data: playable,
      hapticFeedbackOnStart: true,
      onDragStarted: () {
        dragging.start(playable);
        openHeld();
      },
      // Drawn by the menu, which is over where a drag draws its own.
      onDragUpdate: (details) => heldAt.value = details.globalPosition,
      onDragEnd: (_) {
        heldAt.value = null;
        dragging.end();
      },
      feedback: const SizedBox.shrink(),
      childWhenDragging: Opacity(opacity: 0.3, child: child),
      child: child,
    );
  }
}
