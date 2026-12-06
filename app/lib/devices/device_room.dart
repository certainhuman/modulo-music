import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/device_parts.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/drag_shelf.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/motion.dart';
import 'package:modulo/widgets/set_large.dart';

/// A device as the room shows it: this one, or another of the account's.
@immutable
class RoomDevice {
  const RoomDevice({
    required this.name,
    required this.icon,
    this.device,
    this.song,
    this.playing = false,
    this.online = true,
    this.asleep = false,
    this.controlled = false,
    this.moving = false,
    this.lost = false,
  });

  /// The device as the server tells of it; `null` for this one.
  final RemoteDevice? device;
  final String name;
  final IconData icon;

  /// What it has: plays, has paused, or last played.
  final QueueItem? song;
  final bool playing;
  final bool online;

  /// Online, but where nothing sent to it can start until it is opened.
  final bool asleep;

  /// Whether the player controls it.
  final bool controlled;

  /// Whether music is on its way to it.
  final bool moving;

  /// The one the player controls, out of touch.
  final bool lost;

  String get key => device?.id ?? 'here';
  bool get here => device == null;

  /// Asleep or gone: there, but nothing can be sent to it.
  bool get away => !here && (!online || asleep);

  /// Whether music can be sent to it.
  bool get takes => here || (online && !asleep);
}

/// This device and the account's others, in the order they keep: this one
/// first, then the others as [DevicesState.listed] has them.
List<RoomDevice> roomDevicesOf(
  PlaybackState playback,
  DevicesState devices, {
  required String hereName,
}) {
  final remote = playback.remote;
  final local = playback.here ?? playback;
  final moving = devices.moving;
  // By name alone, so that none moves when it goes out of touch or wakes.
  final others = devices.listed(remote)
    ..sort((a, b) {
      final named = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return named != 0 ? named : a.id.compareTo(b.id);
    });
  return [
    RoomDevice(
      name: hereName,
      icon: platformIcon(thisPlatform),
      song: local.current,
      playing: local.playing && local.current != null,
      controlled: remote == null,
      moving: moving != null && moving.to == null,
    ),
    for (final listed in others)
      () {
        // The one controlled, as the player knows it.
        final device = remote?.id == listed.id ? remote! : listed;
        return RoomDevice(
          device: device,
          name: device.name,
          icon: platformIcon(device.platform),
          song: device.state?.current,
          playing: device.playing && device.hasQueue,
          online: device.online,
          asleep: device.online && device.asleep,
          controlled: remote?.id == device.id,
          moving: moving?.to == device.id,
          lost: remote?.id == device.id && !device.online,
        );
      }(),
  ];
}

/// A song picked up in the room, from the device that has it.
@immutable
class DeviceSong {
  const DeviceSong(this.from);

  final RoomDevice from;
}

/// How many other devices keep the room's shape around this one. Past that
/// they settle into a grid: playing, ready, and away folded into a row.
const roomHolds = 5;

/// The account's devices as places around this one, each with the cover
/// of what it has. A song is moved by dragging it from one device to
/// another; a device tapped shows what else can be done with it, by the
/// thumb on a phone and under the room elsewhere. The device the player
/// controls is joined to this one by a line, which breaks where it is out
/// of touch.
///
/// [atFoot] is for a phone: everything as low as it goes, where the thumb
/// reaches, and what a device can do under it, by the player's controls.
class DeviceRoom extends ConsumerStatefulWidget {
  const DeviceRoom({super.key, this.atFoot = false, this.volume = true});

  final bool atFoot;

  /// Whether the device the player controls has its volume here.
  final bool volume;

  @override
  ConsumerState<DeviceRoom> createState() => _DeviceRoomState();
}

class _DeviceRoomState extends ConsumerState<DeviceRoom> {
  /// The device tapped last, by [RoomDevice.key].
  String? _chosen;

  /// Whether the devices that are away show, past [roomHolds].
  bool _awayShown = false;

  void _choose(RoomDevice device) =>
      setState(() => _chosen = _chosen == device.key ? null : device.key);

