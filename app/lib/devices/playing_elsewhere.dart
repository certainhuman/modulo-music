import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/shell/adaptive_shell.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/bits.dart';

/// Where the music is, when that is not simply here: what is said of it,
/// whether it is waited for, whether the device controlled is out of touch,
/// where it is another device's own music that is spoken of, that device,
/// and whether it is a listen party's.
typedef WhereLine = ({
  String text,
  bool waits,
  bool outOfTouch,
  RemoteDevice? elsewhere,
  bool together,
});

/// What there is to say of where the music is, if anything: music on its
/// way to another device, the device the app controls, and whether it is
/// out of touch or slow to answer; that another device started what plays
/// here; and with nothing playing here, what plays on another, to carry on
/// with or control: "Galaxy S24 is playing Lucky".
///
/// [inPlayer] is for where the player's own track is shown, which is about
/// what is in it: what other devices happen to play is left out. [onPhone]
/// adds what waits, paused, on another device, for a phone with nothing
/// here, which then has no mini player to find the devices by. In a listen
/// [party], it says whose music this is, or how many listen along.
WhereLine? whereLine(
  PlaybackState playback,
  DevicesState devices, {
  required bool inPlayer,
  required bool onPhone,
  PartyState party = const PartyState(),
}) {
  final remote = playback.remote;
  final moving = devices.moving;
  final together = party.party;

  String? text;
  var waits = false;
  var outOfTouch = false;
  var inParty = false;
  RemoteDevice? elsewhere;
  if (moving != null) {
    text = moving.to == null
        ? 'Moving to this device…'
        : 'Moving to ${moving.name}…';
    waits = true;
  } else if (remote != null) {
    if (!remote.online) {
      outOfTouch = true;
      waits = !devices.cantReach;
      text = devices.cantReach
          ? "Can't reach ${remote.name}"
          : '${whereItPlays(remote)}…';
    } else if (devices.waitingFor case final name?) {
      text = 'Waiting for $name…';
      waits = true;
    } else {
      text = whereItPlays(remote);
    }
  } else if (together != null) {
    inParty = true;
    final host = together.hostName;
    if (party.hosting) {
      final listening = together.listening.length;
      text = listening == 0
          ? 'Listen party'
          : 'Listen party · $listening listening';
    } else if (!together.host.online) {
      text = 'Waiting for $host…';
      waits = true;
    } else if (party.sittingOut) {
      text = "Paused: $host's listen party";
    } else {
      text = 'Listening with $host';
    }
  } else if (playback.playing && playback.current != null) {
    if (playback.startedBy case final name?) text = 'Started from $name';
  } else if (!inPlayer) {
    final online = devices.online;
    final plays = online
        .where((device) => device.playing && device.hasQueue)
        .firstOrNull;
    if (plays != null) {
      text = '${plays.name} is playing ${plays.state!.current!.track.title}';
      elsewhere = plays;
    } else if (onPhone && playback.current == null) {
      final waiting = online.where((device) => device.hasQueue).firstOrNull;
      if (waiting != null) {
        text =
            'Paused on ${waiting.name}: '
            '${waiting.state!.current!.track.title}';
        elsewhere = waiting;
      }
    }
  }
  if (text == null) return null;
  return (
    text: text,
    waits: waits,
    outOfTouch: outOfTouch,
    elsewhere: elsewhere,
    together: inParty,
  );
}

/// Where the music is, as said beside the player's own track: on the mini
/// player, in place of who made it.
final whereInPlayerProvider = Provider<WhereLine?>(
  (ref) => whereLine(
    ref.watch(playbackProvider),
    ref.watch(devicesProvider),
    inPlayer: true,
    onPhone: false,
    party: ref.watch(partyProvider),
  ),
);

/// The colour for what is said of where the music is: the accent, or that
/// of something wrong once a device cannot be reached.
Color whereColor(BuildContext context, WhereLine line) {
  final scheme = Theme.of(context).colorScheme;
  return line.outOfTouch && !line.waits ? scheme.error : scheme.primary;
}

/// The mark before what is said of where the music is.
Widget whereMark(WhereLine line, Color color, {double size = 14}) => line.waits
    ? WaitingMark(color: color, size: size - 2)
    : Icon(
        line.outOfTouch
            ? Icons.link_off
            : line.together
            ? Icons.groups
            : Icons.devices,
        size: size,
        color: color,
      );

/// Leaves the device that is out of touch for this one.
class _UseThisDevice extends ConsumerWidget {
  const _UseThisDevice({this.forThumb = false});

