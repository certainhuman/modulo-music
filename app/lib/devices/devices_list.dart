import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/device_room.dart';
import 'package:modulo/devices/drag_shelf.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/devices/playing_elsewhere.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/player_showing.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/motion.dart';

bool _inPlayer(BuildContext context) =>
    context.findAncestorWidgetOfExactType<FullPlayer>() != null;

/// Shows the account's devices where the player is, with nothing opened
/// over it: in the panel at the right of a window wide enough for one, and
/// otherwise in the full player, beside what is up next and the lyrics.
/// From inside the full player, that is where they show.
///
/// With [toggle], as from their button, they go again if they are showing.
void showDevices(BuildContext context, {bool toggle = false}) {
  final container = ProviderScope.containerOf(context, listen: false);
  if (_inPlayer(context)) {
    final showing = container.read(playerShowingProvider.notifier);
    toggle
        ? showing.toggle(PlayerShowing.devices)
        : showing.show(PlayerShowing.devices);
  } else if (MediaQuery.sizeOf(context).width >= DesktopPanels.from) {
    final panel = container.read(rightPanelProvider.notifier);
    toggle ? panel.toggle(RightPanel.devices) : panel.show(RightPanel.devices);
  } else {
    showFullPlayer(context, showing: PlayerShowing.devices);
  }
}

/// Where the music is while the app controls [remote], in a few words.
String whereItPlays(RemoteDevice remote) => switch (remote) {
  _ when !remote.online => 'Reconnecting to ${remote.name}',
  _ when !remote.hasQueue => 'Controlling ${remote.name}',
  _ when remote.playing => 'Playing on ${remote.name}',
  _ => 'Paused on ${remote.name}',
};

/// Where the player bar's line about where the music is starts and ends:
/// at the cover of what plays, and at the devices button.
class RemoteLineAnchors extends InheritedWidget {
  const RemoteLineAnchors({
    super.key,
    required this.cover,
    required this.button,
    required super.child,
  });

  final GlobalKey cover;
  final GlobalKey button;

  static RemoteLineAnchors? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RemoteLineAnchors>();

  @override
  bool updateShouldNotify(RemoteLineAnchors oldWidget) =>
      cover != oldWidget.cover || button != oldWidget.button;
}

/// What the devices button says when pointed at with the music here: the
/// other devices that are playing, and how many more there are.
String devicesTip(DevicesState devices) {
  final others = devices.others;
  final playing = [
    for (final device in others)
      if (device.playing && device.hasQueue) device,
  ];
  final ready = others
      .where((device) => device.online && !device.asleep)
      .length;
  final away = others.length - ready;
  final rest = ready - playing.length;
  // Nothing more to say than what it is, while none of them plays.
  if (playing.isEmpty) return 'Devices';
  return [
    'Devices',
    for (final device in playing.take(3))
      '${device.name} · ${device.state!.current!.track.title}',
    if (playing.length > 3) '${playing.length - 3} more playing',
    [if (rest > 0) '$rest more ready', if (away > 0) '$away away'].join(', '),
  ].where((line) => line.isNotEmpty).join('\n');
}

/// Shows the devices, and hides them again where they show beside it:
/// highlighted while they show.
///
/// While the music is elsewhere it says where, as it is part of the player:
/// in a window, it becomes the name of the device it plays on, in the
/// accent, or in the color of something wrong once that can't be reached,
/// going round while the music moves. On a phone, where there is no room
/// for a name, the devices are lit and marked at their corner. In words,
/// it says so when pointed at, and to assistive technology.
class DevicesButton extends ConsumerWidget {
  const DevicesButton({super.key, this.size = 20, this.forThumb = false});

  final double size;