  /// Moves [song] to [target], or brings it here.
  void _drop(DeviceSong song, RoomDevice target) {
    final sync = ref.read(playbackSyncProvider);
    final from = song.from;
    if (target.here) {
      if (from.device case final device?) sync.moveHere(device, play: true);
    } else {
      sync.moveTo(target.device!, from: from.device, fromHere: from.here);
    }
    setState(() => _chosen = null);
  }

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(devicesProvider);
    final playback = ref.watch(playbackProvider);
    final online = ref.watch(onlineProvider);
    final hereName = isPhone(context) ? 'This phone' : 'This device';
    final all = roomDevicesOf(playback, devices, hereName: hereName);
    final here = all.first;
    final others = all.skip(1).toList();
    final byKey = {for (final device in all) device.key: device};
    // A device out of touch, or music on its way, says so by itself.
    final chosen =
        byKey[_chosen] ??
        others.where((device) => device.lost).firstOrNull ??
        all.where((device) => device.moving).firstOrNull;
    final colors = ModuloColors.of(context);

    final Widget? note;
    if (!online) {
      note = _Note('Your other devices show up when the server is reachable.');
    } else if (!devices.connected) {
      note = const _Note('Looking for devices…');
    } else if (others.isEmpty) {
      note = const _Note('Sign in to Modulo on another device to see it here.');
    } else {
      note = null;
    }

    final station = _StationKit(
      chosen: chosen?.key,
      onTap: _choose,
      onDrop: _drop,
      onPlay: (playable, target) => dropOnDevice(
        ref,
        playable,
        target,
        say: (message) => ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message))),
      ),
      atFoot: widget.atFoot,
    );
    final room = others.length <= roomHolds
        ? _Arc(here: here, others: others, kit: station)
        : _Grid(
            here: here,
            others: others,
            kit: station,
            atFoot: widget.atFoot,
            awayShown: _awayShown,
            onAway: () => setState(() => _awayShown = !_awayShown),
          );
    final remote = playback.remote;
    final choices = chosen == null
        ? (note ??
              _Note(
                remote != null && !remote.hasQueue && remote.online
                    ? 'Music you play will play on ${remote.name}.'
                    : widget.atFoot
                    ? 'Drag the song to a device, or tap one'
                    : 'Drag a song onto a device, or click one.',
                center: true,
                color: colors.textMuted,
              ))
        : _Choices(
            key: ValueKey(chosen.key),
            device: chosen,
            here: here,
            atFoot: widget.atFoot,
            volume: widget.volume,
          );
    if (widget.atFoot) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: room),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.sm,
              Space.xs,
              Space.sm,
              Space.xs,
            ),
            // Sized at once where less movement is asked for: an
            // AnimatedSize of no time is laid out twice in one frame.
            child: Motion.reduced(context)
                ? choices
                : AnimatedSize(
                    duration: Motion.page,
                    curve: Motion.enter,
                    alignment: Alignment.bottomCenter,
                    child: choices,
                  ),
          ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.sm,
        vertical: Space.xs,
      ),
      children: [
        if (others.length <= roomHolds)
          SizedBox(height: _Arc.heightFor(context, others.length), child: room)
        else
          room,
        const SizedBox(height: Space.sm),
        choices,
      ],
    );
  }
}

/// What every station needs from the room.
class _StationKit {
  const _StationKit({
    required this.chosen,
    required this.onTap,
    required this.onDrop,
    required this.onPlay,
    required this.atFoot,
  });

  final String? chosen;
  final void Function(RoomDevice device) onTap;
  final void Function(DeviceSong song, RoomDevice target) onDrop;

  /// Something dragged from elsewhere: a song, an album.
  final void Function(Playable playable, RoomDevice target) onPlay;
  final bool atFoot;
}

/// Up to [roomHolds] others, in an arc around this device at the foot.
class _Arc extends StatelessWidget {
  const _Arc({required this.here, required this.others, required this.kit});

  final RoomDevice here;
  final List<RoomDevice> others;
  final _StationKit kit;

  /// How tall the arc is where it is not given all the room there is.
  static double heightFor(BuildContext context, int count) {
    final large = SetLarge.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final tall = switch (count) {
      0 => 170.0,
      <= 2 => 280.0,
      3 => 320.0,
      _ => 360.0,
    };
    return tall * large + scaler.scale(34) - 34;
  }

