import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/device_glyph.dart';
import 'package:modulo/devices/device_room.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/collections.dart';
import 'package:modulo/features/library/song_menu.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';

/// How long resting on a device takes to open its queue, and how long the
/// pointer can be away from the playlists or a queue before they close.
const dropRest = Duration(milliseconds: 450);

/// What dropping [playable] on [device] does, as it is said: plays it
/// there, in place of what it plays; or, with [shift], adds it to the end
/// of its queue. What plays moves there.
String deviceSays(Playable playable, RoomDevice device, {required bool shift}) {
  final title = '"${playable.title}"';
  if (playable.current) {
    return device.here ? 'Bring $title here' : 'Move $title to ${device.name}';
  }
  if (shift) {
    return device.here
        ? 'Add $title to the end of the queue'
        : "Add $title to the end of ${device.name}'s queue";
  }
  if (device.here) return 'Play $title here';
  return device.song != null && device.playing
      ? 'Play $title on ${device.name}, in place of its song'
      : 'Play $title on ${device.name}';
}

/// What the player bar says where what plays is named, while something is
/// dragged: what dropping it where it is would do, in the accent; or,
/// over nothing, where it can go, and the keys.
class DropWording extends ConsumerWidget {
  const DropWording({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playable = ref.watch(draggingProvider);
    if (playable == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final over = ref.watch(dropOverProvider);
    final shift = ref.watch(shiftHeldProvider);
    final typed = ref.watch(typedProvider).trim();
    final String? said;
    final String hint;
    if (typed.isNotEmpty) {
      final found = playlistsFound(ref.watch(playlistsProvider).value, typed);
      final enter = found.isEmpty
          ? 'Make a playlist "$typed" of "${playable.title}"'
          : 'Add "${playable.title}" to "${found.first.name}"';
      said = over?.says(playable, shift: shift) ?? enter;
      hint = found.isEmpty
          ? 'No playlist has "$typed" in its name · Enter makes one · '
                'Esc clears'
          : '"$typed" · Enter adds it there · Esc clears';
    } else {
      said = over?.says(playable, shift: shift);
      hint = playable.current
          ? 'Esc puts it back'
          : "Shift adds to a device's queue · Type to find a playlist · "
                'Esc puts it back';
    }
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          said ??
              (playable.current
                  ? 'Move "${playable.title}" to a device'
                  : 'Drop on a device, a playlist or Up next'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            color: said == null ? colors.textSecondary : colors.accent,
          ),
        ),
        if (said == null || typed.isNotEmpty)
          Text(
            hint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: colors.textMuted),
          ),
      ],
    );
  }
}

/// While something is dragged, in place of the player's controls: the
/// devices it can go to, then Radio and Playlist, which opens every
/// playlist over it.
class DropStations extends ConsumerWidget {
  const DropStations({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playable =
        ref.watch(draggingProvider) ?? ref.read(draggingProvider.notifier).last;
    if (playable == null) return const SizedBox.shrink();
    final playback = ref.watch(playbackProvider);
    final all = roomDevicesOf(
      playback,
      ref.watch(devicesProvider),
      hereName: 'This device',
    );
    // Those that can take it; not the one what plays is on, moved.
    final where = musicSource(playback);
    final devices = [
      for (final device in all)
        if (device.takes &&
            !(playable.current &&
                (where == null ? device.here : device.key == where.id)))
          device,
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final device in devices)
                  _DeviceStation(key: ValueKey(device.key), device: device),
              ],
            ),
          ),
        ),
        if (!playable.current) ...[
          Container(
            width: 1,
            height: 40,
            margin: const EdgeInsets.symmetric(horizontal: Space.sm),
            color: Palette.line,
          ),
          const _RadioStation(),
          const _PlaylistStation(),
        ],
      ],
    );
  }
}

/// A place in the bar to drop on: [disc] over [label], lit while something
/// is over it, or while what it opens is open.
class _Station extends StatelessWidget {
  const _Station({
    required this.label,
    required this.disc,
    this.lit = false,
    this.landed = false,
    this.resting = false,
    this.round = true,
    this.enabled = true,
  });

  final String label;
  final Widget disc;
  final bool lit;
  final bool landed;
  final bool round;
  final bool enabled;

  /// Whether a ring fills round it, as resting on it opens its queue.
  final bool resting;

