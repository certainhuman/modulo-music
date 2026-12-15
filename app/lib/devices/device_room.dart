import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/device_glyph.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/device_moves.dart';
import 'package:modulo/devices/device_parts.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/track_row.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/motion.dart';
import 'package:modulo/widgets/set_large.dart';

/// A device as the room shows it: this one, or another of the account's.
@immutable
class RoomDevice {
  const RoomDevice({
    required this.name,
    required this.platform,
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

  /// What it says it is: see [DeviceLook].
  final String? platform;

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
      platform: thisPlatform,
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
          platform: device.platform,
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
  /// Under the arc in a window, at least: the hint or the chosen device's
  /// buttons, and the space around them.
  static const under = 64.0;

  const DeviceRoom({super.key, this.atFoot = false, this.volume = true});

  final bool atFoot;

  /// Whether the device the player controls has its volume here.
  final bool volume;

  @override
  ConsumerState<DeviceRoom> createState() => _DeviceRoomState();
}

class _DeviceRoomState extends ConsumerState<DeviceRoom> {
  /// The device tapped last that it did not take control of, by
  /// [RoomDevice.key]: one away, which says why it can't be controlled,
  /// or the one controlled already, which shows its volume.
  String? _chosen;

  /// Whether the devices that are away show, past [roomHolds].
  bool _awayShown = false;

  /// Tapped, a device becomes the one the player controls: this one, to
  /// stop controlling another, or another that can be sent to. The one
  /// controlled already shows its volume, and one asleep or gone says why
  /// it can't be.
  void _tap(RoomDevice device) {
    final moves = ref.read(deviceMovesProvider);
    if (device.controlled || !device.takes) {
      setState(() => _chosen = _chosen == device.key ? null : device.key);
      return;
    }
    if (device.here) {
      moves.controlThisDevice();
    } else {
      unawaited(moves.control(device.device!));
    }
    setState(() => _chosen = null);
  }

  /// What can be done with [device], as its menu: none where nothing can.
  MenuEntries? _menuOf(RoomDevice device) {
    if (_actsFor(context, ref, device).acts.isEmpty) return null;
    return (_) => [
      for (final act in _actsFor(context, ref, device).acts)
        MenuAction(act.label, act.run, icon: act.icon),
    ];
  }

  /// Moves [song] to [target], or brings it here.
  void _drop(DeviceSong song, RoomDevice target) {
    final moves = ref.read(deviceMovesProvider);
    final from = song.from;
    if (target.here) {
      if (from.device case final device?) moves.moveHere(device, play: true);
    } else {
      moves.moveTo(target.device!, from: from.device, fromHere: from.here);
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
      onTap: _tap,
      menuOf: _menuOf,
      onDrop: _drop,
      onPlay: (playable, target) => dropOnDevice(
        ref.read,
        playable,
        target,
        say: (message) => ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message))),
      ),
      atFoot: widget.atFoot,
    );
    final arc = others.length <= roomHolds;
    final chosenActs = chosen == null ? null : _actsFor(context, ref, chosen);
    final room = arc
        ? _Arc(
            here: here,
            others: others,
            kit: station,
            marks: [
              for (final act in chosenActs?.acts ?? const <_Act>[])
                if (act.way == _Way.cancel) act,
            ],
          )
        : _Grid(
            here: here,
            others: others,
            kit: station,
            atFoot: widget.atFoot,
            awayShown: _awayShown,
            onAway: () => setState(() => _awayShown = !_awayShown),
          );
    final remote = playback.remote;
    final controlled = others
        .where((device) => device.controlled && !device.lost)
        .firstOrNull;
    final hint = _Note(
      remote != null && !remote.hasQueue && remote.online
          ? 'Music you play will play on ${remote.name}.'
          : widget.atFoot
          ? 'Tap a device to control it, or drag the song to it'
          : 'Click a device to control it, or drag a song onto it.',
      center: true,
      color: colors.textMuted,
    );
    final Widget choices;
    if (chosen != null) {
      choices = _Chosen(
        key: ValueKey(chosen.key),
        said: chosenActs!.said,
        // As a phone's own buttons are for the phone.
        volume: widget.volume && chosen.controlled && !chosen.lost,
        atFoot: widget.atFoot,
      );
    } else if (note != null) {
      choices = note;
    } else if (controlled != null && widget.volume) {
      // The volume of the one controlled, as a phone's own buttons are for
      // the phone.
      choices = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (remote != null && !remote.hasQueue) hint,
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: Space.sm),
            child: DeviceVolume(),
          ),
        ],
      );
    } else {
      choices = hint;
    }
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
                ? _KeepsRoom(color: colors.textMuted, child: choices)
                : AnimatedSize(
                    duration: Motion.page,
                    curve: Motion.enter,
                    alignment: Alignment.bottomCenter,
                    child: _KeepsRoom(color: colors.textMuted, child: choices),
                  ),
          ),
        ],
      );
    }
    const padding = EdgeInsets.symmetric(
      horizontal: Space.sm,
      vertical: Space.xs,
    );
    if (!arc) {
      return ListView(
        padding: padding,
        children: [
          room,
          const SizedBox(height: Space.sm),
          choices,
        ],
      );
    }
    final tall = _Arc.heightFor(context, others.length);
    return LayoutBuilder(
      builder: (context, constraints) =>
          // Shorter than the arc wants, as under other panels, it closes up
          // to the room it has, rather than scrolling off its devices.
          constraints.maxHeight < tall + DeviceRoom.under
          ? Padding(
              padding: padding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: room),
                  const SizedBox(height: Space.sm),
                  choices,
                ],
              ),
            )
          : ListView(
              padding: padding,
              children: [
                SizedBox(height: tall, child: room),
                const SizedBox(height: Space.sm),
                choices,
              ],
            ),
    );
  }
}