  @override
  Widget build(BuildContext context) {
    final large = SetLarge.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final label = scaler.scale(17) + scaler.scale(16) + 8;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final hereRadius = 40.0 * large;
        final radius = 32.0 * large;
        final centre = Offset(width / 2, height - label - hereRadius - 4);
        // As far out as fits beside it, and above it as far again and a
        // half at most.
        final across = math.max(radius * 2.4, width / 2 - radius - 10);
        final up = (centre.dy - radius - 36 * large).clamp(
          across * 0.8,
          across *
              switch (others.length) {
                <= 2 => 0.9,
                3 => 1.2,
                _ => 1.6,
              },
        );
        final angles = switch (others.length) {
          0 => const <double>[],
          1 => const [90.0],
          final count => [
            for (var at = 0; at < count; at++) 160 - at * 140 / (count - 1),
          ],
        };
        final places = [
          for (final angle in angles)
            centre +
                Offset(
                  across * math.cos(angle * math.pi / 180),
                  -up * math.sin(angle * math.pi / 180),
                ),
        ];
        // Each name as wide as the neighbours level with it leave room for.
        final nameWidths = [
          for (var at = 0; at < places.length; at++)
            () {
              var width = 120.0 * large;
              for (final next in [at - 1, at + 1]) {
                if (next < 0 || next >= places.length) continue;
                if ((places[next].dy - places[at].dy).abs() > 44 * large) {
                  continue;
                }
                width = math.min(
                  width,
                  (places[next].dx - places[at].dx).abs() - 6,
                );
              }
              return math.max(64.0, width);
            }(),
        ];
        final controlledAt = others.indexWhere((device) => device.controlled);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _Rings(
                  centre,
                  Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
            if (controlledAt >= 0)
              Positioned.fill(
                child: _Tether(
                  from: _edge(centre, places[controlledAt], hereRadius + 8),
                  to: _edge(places[controlledAt], centre, radius + 8),
                  broken: others[controlledAt].lost,
                  playing: others[controlledAt].playing,
                ),
              ),
            for (final (at, device) in others.indexed)
              _Station.at(
                place: places[at],
                device: device,
                radius: radius,
                nameWidth: nameWidths[at],
                kit: kit,
              ),
            _Station.at(
              place: centre,
              device: here,
              radius: hereRadius,
              nameWidth: 120 * large,
              kit: kit,
            ),
          ],
        );
      },
    );
  }
}

/// Where the line from [from] towards [to] leaves a round of [radius]
/// about [from].
Offset _edge(Offset from, Offset to, double radius) {
  final line = to - from;
  final length = line.distance;
  return length == 0 ? from : from + line / length * radius;
}

/// Past [roomHolds] others: a grid in parts, those playing, those ready,
/// and those away folded into a row. On a phone it runs upward from this
/// device, those playing lowest.
class _Grid extends StatelessWidget {
  const _Grid({
    required this.here,
    required this.others,
    required this.kit,
    required this.atFoot,
    required this.awayShown,
    required this.onAway,
  });

  final RoomDevice here;
  final List<RoomDevice> others;
  final _StationKit kit;
  final bool atFoot;
  final bool awayShown;
  final VoidCallback onAway;

  @override
  Widget build(BuildContext context) {
    final large = SetLarge.of(context);
    final radius = 26.0 * large;
    final playing = [
      for (final device in others)
        if (!device.away && device.song != null && device.playing) device,
    ];
    final ready = [
      for (final device in others)
        if (!device.away && !playing.contains(device)) device,
    ];
    final away = [
      for (final device in others)
        if (device.away) device,
    ];
    Widget tiles(List<RoomDevice> devices) => LayoutBuilder(
      builder: (context, constraints) {
        final columns = math.max(
          2,
          (constraints.maxWidth / (92 * large)).floor(),
        );
        final width = constraints.maxWidth / columns;
        return Wrap(
          children: [
            for (final device in devices)
              SizedBox(
                width: width,
                child: _Station(
                  device: device,
                  radius: radius,
                  nameWidth: width - 8,
                  kit: kit,
                ),
              ),
          ],
        );
      },
    );
    final parts = <Widget>[
      if (playing.isNotEmpty) ...[_Label('Playing'), tiles(playing)],
      if (ready.isNotEmpty) ...[_Label('Ready'), tiles(ready)],
      if (away.isNotEmpty) ...[
        _AwayRow(away: away, shown: awayShown, onTap: onAway),
        if (awayShown) tiles(away),
      ],
    ];
    final self = Center(
      child: _Station(
        device: here,
        radius: 36 * large,
        nameWidth: 140 * large,
        kit: kit,
      ),
    );
    final children = atFoot
        ? [
            if (away.isNotEmpty) ...[
              _AwayRow(away: away, shown: awayShown, onTap: onAway),
              if (awayShown) tiles(away),
            ],
            if (ready.isNotEmpty) ...[_Label('Ready'), tiles(ready)],
            if (playing.isNotEmpty) ...[_Label('Playing'), tiles(playing)],
            const SizedBox(height: Space.sm),
            self,
          ]
        : [self, const SizedBox(height: Space.sm), ...parts];
    if (!atFoot) {
      // Part of the list around it, which scrolls.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        reverse: true,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.sm, Space.md, Space.sm, Space.xs),
    child: Text(
      text.toUpperCase(),
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: ModuloColors.of(context).textMuted,
        letterSpacing: 1,
      ),
    ),
  );
}