  /// As high as a thumb needs, rather than as a line of text.
  final bool forThumb;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton(
    style: TextButton.styleFrom(
      foregroundColor: Theme.of(context).colorScheme.onSurface,
      minimumSize: Size(48, forThumb ? 48 : 24),
      padding: const EdgeInsets.symmetric(horizontal: Space.sm),
      tapTargetSize: forThumb
          ? MaterialTapTargetSize.padded
          : MaterialTapTargetSize.shrinkWrap,
      visualDensity: forThumb ? null : VisualDensity.compact,
      textStyle: Theme.of(context).textTheme.labelMedium,
    ),
    onPressed: ref.read(playbackSyncProvider).controlThisDevice,
    child: const Text(
      'Use this device',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    ),
  );
}

/// A line by the player's own track saying where the music is, when that
/// is not simply here (see [whereLine]), which shows the devices when
/// pressed. It is part of the player, as the track's name is, and not
/// something laid over the page; it takes no room with nothing to say.
class PlayingElsewhere extends ConsumerWidget {
  const PlayingElsewhere({
    super.key,
    this.inPlayer = false,
    this.forThumb = false,
  });

  /// In the full player, which is about what is in it: what other devices
  /// happen to play is left to the player bar outside.
  final bool inPlayer;

  /// As high as a thumb needs, as along the top of a player, where there is
  /// the room; otherwise as high as a line of text.
  final bool forThumb;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final line = whereLine(
      ref.watch(playbackProvider),
      ref.watch(devicesProvider),
      inPlayer: inPlayer,
      onPhone: false,
      party: ref.watch(partyProvider),
    );
    if (line == null) return const SizedBox.shrink();
    final color = whereColor(context, line);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Semantics(
            container: true,
            button: true,
            // Where the platform does not speak announcements, a change
            // here is spoken as it happens.
            liveRegion: !MediaQuery.supportsAnnounceOf(context),
            label: '${line.text}. Choose a device',
            // What it says is said once, so what it does is given again.
            onTap: () => showDevices(context),
            excludeSemantics: true,
            child: InkWell(
              onTap: () => showDevices(context),
              borderRadius: BorderRadius.circular(4),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: forThumb ? 48 : 0),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      whereMark(line, color),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          line.text,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(color: color),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (line.outOfTouch) _UseThisDevice(forThumb: forThumb),
      ],
    );
  }
}

/// On a phone with nothing in its player, which then has no mini player:
/// where the music is, in the mini player's place and its shape, leading to
/// the devices. What another device plays is shown as the mini player
/// would show it once that device is controlled: its track, and under it
/// where it plays. Takes no room otherwise.
class PlayingElsewhereCard extends ConsumerWidget {
  const PlayingElsewhereCard({super.key});

  /// As high as the mini player.
  static const height = 56.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playback = ref.watch(playbackProvider);
    // With something in it, the mini player says where it plays.
    if (playback.current != null) return const SizedBox.shrink();
    final line = whereLine(
      playback,
      ref.watch(devicesProvider),
      inPlayer: false,
      onPhone: MediaQuery.sizeOf(context).width < desktopBreakpoint,
    );
    if (line == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final palette = ModuloColors.of(context);
    final color = whereColor(context, line);
    final theirs = line.elsewhere?.state?.current;
    final Widget leading;
    final Widget names;
    if (line.elsewhere case final device? when theirs != null) {
      leading = ArtImage(source: theirs.art, size: 40, icon: Icons.music_note);
      names = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            theirs.track.title,
            style: theme.textTheme.titleSmall,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            whereItPlays(device),
            style: theme.textTheme.bodySmall?.copyWith(color: color),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      );
    } else {
      leading = SizedBox.square(
        dimension: 40,
        child: Center(child: whereMark(line, color, size: 22)),
      );
      names = Text(
        line.text,
        style: theme.textTheme.titleSmall,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.xs),
      child: Material(
        color: palette.selected,
        borderRadius: BorderRadius.circular(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              Expanded(
                child: Semantics(
                  container: true,
                  button: true,
                  // Where the platform does not speak announcements, a
                  // change here is spoken as it happens.
                  liveRegion: !MediaQuery.supportsAnnounceOf(context),
                  label: '${line.text}. Choose a device',
                  // What it says is said once, so what it does is given
                  // again.
                  onTap: () => showDevices(context),
                  excludeSemantics: true,
                  child: InkWell(
                    onTap: () => showDevices(context),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: height),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.sm,
                          vertical: Space.xs,
                        ),
                        child: Row(
                          children: [
                            leading,
                            const SizedBox(width: Space.md),
                            Expanded(child: names),
                            if (!line.outOfTouch) ...[
                              const SizedBox(width: Space.sm),
                              Icon(
                                Icons.devices,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: Space.sm),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (line.outOfTouch)
                // With large text it wraps, leaving half for what is said.
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth / 2,
                  ),
                  child: const _UseThisDevice(forThumb: true),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