/// Under the devices at the foot of the room, [child]: the volume of the
/// one controlled, or a word on what to do where this one is, with room
/// kept for whichever is the taller, so that going from one device to
/// another moves no device.
class _KeepsRoom extends StatelessWidget {
  const _KeepsRoom({required this.color, required this.child});

  /// The word's color.
  final Color color;
  final Widget child;

  static double _volumeHeight(BuildContext context) {
    final slider = SliderTheme.of(context);
    return [
      20.0,
      slider.overlayShape?.getPreferredSize(true, false).height ?? 0,
      slider.thumbShape?.getPreferredSize(true, false).height ?? 0,
      slider.trackHeight ?? 0,
    ].reduce(math.max);
  }

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.bottomCenter,
    children: [
      // As tall as the volume's row: its icon, or the slider, worked out as
      // the slider works out its own height, rather than a slider drawn
      // for nothing, which assistive technology is told of all the same.
      SizedBox(width: double.infinity, height: _volumeHeight(context)),
      IgnorePointer(
        child: ExcludeSemantics(
          child: Visibility(
            visible: false,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: _Note(
              'Tap a device to control it, or drag the song to it',
              center: true,
              color: color,
            ),
          ),
        ),
      ),
      child,
    ],
  );
}

/// What every station needs from the room.
class _StationKit {
  const _StationKit({
    required this.chosen,
    required this.onTap,
    required this.menuOf,
    required this.onDrop,
    required this.onPlay,
    required this.atFoot,
  });

  final String? chosen;
  final void Function(RoomDevice device) onTap;

  /// What can be done with a device, as the menu it opens when
  /// right-clicked or held.
  final MenuEntries? Function(RoomDevice device) menuOf;
  final void Function(DeviceSong song, RoomDevice target) onDrop;

  /// Something dragged from elsewhere: a song, an album.
  final void Function(Playable playable, RoomDevice target) onPlay;
  final bool atFoot;
}

/// Up to [roomHolds] others, in an arc around this device at the foot.
class _Arc extends StatelessWidget {
  const _Arc({
    required this.here,
    required this.others,
    required this.kit,
    required this.marks,
  });

  final RoomDevice here;
  final List<RoomDevice> others;
  final _StationKit kit;

  /// Marks on a device, as to cancel music on its way.
  final List<_Act> marks;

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
        Offset? placeOf(String key) {
          if (key == 'here') return centre;
          final at = others.indexWhere((device) => device.key == key);
          return at < 0 ? null : places[at];
        }