/// The devices that are away, as one row that shows them when tapped.
class _AwayRow extends StatelessWidget {
  const _AwayRow({
    required this.away,
    required this.shown,
    required this.onTap,
  });

  final List<RoomDevice> away;
  final bool shown;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(Radii.card),
      child: Semantics(
        button: true,
        expanded: shown,
        label: 'Away: ${away.length}, asleep or gone',
        excludeSemantics: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.sm),
            child: Row(
              children: [
                AnimatedRotation(
                  turns: shown ? 0.25 : 0,
                  duration: Motion.reduced(context)
                      ? Duration.zero
                      : Motion.hover,
                  child: Icon(Icons.chevron_right, color: colors.textMuted),
                ),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Text(
                    'Away · ${away.length}',
                    style: Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: colors.textSecondary),
                  ),
                ),
                for (final device in away.take(5))
                  Padding(
                    padding: const EdgeInsets.only(left: 2),
                    child: Icon(device.icon, size: 16, color: colors.textMuted),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A device: a round place with its icon, the cover of what it has on its
/// shoulder, and its name under it. Songs are dropped on it, and its own
/// is picked up from it.
class _Station extends StatelessWidget {
  const _Station({
    super.key,
    required this.device,
    required this.radius,
    required this.nameWidth,
    required this.kit,
  });

  /// Placed with the middle of its round at [place].
  static Widget at({
    required Offset place,
    required RoomDevice device,
    required double radius,
    required double nameWidth,
    required _StationKit kit,
  }) {
    final width = math.max(nameWidth, radius * 2 + 24);
    return Positioned(
      left: place.dx - width / 2,
      top: place.dy - radius - _Station.above(radius),
      width: width,
      child: _Station(
        key: ValueKey(device.key),
        device: device,
        radius: radius,
        nameWidth: nameWidth,
        kit: kit,
      ),
    );
  }

  /// Room over the round for what it has.
  static double above(double radius) => radius * 0.55;

  final RoomDevice device;
  final double radius;
  final double nameWidth;
  final _StationKit kit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final accent = theme.colorScheme.primary;
    final danger = theme.colorScheme.error;
    final chosen = kit.chosen == device.key;
    final song = device.song;
    final what = switch (device) {
      RoomDevice(lost: true) => "Can't reach it",
      RoomDevice(moving: true) => 'Moving here…',
      RoomDevice(asleep: true) => 'Asleep',
      RoomDevice(online: false) => 'Gone',
      RoomDevice(here: true, controlled: false) => 'Remote',
      _ => null,
    };
    final said = [
      device.name,
      if (song != null)
        '${device.playing
                ? 'playing'
                : device.online
                ? 'paused'
                : 'last played'} '
            '${song.track.title}',
      ?what,
      if (device.controlled && !device.here) 'controlled',
    ].join(', ');
    final round = DragTarget<Object>(
      onWillAcceptWithDetails: (details) => switch (details.data) {
        DeviceSong(:final from) => from.key != device.key && device.takes,
        Playable() => device.takes,
        _ => false,
      },
      onAcceptWithDetails: (details) => switch (details.data) {
        final DeviceSong song => kit.onDrop(song, device),
        final Playable playable => kit.onPlay(playable, device),
        _ => null,
      },
      builder: (context, candidates, _) {
        final over = candidates.isNotEmpty;
        final Color fill;
        final Color edge;
        final Color ink;
        if (device.lost) {
          fill = danger.withValues(alpha: 0.12);
          edge = danger;
          ink = danger;
        } else if (over || device.controlled && !device.here) {
          fill = accent.withValues(alpha: 0.18);
          edge = accent;
          ink = accent;
        } else if (device.here && device.controlled && song != null) {
          fill = accent.withValues(alpha: 0.16);
          edge = accent;
          ink = accent;
        } else if (chosen) {
          fill = colors.selected;
          edge = theme.colorScheme.onSurface;
          ink = theme.colorScheme.onSurface;
        } else {
          fill = colors.raised;
          edge = colors.hover;
          ink = device.away ? colors.textMuted : colors.textSecondary;
        }
        return AnimatedScale(
          scale: over ? 1.15 : 1,
          duration: Motion.reduced(context) ? Duration.zero : Motion.hover,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (device.moving)
                SizedBox.square(
                  dimension: radius * 2 + 12,
                  child: Ticking(
                    rest: 0.4,
                    builder: (context, seconds) => CustomPaint(
                      painter: _Going(seconds: seconds, color: accent),
                    ),
                  ),
                ),
              AnimatedContainer(
                duration: Motion.reduced(context)
                    ? Duration.zero
                    : Motion.hover,
                width: radius * 2,
                height: radius * 2,
                decoration: ShapeDecoration(
                  color: device.online || device.here
                      ? fill
                      : Colors.transparent,
                  shape: CircleBorder(
                    side: BorderSide(
                      color: edge,
                      width: chosen || device.controlled || over ? 2 : 1.5,
                    ),
                  ),
                  shadows: chosen
                      ? [
                          BoxShadow(
                            color: theme.colorScheme.onSurface.withValues(
                              alpha: 0.08,
                            ),
                            spreadRadius: 6,
                          ),
                        ]
                      : null,
                ),
                child: Icon(
                  device.lost ? Icons.link_off : device.icon,
                  size: radius * 0.75,
                  color: ink,
                ),
              ),
            ],
          ),
        );
      },
    );
    final disc = song == null
        ? null
        : _Disc(
            song: song,
            playing: device.playing && !device.away,
            size: device.here ? radius * 1.1 : radius * 0.85,
            faded: device.away && !device.lost,
          );
    final picked = disc == null
        ? null
        : Draggable<DeviceSong>(
            data: DeviceSong(device),
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: Transform.translate(
              offset: Offset(-radius * 1.1, -radius * 1.1),
              child: Opacity(
                opacity: 0.9,
                child: _Disc(
                  song: song!,
                  playing: false,
                  size: radius * 1.1,
                  lifted: true,
                ),
              ),
            ),
            childWhenDragging: Opacity(opacity: 0.25, child: disc),
            child: MouseRegion(cursor: SystemMouseCursors.grab, child: disc),
          );
    final nameStyle = theme.textTheme.labelLarge?.copyWith(
      color: device.lost
          ? danger
          : device.controlled && song != null || chosen
          ? (chosen && !device.controlled ? null : accent)
          : device.away
          ? colors.textMuted
          : null,
    );
    return Semantics(
      container: true,
      button: true,
      selected: chosen,
      label: said,
      onTap: () => kit.onTap(device),
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: radius * 2 + 24,
            height: radius * 2 + _Station.above(radius),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 12,
                  top: _Station.above(radius),
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => kit.onTap(device),
                      child: round,
                    ),
                  ),
                ),
                if (picked != null)
                  device.here
                      ? Positioned(
                          left: 12 + radius - radius * 0.55,
                          top: 0,
                          child: picked,
                        )
                      : Positioned(
                          left: 12 + radius * 1.35,
                          top: _Station.above(radius) - radius * 0.35,
                          child: Transform.rotate(angle: 0.1, child: picked),
                        ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: nameWidth,
            child: Column(
              children: [
                Text(
                  device.name,
                  style: nameStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
                if (what != null)
                  Text(
                    what,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: device.lost ? danger : colors.textMuted,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The cover of what a device has, with the playing mark over it while it
/// plays.
class _Disc extends StatelessWidget {
  const _Disc({
    required this.song,
    required this.playing,
    required this.size,
    this.faded = false,
    this.lifted = false,
  });

  final QueueItem song;
  final bool playing;
  final double size;
  final bool faded;
  final bool lifted;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: faded ? 0.45 : 1,
    child: DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.cover),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: lifted ? 0.6 : 0.5),
            blurRadius: lifted ? 24 : 12,
            offset: Offset(0, lifted ? 12 : 5),
          ),
        ],
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          ArtImage(source: song.art, size: size, icon: Icons.music_note),
          if (playing)
            Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(Radii.cover),
              ),
              child: Center(
                child: PlayingMark(
                  playing: true,
                  size: size * 0.6,
                  color: Colors.white,
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// Music on its way to a device: an arc going round it.
class _Going extends CustomPainter {
  _Going({required this.seconds, required this.color})
    : super(repaint: seconds);

  final ValueListenable<double> seconds;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1.5);
    canvas.drawArc(
      rect,
      seconds.value * 2 * math.pi * 0.8 - math.pi / 2,
      math.pi * 0.9,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_Going oldDelegate) => oldDelegate.color != color;
}

/// Rings around this device, fading out with distance.
class _Rings extends CustomPainter {
  _Rings(this.centre, this.color);

  final Offset centre;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    for (var at = 1; at < 8; at++) {
      final alpha = 0.05 * (1 - at / 8);
      canvas.drawCircle(
        centre,
        at * 72.0,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = color.withValues(alpha: alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_Rings oldDelegate) =>
      oldDelegate.centre != centre || oldDelegate.color != color;
}

/// The line from this device to the one the player controls: its dashes
/// flow while that one plays, and it breaks, in the color of something
/// wrong, where it is out of touch.
class _Tether extends StatelessWidget {
  const _Tether({
    required this.from,
    required this.to,
    required this.broken,
    required this.playing,
  });

  final Offset from;
  final Offset to;
  final bool broken;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = broken ? theme.colorScheme.error : theme.colorScheme.primary;
    return IgnorePointer(
      child: Ticking(
        running: playing && !broken,
        builder: (context, seconds) => CustomPaint(
          painter: _TetherPainter(
            from: from,
            to: to,
            color: color,
            broken: broken,
            seconds: seconds,
          ),
          child: broken
              ? Stack(
                  children: [
                    Positioned(
                      left: (from.dx + to.dx) / 2 - 15,
                      top: (from.dy + to.dy) / 2 - 15,
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: ShapeDecoration(
                          color: theme.colorScheme.surface,
                          shape: CircleBorder(side: BorderSide(color: color)),
                        ),
                        child: Icon(Icons.link_off, size: 16, color: color),
                      ),
                    ),
                  ],
                )
              : null,
        ),
      ),
    );
  }
}

class _TetherPainter extends CustomPainter {
  _TetherPainter({
    required this.from,
    required this.to,
    required this.color,
    required this.broken,
    required this.seconds,
  }) : super(repaint: seconds);

  final Offset from;
  final Offset to;
  final Color color;
  final bool broken;
  final ValueListenable<double> seconds;

  @override
  void paint(Canvas canvas, Size size) {
    final line = to - from;
    final length = line.distance;
    if (length < 1) return;
    final along = line / length;
    const dash = 4.0;
    const gap = 8.0;
    // Dashes flow from here towards the device.
    final shift = (seconds.value * 20) % (dash + gap);
    final glow = Paint()
      ..color = color.withValues(alpha: broken ? 0 : 0.2)
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    if (!broken) canvas.drawLine(from, to, glow);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    final middle = length / 2;
    for (var at = -dash + shift; at < length; at += dash + gap) {
      final start = math.max(0.0, at);
      final end = math.min(length, at + dash);
      if (end <= start) continue;
      // Where it is broken, no dashes near the middle.
      if (broken && (start - middle).abs() < 22) continue;
      final faded = broken && start > middle;
      canvas.drawLine(
        from + along * start,
        from + along * end,
        faded
            ? (Paint()
                ..color = color.withValues(alpha: 0.45)
                ..strokeWidth = 2.5
                ..strokeCap = StrokeCap.round)
            : paint,
      );
    }
  }

  @override
  bool shouldRepaint(_TetherPainter oldDelegate) =>
      oldDelegate.from != from ||
      oldDelegate.to != to ||
      oldDelegate.color != color ||
      oldDelegate.broken != broken;
}

class _Note extends StatelessWidget {
  const _Note(this.text, {this.center = false, this.color});

  final String text;
  final bool center;
  final Color? color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.sm, Space.sm, Space.sm, Space.xs),
    child: Text(
      text,
      textAlign: center ? TextAlign.center : TextAlign.start,
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: color ?? ModuloColors.of(context).textSecondary),
    ),
  );
}