  /// On a phone: as large as a thumb needs.
  final bool forThumb;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playback = ref.watch(playbackProvider);
    final devices = ref.watch(devicesProvider);
    final remote = playback.remote;
    // Where the music is, while that is not simply here.
    final where = remote != null || devices.moving != null
        ? whereLine(playback, devices, inPlayer: true, onPhone: false)
        : null;
    final scheme = Theme.of(context).colorScheme;
    final colors = ModuloColors.of(context);
    // Where pressing it shows the devices beside it, it says whether they
    // show; where it opens the player on them, there is nothing to say.
    final inPlayer = _inPlayer(context);
    final beside =
        inPlayer || MediaQuery.sizeOf(context).width >= DesktopPanels.from;
    final open =
        beside &&
        (inPlayer
            ? ref.watch(playerShowingProvider) == PlayerShowing.devices
            : ref.watch(rightPanelProvider) == RightPanel.devices);
    final anchor = RemoteLineAnchors.maybeOf(context)?.button;
    if (where != null && !forThumb) {
      final color = whereColor(context, where);
      final moving = devices.moving;
      final name = moving != null
          ? moving.name
          : remote?.name ?? 'Another device';
      final icon = where.waits
          ? SmallSpinner(size: 16, label: where.text)
          : Icon(
              where.outOfTouch
                  ? Icons.link_off
                  : platformIcon(
                      moving != null
                          ? devices.devices[moving.to]?.platform
                          : remote?.platform,
                    ),
              size: 18,
            );
      return Semantics(
        liveRegion: !MediaQuery.supportsAnnounceOf(context),
        child: Padding(
          key: anchor,
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Tooltip(
            message: '${where.text}. Devices',
            child: TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: color,
                backgroundColor: color.withValues(alpha: open ? 0.26 : 0.16),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: Space.md),
                maximumSize: const Size(180, 40),
                textStyle: Theme.of(context).textTheme.labelLarge,
              ),
              icon: icon,
              // Said, as it is shown, of the button: whether they show.
              label: Semantics(
                selected: beside ? open : null,
                child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              onPressed: () => showDevices(context, toggle: true),
            ),
          ),
        ),
      );
    }
    // At the foot of a phone's player it is one of the pills there, and
    // filled as they are while what it shows is shown.
    final filled = open && inPlayer && forThumb;
    final color = filled
        ? colors.panel
        : where != null || open
        ? scheme.primary
        : forThumb
        ? scheme.onSurface
        : colors.textSecondary;
    final device = Icon(where == null ? Icons.devices_other : Icons.devices);
    // What is out of the ordinary, over the corner of the devices it is
    // about, in a color of its own: never the devices icon's.
    final mark = switch (where) {
      null => null,
      _ when where.waits => WaitingMark(
        color: filled ? scheme.primary : scheme.onSurface,
        size: size * 0.6,
        waitsFor: where.moves ? WaitsFor.move : WaitsFor.answer,
        toHere: where.toHere,
      ),
      _ when where.outOfTouch => Icon(
        Icons.link_off,
        size: size * 0.7,
        color: whereColor(context, where),
      ),
      _ => null,
    };
    return IconButton(
      key: anchor,
      tooltip: where?.text ?? (forThumb ? 'Devices' : devicesTip(devices)),
      isSelected: beside ? open : null,
      iconSize: size,
      visualDensity: forThumb ? VisualDensity.standard : VisualDensity.compact,
      constraints: forThumb
          ? const BoxConstraints(minWidth: 48, minHeight: 48)
          : null,
      style: filled
          ? IconButton.styleFrom(
              backgroundColor: scheme.onSurface,
              foregroundColor: colors.panel,
            )
          : null,
      color: color,
      // Where the platform does not speak announcements, a change of where
      // the music is, which the shell announces elsewhere, is spoken here
      // as it happens: the button's own node, which this is part of, says
      // it.
      icon: Semantics(
        liveRegion: where != null && !MediaQuery.supportsAnnounceOf(context),
        child: mark == null
            ? device
            : Badge(
                label: mark,
                // Nothing behind it: its color sets it apart.
                backgroundColor: Colors.transparent,
                padding: EdgeInsets.zero,
                largeSize: size * 0.7,
                alignment: AlignmentDirectional.bottomEnd,
                offset: Offset(size * 0.1, -size * 0.55),
                child: device,
              ),
      ),
      onPressed: () => showDevices(context, toggle: true),
    );
  }
}

/// A line along the top of the player bar from the cover of what plays to
/// the devices button, while the music is on another device: its dashes
/// flow while it plays there, and it breaks, in the color of something
/// wrong, once that device can't be reached. Nothing otherwise.
class RemoteLine extends ConsumerStatefulWidget {
  const RemoteLine({super.key, required this.cover, required this.button});

  final GlobalKey cover;
  final GlobalKey button;

  @override
  ConsumerState<RemoteLine> createState() => _RemoteLineState();
}

class _RemoteLineState extends ConsumerState<RemoteLine> {
  final _self = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final playback = ref.watch(playbackProvider);
    final devices = ref.watch(devicesProvider);
    final remote = playback.remote;
    if (remote == null || devices.moving != null) return const SizedBox();
    final scheme = Theme.of(context).colorScheme;
    final broken = !remote.online && devices.cantReach;
    final color = broken ? scheme.error : scheme.primary;
    return IgnorePointer(
      child: Ticking(
        running: remote.playing && !broken,
        builder: (context, seconds) => CustomPaint(
          key: _self,
          painter: _BarLine(
            self: _self,
            cover: widget.cover,
            button: widget.button,
            color: color,
            broken: broken,
            seconds: seconds,
          ),
        ),
      ),
    );
  }
}

class _BarLine extends CustomPainter {
  _BarLine({
    required this.self,
    required this.cover,
    required this.button,
    required this.color,
    required this.broken,
    required this.seconds,
  }) : super(repaint: seconds);

  final GlobalKey self;
  final GlobalKey cover;
  final GlobalKey button;
  final Color color;
  final bool broken;
  final ValueListenable<double> seconds;