        double radiusOf(String key) => key == 'here' ? hereRadius : radius;
        final chips = [
          for (final act in marks)
            if (placeOf(act.from) case final from?)
              Positioned(
                left:
                    from.dx +
                    radiusOf(act.from) *
                        (act.way == _Way.remove ? -0.85 : 0.85),
                top: from.dy - radiusOf(act.from) * 0.85,
                child: FractionalTranslation(
                  translation: const Offset(-0.5, -0.5),
                  child: _Mark(act: act),
                ),
              ),
        ];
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
            ...chips,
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
                    child: DeviceGlyph(
                      device.platform,
                      size: 16,
                      color: colors.textMuted,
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
    final menu = kit.menuOf(device);
    final subject = MenuSubject(title: device.name);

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
                child: Center(
                  child: device.lost
                      ? Icon(Icons.link_off, size: radius * 0.75, color: ink)
                      : DeviceGlyph(
                          device.platform,
                          size: radius * 0.8,
                          color: ink,
                        ),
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
      onTapHint: device.here
          ? (device.controlled ? null : 'stop controlling the other device')
          : device.takes && !device.controlled
          ? 'control it'
          : null,
      onLongPress: menu == null
          ? null
          : () =>
                showMenuAt(context, centerOf(context), menu, subject: subject),
      onLongPressHint: 'show what can be done with it',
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
                    child: ContextMenuArea(
                      entries: menu,
                      subject: subject,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => kit.onTap(device),
                        child: round,
                      ),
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
        // The cover's own corners, or its shadow's show round them.
        borderRadius: BorderRadius.circular(artCorner(size)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: lifted ? 0.6 : 0.5),
            blurRadius: lifted ? 24 : 12,
            offset: Offset(0, lifted ? 12 : 5),
          ),
        ],
      ),
      // The picture itself darkened and the bars drawn on it, inside its
      // clip: a box of its own over it, rounded apart, let the cover's
      // corners show round its own.
      child: ArtImage(
        source: song.art,
        size: size,
        icon: Icons.music_note,
        shaded: playing,
        overlay: playing
            ? CoverMark(
                child: PlayingMark(
                  playing: true,
                  size: size * 0.6,
                  color: Colors.white,
                ),
              )
            : null,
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

/// Where something that can be done with a device goes in the room: the
/// way the music goes. [here] is from a device to this one, [there] from
/// this one to a device, and [bar] down to the player, which then controls
/// that device; [cancel] and [remove] are marks on the device itself.
enum _Way { here, there, bar, cancel, remove }

/// Something that can be done with a device: in its menu, and some also
/// as a mark on it or an arrow from its player.
class _Act {
  const _Act(
    this.label,
    this.says,
    this.run, {
    required this.way,
    required this.from,
  });

  /// What it is called in the menu, and to find it by.
  final String label;

  /// What it does, in full: said when pointed at, where it is a mark or an
  /// arrow.
  final String says;
  final VoidCallback run;
  final _Way way;

  /// The device it starts from, by [RoomDevice.key]: where the music comes
  /// from, or goes to for [_Way.there]; the one controlled for [_Way.bar].
  final String from;

  IconData get icon => switch (way) {
    _Way.here => Icons.call_received_rounded,
    _Way.there => Icons.call_made_rounded,
    _Way.bar when from == 'here' => Icons.devices,
    _Way.bar => Icons.settings_remote_outlined,
    _Way.cancel || _Way.remove => Icons.close,
  };
}

/// How far into its song a device is, as minutes and seconds.
String _at(Duration position) {
  final seconds = position.inSeconds;
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

/// What can be done with [device], chosen in the room, and what more there
/// is to say of it. Read as it is asked for, so it serves a menu too.
({List<_Act> acts, String? said}) _actsFor(
  BuildContext context,
  WidgetRef ref,
  RoomDevice device,
) {
  final listed = ref.read(devicesProvider.notifier);
  final moves = ref.read(deviceMovesProvider);
  final playback = ref.read(playbackProvider);
  final devices = ref.read(devicesProvider);
  final now = ref.read(clockProvider)();
  final remote = playback.remote;
  final source = musicSource(playback);
  final mine = source == null
      ? (playback.here ?? playback).current
      : source.state?.current;
  final acts = <_Act>[];
  String? said;
  final other = device.device;
  // The player lets go of it, and what it plays is left there; named
  // where it is offered by this device rather than by that one.
  _Act stopControlling(String name, {bool named = false}) => _Act(
    named ? 'Stop controlling $name' : 'Stop controlling',
    'Stop controlling $name, leaving its music there',
    moves.controlThisDevice,
    way: _Way.bar,
    from: 'here',
  );
  _Act playHere(RemoteDevice from, {String? at}) {
    final title = from.state!.current!.track.title;
    return _Act(
      at == null ? 'Play "$title" here' : 'Play "$title" here from $at',
      at == null
          ? 'Play "$title" here'
          : 'Play "$title" here from where it stopped',
      () => moves.moveHere(from, play: true),
      way: _Way.here,
      from: from.id,
    );
  }

  if (device.moving) {
    acts.add(
      _Act(
        'Cancel moving',
        'Cancel moving',
        moves.cancelMove,
        way: _Way.cancel,
        from: device.key,
      ),
    );
  } else if (other == null) {
    if (remote != null) {
      if (remote.hasQueue) {
        // What is paused there comes here paused.
        final paused = !remote.playing;
        final title = remote.state!.current!.track.title;
        acts.add(
          _Act(
            paused ? 'Bring "$title" here' : 'Play "$title" here',
            paused ? 'Bring "$title" here, paused' : 'Play "$title" here',
            () => moves.moveHere(remote, play: paused ? null : true),
            way: _Way.here,
            from: remote.id,
          ),
        );
      }
      acts.add(stopControlling(remote.name, named: true));
    }
  } else if (device.lost) {
    if (other.hasQueue) {
      acts.add(playHere(other, at: _at(other.positionAt(now))));
    }
    acts.add(stopControlling(other.name));
  } else if (!device.online) {
    final ago = agoInWords(now.difference(other.seenAt));
    said = [?device.song?.track.title, 'last played $ago'].join(' · ');
    if (other.hasQueue) acts.add(playHere(other));
    if (ref.read(onlineProvider) && devices.connected) {
      acts.add(
        _Act(
          "Remove until it's back",
          "Take it off the list until it's back",
          () => listed.forget(other),
          way: _Way.remove,
          from: other.id,
        ),
      );
    }
  } else if (device.asleep) {
    said = 'Asleep: open Modulo on it to play there';
    if (other.hasQueue) acts.add(playHere(other));
  } else {
    final theirs = other.state?.current;
    if (theirs != null) acts.add(playHere(other));
    // A move takes the whole queue, where it is and whether it plays, so
    // it goes whatever is there: the same song too, as where it was moved
    // from. Also to an empty device the player controls: what waits here.
    if (mine != null && (!device.controlled || theirs == null)) {
      final title = mine.track.title;
      final same = theirs?.track.id == mine.track.id;
      acts.add(
        _Act(
          theirs == null || same
              ? 'Play "$title" on it'
              : 'Play "$title" on it instead',
          theirs == null || same
              ? 'Play "$title" on ${other.name}'
              : 'Play "$title" on ${other.name} instead',
          () => moves.moveTo(other),
          way: _Way.there,
          from: other.id,
        ),
      );
    }
    acts.add(
      device.controlled
          ? stopControlling(other.name)
          : _Act(
              'Control',
              'Control ${other.name} from the player',
              () => moves.control(other),
              way: _Way.bar,
              from: other.id,
            ),
    );
  }
  return (acts: acts, said: said);
}

/// A mark on a device, as to cancel music on its way to it: small to look
/// at, and as large as a thumb needs to press.
class _Mark extends StatelessWidget {
  const _Mark({required this.act});

  final _Act act;

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    return Semantics(
      key: ValueKey('act ${act.label}'),
      container: true,
      child: Tooltip(
        message: act.says,
        child: Material(
          type: MaterialType.transparency,
          child: InkResponse(
            onTap: act.run,
            radius: 24,
            child: Semantics(
              label: act.says,
              excludeSemantics: true,
              button: true,
              child: SizedBox.square(
                dimension: 48,
                child: Center(
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: colors.selected,
                      shape: CircleBorder(
                        side: BorderSide(color: colors.hover, width: 1.5),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(5),
                      child: Icon(
                        Icons.close,
                        size: 16,
                        color: Theme.of(context).colorScheme.onSurface,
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
}

/// What there is to say under the room of the device chosen in it: why
/// one asleep or gone can't be controlled, and what it last played; and,
/// for the one controlled, its [volume].
class _Chosen extends StatelessWidget {
  const _Chosen({
    super.key,
    required this.said,
    required this.volume,
    required this.atFoot,
  });

  final String? said;
  final bool volume;
  final bool atFoot;

  @override
  Widget build(BuildContext context) {
    final said = this.said;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (said != null)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.xs),
            child: Text(
              said,
              textAlign: atFoot ? TextAlign.center : TextAlign.start,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: ModuloColors.of(context).textSecondary),
            ),
          ),
        if (volume)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: Space.sm),
            child: DeviceVolume(),
          ),
      ],
    );
  }
}