/// Something that can be done with a device: a word or two on its button,
/// and the rest said when pointed at and to assistive technology.
class _Act {
  const _Act(this.label, this.says, this.run, {this.icon, this.main = false});

  final String label;
  final String says;
  final VoidCallback run;
  final IconData? icon;

  /// The likeliest wanted, drawn filled.
  final bool main;
}

/// How far into its song a device is, as minutes and seconds.
String _at(Duration position) {
  final seconds = position.inSeconds;
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

/// What can be done with the device chosen in the room: by the thumb on a
/// phone, a row of buttons; elsewhere, its own player too, which works
/// without the player leaving the device it is on.
class _Choices extends ConsumerWidget {
  const _Choices({
    super.key,
    required this.device,
    required this.here,
    required this.atFoot,
    required this.volume,
  });

  final RoomDevice device;
  final RoomDevice here;
  final bool atFoot;
  final bool volume;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final sync = ref.read(playbackSyncProvider);
    final playback = ref.watch(playbackProvider);
    final devices = ref.watch(devicesProvider);
    final now = ref.watch(clockProvider)();
    final remote = playback.remote;
    final mine = (musicSource(playback) == null
        ? (playback.here ?? playback).current
        : musicSource(playback)!.state?.current);
    final thisOne = isPhone(context) ? 'this phone' : 'this device';
    final acts = <_Act>[];
    String? said;
    final other = device.device;
    if (device.moving) {
      acts.add(_Act('Cancel', 'Cancel moving', sync.cancelMove));
    } else if (other == null) {
      if (remote != null) {
        if (remote.hasQueue) {
          // What is paused there comes here paused.
          final paused = !remote.playing;
          final title = remote.state!.current!.track.title;
          acts.add(
            _Act(
              paused ? 'Bring it here' : 'Play it here',
              paused ? 'Bring "$title" here, paused' : 'Play "$title" here',
              () => sync.moveHere(remote, play: paused ? null : true),
              icon: Icons.download_rounded,
              main: true,
            ),
          );
        }
        acts.add(
          _Act(
            'Use $thisOne',
            'Stop controlling ${remote.name} and use $thisOne',
            sync.controlThisDevice,
          ),
        );
      }
    } else if (device.lost) {
      final position = other.positionAt(now);
      if (other.hasQueue) {
        acts.add(
          _Act(
            'Play it here from ${_at(position)}',
            'Play "${other.state!.current!.track.title}" here from where it '
                'stopped',
            () => sync.moveHere(other, play: true),
            icon: Icons.download_rounded,
            main: true,
          ),
        );
      }
      acts.add(
        _Act(
          'Use $thisOne',
          'Stop controlling ${other.name} and use $thisOne',
          sync.controlThisDevice,
        ),
      );
      // Its round says so already.
    } else if (!device.online) {
      final ago = agoInWords(now.difference(other.seenAt));
      said = [?device.song?.track.title, 'last played $ago'].join(' · ');
      if (other.hasQueue) {
        acts.add(
          _Act(
            'Play it here',
            'Play "${other.state!.current!.track.title}" here',
            () => sync.moveHere(other, play: true),
            icon: Icons.download_rounded,
            main: true,
          ),
        );
      }
      if (ref.watch(onlineProvider) && devices.connected) {
        acts.add(
          _Act(
            "Remove until it's back",
            "Take it off the list until it's back",
            () => sync.forget(other),
            icon: Icons.close,
          ),
        );
      }
    } else if (device.asleep) {
      said = 'Asleep: open Modulo on it to play there';
      if (other.hasQueue) {
        acts.add(
          _Act(
            'Play it here',
            'Play "${other.state!.current!.track.title}" here',
            () => sync.moveHere(other, play: true),
            icon: Icons.download_rounded,
            main: true,
          ),
        );
      }
    } else {
      final theirs = other.state?.current;
      if (theirs != null) {
        acts.add(
          _Act(
            'Play it here',
            'Play "${theirs.track.title}" here',
            () => sync.moveHere(other, play: true),
            icon: Icons.download_rounded,
            main: !device.controlled,
          ),
        );
      }
      // Also to an empty device the player controls: what waits here.
      if (mine != null &&
          (!device.controlled || theirs == null) &&
          (theirs == null || theirs.track.id != mine.track.id)) {
        acts.add(
          _Act(
            theirs == null
                ? 'Play "${mine.track.title}" on it'
                : 'Play mine on it',
            theirs == null
                ? 'Play "${mine.track.title}" on ${other.name}'
                : 'Play "${mine.track.title}" on ${other.name} instead',
            () => sync.moveTo(other),
            main: theirs == null,
          ),
        );
      }
      if (device.controlled) {
        acts.add(
          _Act(
            'Use $thisOne',
            'Stop controlling ${other.name} and use $thisOne',
            sync.controlThisDevice,
          ),
        );
      } else {
        acts.add(
          _Act(
            'Control',
            'Control ${other.name} from the player, moving nothing',
            () => sync.control(other),
            icon: Icons.settings_remote_outlined,
          ),
        );
      }
    }

    final buttons = Wrap(
      spacing: Space.sm,
      runSpacing: Space.xs,
      alignment: atFoot ? WrapAlignment.center : WrapAlignment.start,
      children: [
        for (final act in acts)
          // A node of its own, for the tooltip's to be listed under.
          Semantics(
            container: true,
            child: Tooltip(
              message: act.says,
              child: act.main
                  ? FilledButton.icon(
                      onPressed: act.run,
                      icon: act.icon == null ? null : Icon(act.icon, size: 18),
                      label: Text(act.label, maxLines: 1),
                    )
                  : OutlinedButton.icon(
                      onPressed: act.run,
                      icon: act.icon == null ? null : Icon(act.icon, size: 18),
                      label: Text(act.label, maxLines: 1),
                    ),
            ),
          ),
      ],
    );
    final showsVolume = volume && device.controlled && !device.lost;
    final head = said == null
        ? null
        : Text(
            said,
            textAlign: atFoot ? TextAlign.center : TextAlign.start,
            style: theme.textTheme.bodySmall?.copyWith(
              color: device.lost
                  ? theme.colorScheme.error
                  : colors.textSecondary,
            ),
          );
    final ownPlayer =
        !atFoot &&
            other != null &&
            device.online &&
            !device.asleep &&
            other.hasQueue
        ? _DevicePlayer(device: other)
        : null;
    return Semantics(
      container: true,
      label: device.name,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ?ownPlayer,
          if (head != null)
            Padding(
              padding: const EdgeInsets.only(bottom: Space.xs),
              child: head,
            ),
          if (acts.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: ownPlayer == null ? 0 : Space.sm),
              child: buttons,
            ),
          if (showsVolume)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: Space.sm),
              child: DeviceVolume(),
            ),
        ],
      ),
    );
  }
}