  Rect? _rectOf(GlobalKey key, RenderBox me) {
    // Not findRenderObject, which asserts that what it is called on is in
    // the tree: in the frame what the line runs to goes, its key still finds
    // it, taken out, until the frame ends.
    final box = (key.currentContext as Element?)?.renderObject;
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final origin = box.localToGlobal(Offset.zero, ancestor: me);
    return origin & box.size;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final me = self.currentContext?.findRenderObject();
    if (me is! RenderBox) return;
    final from = _rectOf(cover, me);
    final to = _rectOf(button, me);
    if (from == null || to == null) return;
    const top = 3.0;
    final points = [
      Offset(from.center.dx, from.top),
      Offset(from.center.dx, top),
      Offset(to.center.dx, top),
      Offset(to.center.dx, to.top),
    ];
    final path = Path()..moveTo(points[0].dx, points[0].dy);
    for (final point in points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    if (!broken) {
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6
          ..strokeJoin = StrokeJoin.round
          ..color = color.withValues(alpha: 0.18),
      );
    }
    final dash = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..color = color;
    const on = 4.0;
    const off = 8.0;
    final shift = broken ? 0.0 : (seconds.value * 20) % (on + off);
    // Where it breaks: between what plays and the controls.
    final gap = from.right + Space.xl;
    for (final metric in path.computeMetrics()) {
      for (var at = -on + shift; at < metric.length; at += on + off) {
        final start = math.max(0.0, at);
        final end = math.min(metric.length, at + on);
        if (end <= start) continue;
        final where = metric.getTangentForOffset(start)!.position;
        if (broken && (where.dx - gap).abs() < 18 && where.dy < 6) continue;
        final segment = metric.extractPath(start, end);
        canvas.drawPath(
          segment,
          broken && where.dx > gap
              ? (Paint()
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 2
                  ..strokeCap = StrokeCap.round
                  ..color = color.withValues(alpha: 0.45))
              : dash,
        );
      }
    }
    if (broken) {
      final centre = Offset(gap, top + 1);
      canvas.drawCircle(centre, 10, Paint()..color = const Color(0xFF2A1615));
      canvas.drawCircle(
        centre,
        10,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = color,
      );
      final icon = TextPainter(
        text: TextSpan(
          text: String.fromCharCode(Icons.link_off.codePoint),
          style: TextStyle(
            fontFamily: Icons.link_off.fontFamily,
            package: Icons.link_off.fontPackage,
            fontSize: 13,
            color: color,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      icon.paint(canvas, centre - Offset(icon.width / 2, icon.height / 2));
    }
  }

  @override
  bool shouldRepaint(_BarLine oldDelegate) => true;
}

/// What the player says in place of who made what plays while the music
/// is not simply here (see [whereLine]): in the accent, or in the color of
/// something wrong once the device can't be reached. [otherwise] while
/// there is nothing to say.
class PlaysWhere extends ConsumerWidget {
  const PlaysWhere({super.key, required this.otherwise, this.style});

  final Widget otherwise;
  final TextStyle? style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(dropNoticeProvider);
    if (notice != null) {
      final accent = Theme.of(context).colorScheme.primary;
      final style = (this.style ?? Theme.of(context).textTheme.bodySmall)
          ?.copyWith(color: accent);
      final undo = notice.undo;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              notice.text,
              style: style,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (undo != null) ...[
            const SizedBox(width: Space.sm),
            SizedBox(
              height: 22,
              child: FilledButton.tonal(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                  minimumSize: const Size(0, 22),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  textStyle: Theme.of(context).textTheme.labelSmall,
                ),
                onPressed: () {
                  undo();
                  ref.read(dropNoticeProvider.notifier).clear();
                },
                child: const Text('Undo'),
              ),
            ),
          ],
        ],
      );
    }
    final line = whereLine(
      ref.watch(playbackProvider),
      ref.watch(devicesProvider),
      inPlayer: true,
      onPhone: false,
    );
    if (line == null) return otherwise;
    final color = whereColor(context, line);
    final style = (this.style ?? Theme.of(context).textTheme.bodySmall)
        ?.copyWith(color: color);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        whereMark(line, color, size: (style?.fontSize ?? 12) + 2),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            line.text,
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// The icon for a kind of device.
IconData platformIcon(String? platform) => switch (platform) {
  'android' || 'ios' => Icons.smartphone,
  'windows' || 'linux' || 'macos' => Icons.computer,
  'web' => Icons.language,
  _ => Icons.devices_other,
};

/// How long ago, in a few words.
String agoInWords(Duration ago) => switch (ago) {
  _ when ago.inMinutes < 1 => 'just now',
  _ when ago.inHours < 1 =>
    '${ago.inMinutes} ${ago.inMinutes == 1 ? 'minute' : 'minutes'} ago',
  _ when ago.inDays < 1 =>
    '${ago.inHours} ${ago.inHours == 1 ? 'hour' : 'hours'} ago',
  _ => '${ago.inDays} ${ago.inDays == 1 ? 'day' : 'days'} ago',
};

/// This device and the account's others, as a room: see [DeviceRoom].
class DevicesList extends StatelessWidget {
  const DevicesList({super.key, this.volume = true, this.atFoot = false});

  /// Whether the device the player controls has its volume here: where the
  /// player around the list has that itself, once is enough.
  final bool volume;

  /// On a phone: the devices are at the foot of the room they have, by the
  /// player's controls, where a thumb reaches them, rather than at its top.
  final bool atFoot;

  @override
  Widget build(BuildContext context) =>
      DeviceRoom(atFoot: atFoot, volume: volume);
}