  static const width = 84.0;
  static const _disc = 44.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final accent = colors.accent;
    final reduced = Motion.reduced(context);
    final shape = round
        ? const CircleBorder()
        : RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: AnimatedContainer(
        duration: reduced ? Duration.zero : Motion.hover,
        width: width,
        height: 76,
        decoration: BoxDecoration(
          color: lit ? accent.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox.square(
              dimension: _disc + 8,
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: _disc,
                    height: _disc,
                    clipBehavior: Clip.antiAlias,
                    decoration: ShapeDecoration(
                      color: colors.hover,
                      shape: shape,
                    ),
                    foregroundDecoration: ShapeDecoration(
                      shape: round
                          ? CircleBorder(
                              side: BorderSide(
                                color: lit ? accent : Colors.transparent,
                                width: 2,
                              ),
                            )
                          : RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                              side: BorderSide(
                                color: lit ? accent : Colors.transparent,
                                width: 2,
                              ),
                            ),
                    ),
                    child: disc,
                  ),
                  if (resting && !reduced)
                    SizedBox.square(
                      dimension: _disc + 8,
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: 1),
                        duration: dropRest,
                        builder: (context, value, _) =>
                            CircularProgressIndicator(
                              value: value,
                              strokeWidth: 2.5,
                              color: accent,
                            ),
                      ),
                    ),
                  if (landed)
                    Container(
                      width: _disc,
                      height: _disc,
                      decoration: ShapeDecoration(
                        color: accent.withValues(alpha: 0.9),
                        shape: shape,
                      ),
                      child: Icon(
                        Icons.check,
                        size: 22,
                        color: colors.onAccent,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 2),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: lit ? accent : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A device in the bar: what it has on its disc, with its mark. Dropped
/// on, it plays there (see [dropOnDevice]); rested on, its queue opens at
/// the right of the page, to put it between two songs.
class _DeviceStation extends ConsumerStatefulWidget {
  const _DeviceStation({super.key, required this.device});

  final RoomDevice device;

  @override
  ConsumerState<_DeviceStation> createState() => _DeviceStationState();
}

class _DeviceStationState extends ConsumerState<_DeviceStation> {
  Timer? _rest;
  bool _resting = false;

  @override
  void dispose() {
    _rest?.cancel();
    super.dispose();
  }

  void _over(bool over) {
    _rest?.cancel();
    final device = widget.device;
    final playable = ref.read(draggingProvider);
    final opens =
        over &&
        playable != null &&
        !playable.current &&
        ref.read(railProvider) != device.key;
    if (opens) {
      _rest = Timer(dropRest, () {
        if (!mounted) return;
        setState(() => _resting = false);
        ref.read(railProvider.notifier).set(device.key);
      });
    }
    if (mounted && _resting != opens) setState(() => _resting = opens);
  }

  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    final colors = ModuloColors.of(context);
    final id = 'device ${device.key}';
    final landed = ref.watch(landedProvider) == id;
    final song = device.song;
    return DropPlace(
      id: id,
      says: (playable, {required shift}) =>
          deviceSays(playable, device, shift: shift),
      accepts: (_) => device.takes,
      onOver: _over,
      onDrop: (playable, read) => dropOnDevice(
        read,
        playable,
        device,
        say: (message) => sayDropped(read, message),
      ),
      builder: (context, over) => Semantics(
        label: device.name,
        child: _Station(
          label: device.name,
          lit: over,
          landed: landed,
          resting: over && _resting,
          disc: Stack(
            fit: StackFit.expand,
            children: [
              if (song != null)
                ArtImage(
                  source: song.art,
                  size: _Station._disc,
                  icon: Icons.music_note,
                )
              else
                Center(
                  child: DeviceGlyph(
                    device.platform,
                    size: 20,
                    color: over ? colors.accent : colors.textSecondary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Radio in the bar: starts radio from what is dropped on it.
class _RadioStation extends ConsumerWidget {
  const _RadioStation();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playable =
        ref.watch(draggingProvider) ?? ref.read(draggingProvider.notifier).last;
    final colors = ModuloColors.of(context);
    const id = 'radio';
    final landed = ref.watch(landedProvider) == id;
    return DropPlace(
      id: id,
      says: (playable, {required shift}) =>
          'Start radio from "${playable.title}"',
      accepts: (playable) => playable.radio != null,
      onDrop: (playable, read) => dropOnRadio(read, playable),
      builder: (context, over) => _Station(
        label: 'Radio',
        round: false,
        lit: over,
        landed: landed,
        enabled: playable?.radio != null,
        disc: Icon(
          Icons.radio,
          size: 22,
          color: over ? colors.accent : colors.textSecondary,
        ),
      ),
    );
  }
}

/// Playlist in the bar: reached, every playlist opens over it, to drop
/// on; dropped on itself, it takes nothing. The playlists stay while the
/// pointer is on them or on it, or while what was typed finds one.
class _PlaylistStation extends ConsumerStatefulWidget {
  const _PlaylistStation();

  @override
  ConsumerState<_PlaylistStation> createState() => _PlaylistStationState();
}

class _PlaylistStationState extends ConsumerState<_PlaylistStation> {
  final _portal = OverlayPortalController();
  final _chooser = GlobalKey();
  late final ValueNotifier<Offset?> _pointer;
  Timer? _closing;

  @override
  void initState() {
    super.initState();
    _pointer = ref.read(dropPointerProvider)..addListener(_moved);
    // Open already, as a key typed opened it before the bar showed.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sync();
    });
  }

  @override
  void dispose() {
    _pointer.removeListener(_moved);
    _closing?.cancel();
    super.dispose();
  }

  /// Shows the playlists while they are open, and while one of them is
  /// taking what was dropped.
  void _sync() {
    final landed = ref.read(landedProvider);
    final shown =
        ref.read(chooserOpenProvider) ||
        (landed is String && landed.startsWith(_ChooserList.ids));
    if (shown == _portal.isShowing) return;
    if (shown) {
      _portal.show();
      lookForDropPlaceAgain();
    } else {
      _portal.hide();
    }
  }

  static bool _inside(BuildContext? context, Offset at) {
    final box = context?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return false;
    return (box.localToGlobal(Offset.zero) & box.size).contains(at);
  }

  void _moved() {
    final at = _pointer.value;
    if (at == null ||
        !ref.read(chooserOpenProvider) ||
        ref.read(typedProvider).trim().isNotEmpty ||
        _inside(context, at) ||
        _inside(_chooser.currentContext, at)) {
      _closing?.cancel();
      _closing = null;
      return;
    }
    _closing ??= Timer(dropRest, () {
      _closing = null;
      if (mounted) ref.read(chooserOpenProvider.notifier).set(false);
    });
  }

  Widget _overlay(BuildContext context) {
    final box = this.context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return const SizedBox.shrink();
    final at = box.localToGlobal(Offset.zero) & box.size;
    final window = MediaQuery.sizeOf(context);
    final left = (at.center.dx - _ChooserList.width / 2)
        .clamp(
          Space.sm,
          math.max(Space.sm, window.width - _ChooserList.width - Space.sm),
        )
        .toDouble();
    return Positioned(
      left: left,
      bottom: window.height - at.top + Space.xs,
      child: _ChooserList(key: _chooser, room: at.top - Space.lg),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref
      ..listen(chooserOpenProvider, (_, _) => _sync())
      ..listen(landedProvider, (_, _) => _sync());
    final open = ref.watch(chooserOpenProvider);
    final colors = ModuloColors.of(context);
    return DragTarget<Playable>(
      // It takes nothing: reached, it opens the playlists.
      onWillAcceptWithDetails: (details) {
        if (details.data.current) return false;
        _closing?.cancel();
        _closing = null;
        ref.read(chooserOpenProvider.notifier).set(true);
        ref
            .read(dropOverProvider.notifier)
            .over(
              DropOver(
                'playlist',
                (playable, {required shift}) => 'Drop it on a playlist above',
              ),
            );
        return false;
      },
      onLeave: (_) => ref.read(dropOverProvider.notifier).left('playlist'),
      builder: (context, _, _) => OverlayPortal(
        controller: _portal,
        overlayChildBuilder: _overlay,
        child: Semantics(
          label: 'Playlist',
          child: _Station(
            label: 'Playlist',
            round: false,
            lit: open,
            disc: Icon(
              Icons.playlist_add,
              size: 22,
              color: open ? colors.accent : colors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// Every playlist that can be added to, over Playlist in the bar, as the
/// Add to playlist chooser has them: a new one first, then the rest, found
/// by what is typed. Each takes what is dropped on it; Enter drops it on
/// the first found, or makes a playlist of what was typed where none is.
class _ChooserList extends ConsumerStatefulWidget {
  const _ChooserList({super.key, required this.room});

  /// How high it can be, from Playlist up.
  final double room;

  static const width = 300.0;
  static const _row = 52.0;

  /// How the places in it are named, as [landedProvider] has them.
  static const ids = 'chooser ';

  @override
  ConsumerState<_ChooserList> createState() => _ChooserListState();
}

class _ChooserListState extends ConsumerState<_ChooserList> {
  final _keys = <Object, GlobalKey>{};

  GlobalKey _key(Object id) => _keys.putIfAbsent(id, GlobalKey.new);

  @override
  void initState() {
    super.initState();
    dropOnEnter = _enter;
  }

  @override
  void dispose() {
    if (dropOnEnter == _enter) dropOnEnter = null;
    super.dispose();
  }

  void _enter() {
    final playable = ref.read(draggingProvider);
    final typed = ref.read(typedProvider).trim();
    if (playable == null || typed.isEmpty) return;
    final found = playlistsFound(ref.read(playlistsProvider).value, typed);
    final read = ProviderScope.containerOf(context, listen: false).read;
    final first = found.firstOrNull;
    final id = '${_ChooserList.ids}${first?.id ?? 'new'}';
    final at = _keys[id]?.currentContext;
    if (at != null) dropOnPlaceAt(at, id);
    unawaited(
      first == null
          ? dropOnNewPlaylist(read, playable, newPlaylistName(playable, typed))
          : dropOnPlaylist(read, playable, first),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final playable =
        ref.watch(draggingProvider) ?? ref.read(draggingProvider.notifier).last;
    if (playable == null) return const SizedBox.shrink();
    final typed = ref.watch(typedProvider).trim();
    final playlists = ref.watch(playlistsProvider);
    final found = playlistsFound(playlists.value, typed);
    final landed = ref.watch(landedProvider);
    // What is under the pointer changes as the list does.
    ref.listen(typedProvider, (_, _) => lookForDropPlaceAgain());

    Widget row({
      required Object id,
      required Widget leading,
      required String title,
      String? detail,
      required bool enter,
      required String Function(Playable playable, {required bool shift}) says,
      required FutureOr<void> Function(Playable playable, ProviderReader read)
      onDrop,
    }) => KeyedSubtree(
      key: _key(id),
      child: DropPlace(
        id: id,
        says: says,
        onDrop: onDrop,
        builder: (context, over) {
          final lit = over || landed == id;
          return Container(
            height: _ChooserList._row,
            padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.md, 0),
            decoration: BoxDecoration(
              color: lit
                  ? colors.accent.withValues(alpha: 0.14)
                  : enter
                  ? colors.hover
                  : null,
              borderRadius: BorderRadius.circular(Radii.card),
              border: Border.all(
                color: lit ? colors.accent : Colors.transparent,
                width: 2,
              ),
            ),
            child: Row(
              children: [
                SizedBox.square(dimension: 38, child: leading),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: lit ? colors.accent : null,
                        ),
                      ),
                      if (detail != null)
                        Text(
                          detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.textMuted,
                          ),
                        ),
                    ],
                  ),
                ),
                if (enter)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colors.selected,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      'Enter',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );

    final rows = <Widget>[
      row(
        id: '${_ChooserList.ids}new',
        leading: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.selected,
            borderRadius: BorderRadius.circular(Radii.cover),
          ),
          child: const Icon(Icons.add, size: 20),
        ),
        title: typed.isEmpty ? 'New playlist' : 'New playlist "$typed"',
        enter: typed.isNotEmpty && found.isEmpty,
        says: (playable, {required shift}) => typed.isEmpty
            ? 'Make a new playlist of "${playable.title}"'
            : 'Make a playlist "$typed" of "${playable.title}"',
        onDrop: (playable, read) =>
            dropOnNewPlaylist(read, playable, newPlaylistName(playable, typed)),
      ),
      for (final (index, playlist) in found.indexed)
        row(
          id: '${_ChooserList.ids}${playlist.id}',
          leading: CollectionArtView(art: playlist.art, size: 38),
          title: playlist.name,
          detail: trackCount(playlist.trackCount),
          enter: typed.isNotEmpty && index == 0,
          says: (playable, {required shift}) =>
              'Add "${playable.title}" to "${playlist.name}"',
          onDrop: (playable, read) => dropOnPlaylist(read, playable, playlist),
        ),
    ];

    // As many rows as fit over Playlist, eight at most, and the rest
    // scrolled to.
    final listRoom = math.max(
      _ChooserList._row * 2,
      math.min(_ChooserList._row * 8.5, widget.room - 96),
    );
    return Material(
      color: colors.raised,
      elevation: 16,
      shadowColor: Colors.black,
      borderRadius: BorderRadius.circular(Radii.sheet),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: _ChooserList.width,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.sm,
            Space.md,
            Space.sm,
            Space.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  Space.sm,
                  0,
                  Space.sm,
                  Space.sm,
                ),
                child: Text(
                  'Add "${playable.title}" to',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
              // What is typed finds them: there is no field to click, as
              // the pointer has its hands full.
              Container(
                height: 36,
                margin: const EdgeInsets.only(bottom: Space.sm),
                padding: const EdgeInsets.symmetric(horizontal: Space.md),
                decoration: BoxDecoration(
                  color: colors.hover,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: typed.isEmpty ? Colors.transparent : colors.accent,
                    width: 1.5,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(Icons.search, size: 16, color: colors.textMuted),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: Text(
                        typed.isEmpty ? 'Type to find one' : typed,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: typed.isEmpty ? colors.textMuted : null,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: listRoom),
                child: DragEdgeScroll(
                  builder: (context, controller) => ListView(
                    controller: controller,
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    children: rows,
                  ),
                ),
              ),
              if (typed.isNotEmpty && found.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(Space.sm),
                  child: Text(
                    'No playlist has "$typed" in its name',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textMuted,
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

/// A list that scrolls on its own while something dragged is held near its
/// top or foot, where there is more that way: slowly where the band starts
/// and fast at its far side. The band reaches [inside] into the list and
/// [outside] beyond it, so that the last row showing still takes a drop.
/// Scrolled under the pointer, by this or by a wheel, what the pointer is
/// over is looked for again.
class DragEdgeScroll extends ConsumerStatefulWidget {
  const DragEdgeScroll({
    super.key,
    required this.builder,
    this.controller,
    this.inside = 28,
    this.outside = 0,
  });

  /// What scrolls the list, where it has its own; otherwise it is given
  /// one.
  final ScrollController? controller;

  /// The list, scrolled by the controller it is given.
  final Widget Function(BuildContext context, ScrollController controller)
  builder;
  final double inside;
  final double outside;

  @override
  ConsumerState<DragEdgeScroll> createState() => _DragEdgeScrollState();
}

class _DragEdgeScrollState extends ConsumerState<DragEdgeScroll>
    with SingleTickerProviderStateMixin {
  final _own = ScrollController();
  ScrollController get _controller => widget.controller ?? _own;
  late final _ticker = createTicker(_tick);
  late final ValueNotifier<Offset?> _pointer;

  /// How fast it scrolls, in pixels a second; up where less than none.
  double _speed = 0;
  Duration? _last;

  @override
  void initState() {
    super.initState();
    _pointer = ref.read(dropPointerProvider)..addListener(_moved);
  }

  @override
  void dispose() {
    _pointer.removeListener(_moved);
    _ticker.dispose();
    _own.dispose();
    super.dispose();
  }

  void _moved() {
    final at = _pointer.value;
    final box = context.findRenderObject();
    if (at == null ||
        box is! RenderBox ||
        !box.hasSize ||
        !box.attached ||
        !_controller.hasClients) {
      _go(0);
      return;
    }
    final local = box.globalToLocal(at);
    final size = box.size;
    final position = _controller.position;
    final inside = widget.inside;
    final band = inside + widget.outside;
    var depth = 0.0;
    if (local.dx >= 0 && local.dx <= size.width) {
      final fromTop = local.dy;
      final fromFoot = size.height - local.dy;
      if (fromTop < inside &&
          fromTop > -widget.outside &&
          position.pixels > position.minScrollExtent) {
        depth = -(inside - fromTop) / band;
      } else if (fromFoot < inside &&
          fromFoot > -widget.outside &&
          position.pixels < position.maxScrollExtent) {
        depth = (inside - fromFoot) / band;
      }
    }
    // 120 pixels a second where the band starts, 800 at its far side.
    _go(depth == 0 ? 0 : depth.sign * (120 + 680 * depth * depth));
  }

  void _go(double speed) {
    _speed = speed;
    if (speed == 0) {
      if (_ticker.isActive) _ticker.stop();
      _last = null;
    } else if (!_ticker.isActive) {
      _last = null;
      unawaited(_ticker.start());
    }
  }

  void _tick(Duration elapsed) {
    final last = _last;
    _last = elapsed;
    if (!_controller.hasClients) return _go(0);
    final seconds = last == null
        ? 1 / 60
        : ((elapsed - last).inMicroseconds / 1e6).clamp(0.0, 0.064);
    final position = _controller.position;
    final to = (position.pixels + _speed * seconds).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (to != position.pixels) _controller.jumpTo(to);
    if (to <= position.minScrollExtent || to >= position.maxScrollExtent) {
      _go(0);
    }
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollUpdateNotification>(
        onNotification: (_) {
          if (ref.read(draggingProvider) != null) lookForDropPlaceAgain();
          return false;
        },
        child: widget.builder(context, _controller),
      );
}

/// Up next, at the right of the page while something is dragged: a tab,
/// which opens into this device's queue as the pointer reaches it, to put
/// it between two songs; or the queue of a device rested on in the bar.
/// It closes once the pointer has been away from it for a moment. Not
/// while the panel of what is next is open beside the page, which takes
/// what is dropped itself.
class UpNextRail extends ConsumerStatefulWidget {
  const UpNextRail({super.key, required this.panelOpen});

  /// Whether Up next is open beside the page.
  final bool panelOpen;

  static const tab = 52.0;
  static const width = 312.0;

  @override
  ConsumerState<UpNextRail> createState() => _UpNextRailState();
}

class _UpNextRailState extends ConsumerState<UpNextRail> {
  late final ValueNotifier<Offset?> _pointer;
  Timer? _closing;

  @override
  void initState() {
    super.initState();
    _pointer = ref.read(dropPointerProvider)..addListener(_moved);
  }

  @override
  void dispose() {
    _pointer.removeListener(_moved);
    _closing?.cancel();
    super.dispose();
  }

  void _moved() {
    final at = _pointer.value;
    final open = ref.read(railProvider);
    final box = context.findRenderObject();
    final inside =
        box is RenderBox &&
        box.hasSize &&
        at != null &&
        (box.localToGlobal(Offset.zero) & box.size).contains(at);
    // On it, or on the device in the bar whose queue it is.
    if (open == null ||
        at == null ||
        inside ||
        ref.read(dropOverProvider)?.id == 'device $open') {
      _closing?.cancel();
      _closing = null;
      return;
    }
    _closing ??= Timer(dropRest, () {
      _closing = null;
      if (mounted) ref.read(railProvider.notifier).set(null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final playable = ref.watch(draggingProvider);
    final landed = ref.watch(landedProvider);
    final open = ref.watch(railProvider);
    final landing = landed is String && landed.startsWith(_RailQueue.ids);
    final shown = (playable != null && !playable.current) || landing;
    // Open on its own only where the panel of what is next is not.
    final tab = shown && !widget.panelOpen;
    final wide = shown && (open != null || landing);
    final colors = ModuloColors.of(context);
    final theme = Theme.of(context);
    final reduced = Motion.reduced(context);
    final width = wide
        ? UpNextRail.width
        : tab
        ? UpNextRail.tab
        : 0.0;
    final playback = ref.watch(playbackProvider);
    final all = roomDevicesOf(
      playback,
      ref.watch(devicesProvider),
      hereName: 'This device',
    );
    final device = all.where((one) => one.key == (open ?? 'here')).firstOrNull;
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedContainer(
        duration: reduced ? Duration.zero : Motion.page,
        curve: Motion.enter,
        width: width,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: colors.raised,
          borderRadius: BorderRadius.circular(Radii.panel),
          boxShadow: wide
              ? const [
                  BoxShadow(
                    color: Colors.black54,
                    blurRadius: 32,
                    offset: Offset(-8, 0),
                  ),
                ]
              : null,
        ),
        // Nothing in it while it is closed, to be found or read out.
        child: !tab && !wide
            ? null
            : OverflowBox(
                alignment: AlignmentDirectional.centerStart,
                minWidth: wide ? UpNextRail.width : UpNextRail.tab,
                maxWidth: wide ? UpNextRail.width : UpNextRail.tab,
                child: wide && device != null
                    ? _RailQueue(device: device)
                    : DragTarget<Playable>(
                        // It takes nothing: reached, it opens.
                        onWillAcceptWithDetails: (details) {
                          if (!details.data.current) {
                            ref.read(railProvider.notifier).set('here');
                            lookForDropPlaceAgain();
                          }
                          return false;
                        },
                        builder: (context, _, _) => Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.queue_music,
                              color: colors.textSecondary,
                            ),
                            const SizedBox(height: Space.md),
                            RotatedBox(
                              quarterTurns: 3,
                              child: Text(
                                'UP NEXT',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: colors.textSecondary,
                                  letterSpacing: 1.2,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
      ),
    );
  }
}

/// A device's queue at the right of the page: what plays, and what comes
/// next. Dropped on a song's upper half, it goes in before that song, and
/// on its lower half after it, as a line between them shows; never before
/// what plays.
class _RailQueue extends ConsumerWidget {
  const _RailQueue({required this.device});

  final RoomDevice device;

  /// How the places in it are named, as [landedProvider] has them.
  static const ids = 'queue ';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final playback = ref.watch(playbackProvider);
    final landed = ref.watch(landedProvider);
    final over = ref.watch(dropOverProvider);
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
    final shown = queue.skip(from).take(40).toList();
    final whose = device.here ? '' : ' on ${device.name}';

    String id(int at) => '$ids${device.key} $at';

    // A place to drop: it goes in at [at], which is after [after].
    Widget place(int at, String after, {Widget? child}) => DropPlace(
      id: id(at),
      says: (playable, {required shift}) =>
          'Put "${playable.title}" after "$after"$whose',
      onDrop: (playable, read) => dropIntoQueue(read, playable, device, at),
      builder: (context, _) => child ?? const SizedBox.expand(),
    );

    // The line where it would go.
    Widget line(int at) {
      final here = over?.id == id(at) || landed == id(at);
      return AnimatedContainer(
        duration: Motion.reduced(context) ? Duration.zero : Motion.hover,
        height: here ? 16 : 4,
        alignment: Alignment.center,
        child: here
            ? Container(
                height: 3,
                decoration: BoxDecoration(
                  color: colors.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              )
            : null,
      );
    }

    final rows = <Widget>[];
    for (final (offset, item) in shown.indexed) {
      final at = from + offset;
      // Before the one playing is after it, as nothing goes ahead of it.
      final before = offset == 0 ? at + 1 : at;
      final beforeSays = offset == 0
          ? item.track.title
          : shown[offset - 1].track.title;
      rows
        ..add(
          SizedBox(
            height: 48,
            child: Stack(
              children: [
                Row(
                  children: [
                    SizedBox(
                      width: 22,
                      child: offset == 0
                          ? PlayingMark(playing: device.playing, size: 14)
                          : Text(
                              '$offset',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.textMuted,
                              ),
                            ),
                    ),
                    ArtImage(
                      source: item.art,
                      size: 36,
                      icon: Icons.music_note,
                    ),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: offset == 0 ? colors.accent : null,
                            ),
                          ),
                          Text(
                            item.track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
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
          ),
        )
        ..add(place(at + 1, item.track.title, child: line(at + 1)));
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.md, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  device.here ? 'Up next' : device.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              const SizedBox(width: Space.sm),
              Text(
                device.here ? 'Drop between songs' : 'Up next there',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.sm),
          Expanded(
            child: DragEdgeScroll(
              builder: (context, controller) => ListView(
                controller: controller,
                padding: const EdgeInsets.only(bottom: Space.lg),
                children: shown.isEmpty
                    ? [
                        place(
                          from,
                          'nothing: it starts',
                          child: SizedBox(height: 48, child: line(from)),
                        ),
                      ]
                    : rows,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