/// Another device's own player, under the room: what it plays, how far
/// along, and its controls and volume, sent to it without the player
/// leaving the device it is on.
class _DevicePlayer extends ConsumerWidget {
  const _DevicePlayer({required this.device});

  final RemoteDevice device;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final sync = ref.read(playbackSyncProvider);
    final song = device.state!.current!;
    final clock = ref.read(clockProvider);
    final volume = device.state?.volume;
    return Material(
      color: colors.raised,
      borderRadius: BorderRadius.circular(Radii.panel),
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                ArtImage(source: song.art, size: 48, icon: Icons.music_note),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        song.track.title,
                        style: theme.textTheme.titleSmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        [
                          song.track.artist,
                          song.albumTitle,
                        ].where((part) => part.isNotEmpty).join(' · '),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: Space.sm),
            SizedBox(
              height: 4,
              child: Ticking(
                running: device.playing,
                builder: (context, seconds) => CustomPaint(
                  painter: _Along(
                    device: device,
                    clock: clock,
                    seconds: seconds,
                    color: theme.colorScheme.onSurface,
                    track: colors.hover,
                  ),
                ),
              ),
            ),
            const SizedBox(height: Space.xs),
            Row(
              children: [
                IconButton(
                  tooltip: 'Previous on ${device.name}',
                  icon: const Icon(Icons.skip_previous_rounded),
                  onPressed: () => sync.command(device, 'previous'),
                ),
                IconButton.filled(
                  tooltip: device.playing
                      ? 'Pause ${device.name}'
                      : 'Play on ${device.name}',
                  style: IconButton.styleFrom(
                    backgroundColor: theme.colorScheme.onSurface,
                    foregroundColor: colors.panel,
                  ),
                  icon: Icon(
                    device.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                  ),
                  onPressed: () =>
                      sync.command(device, device.playing ? 'pause' : 'resume'),
                ),
                IconButton(
                  tooltip: 'Next on ${device.name}',
                  icon: const Icon(Icons.skip_next_rounded),
                  onPressed: () => sync.command(device, 'next'),
                ),
                if (volume != null) ...[
                  const Spacer(),
                  Icon(Icons.volume_up, size: 18, color: colors.textSecondary),
                  SizedBox(
                    width: 110,
                    child: Semantics(
                      label: 'Volume of ${device.name}',
                      child: SliderOverlay(
                        child: Slider(
                          value: volume.clamp(0, 1),
                          semanticFormatterCallback: (value) =>
                              '${(value * 100).round()}%',
                          onChanged: (level) =>
                              sync.command(device, 'volume', {'level': level}),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// How far along its song a device is, as a line.
class _Along extends CustomPainter {
  _Along({
    required this.device,
    required this.clock,
    required this.seconds,
    required this.color,
    required this.track,
  }) : super(repaint: seconds);

  final RemoteDevice device;
  final DateTime Function() clock;
  final ValueListenable<double> seconds;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final length = device.state?.length ?? Duration.zero;
    final along = length > Duration.zero
        ? (device.positionAt(clock()).inMilliseconds / length.inMilliseconds)
              .clamp(0.0, 1.0)
        : 0.0;
    final radius = Radius.circular(size.height / 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, radius),
      Paint()..color = track,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Offset.zero & Size(size.width * along, size.height),
        radius,
      ),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_Along oldDelegate) => oldDelegate.device != device;
}
