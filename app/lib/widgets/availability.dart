import 'package:material_ui/material_ui.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/widgets/cover_grid.dart';

/// Where a track's audio is, as far as playing it goes. In order of how
/// near to hand it is: what streams needs the server and a source, what is
/// on the server needs the server, and what is downloaded needs nothing.
///
/// A downloaded track is on the server too, so a track shows the one state
/// furthest along, and the words are the same everywhere: "streams", "on
/// your server", "downloaded".
enum Availability {
  /// Nothing can play it now: the server has no audio for it and cannot
  /// stream.
  none(
    icon: Icons.music_off_outlined,
    label: 'No audio',
    explanation: "Your server can't get audio for it",
  ),

  /// The server streams it from a source when it plays, keeping no copy of
  /// it yet.
  streams(
    icon: Icons.sensors,
    label: 'Streams',
    explanation: 'Streams when played. Not on your server yet',
  ),

  /// The server is getting audio for it.
  gettingAudio(
    icon: Icons.cloud_download_outlined,
    label: 'Getting audio',
    explanation: 'Your server is getting the audio',
  ),

  /// The server has its audio.
  onServer(
    icon: Icons.cloud_done_outlined,
    label: 'On your server',
    explanation: 'On your server',
  ),

  /// Its audio is on its way to this device.
  downloading(
    icon: Icons.downloading,
    label: 'Downloading',
    explanation: 'Downloading to this device',
  ),

  /// Its audio is on this device, and plays without the server.
  downloaded(
    // A tick over a line, unlike the arrow that downloads.
    icon: Icons.download_done,
    label: 'Downloaded',
    explanation: 'Downloaded to this device',
  ),

  /// Offline, and not on this device: it plays once the server is back.
  notDownloaded(
    icon: Icons.cloud_off_outlined,
    label: 'Not downloaded',
    explanation: 'Not downloaded. Plays when your server is back',
  );

  const Availability({
    required this.icon,
    required this.label,
    required this.explanation,
  });

  final IconData icon;

  /// A word or two for it.
  final String label;

  /// What it means, as a tooltip says it.
  final String explanation;
}

/// Why what cannot be played without the server is grayed out, where it
/// is: not downloaded, or, where nothing can be, as in a web browser, only
/// that it needs the server.
String notHereWords({required bool downloads}) => downloads
    ? Availability.notDownloaded.explanation
    : 'Plays when your server is back';

/// The mark for where a track's or album's audio is. Only "downloaded" is
/// in color: the one state that holds without the server.
class AvailabilityMark extends StatelessWidget {
  const AvailabilityMark(
    this.availability, {
    super.key,
    this.detail,
    this.size = 18,
    this.explanation,
  });

  final Availability availability;

  /// Added to the tooltip, such as the format of the audio on the server.
  final String? detail;
  final double size;

  /// What it means, in place of what [availability] says.
  final String? explanation;

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    final explanation = this.explanation ?? availability.explanation;
    final message = switch (detail) {
      final detail? when detail.isNotEmpty => '$explanation · $detail',
      _ => explanation,
    };
    // The tooltip is what a screen reader says of it, too.
    return Tooltip(
      message: message,
      child: Icon(
        availability.icon,
        size: size,
        color: switch (availability) {
          Availability.downloaded => colors.accent,
          Availability.notDownloaded || Availability.none => colors.textMuted,
          _ => colors.textSecondary,
        },
      ),
    );
  }
}

/// The mark on the cover of what cannot be played until the server is
/// back, grayed out: the mark its tracks have, saying why as they do.
CoverBadge notHereBadge({required bool downloads}) => (
  icon: Availability.notDownloaded.icon,
  label: notHereWords(downloads: downloads),
  muted: true,
);

/// The mark on what was changed where the server could not be told, until
/// it has been: an album added to the library, a track to a playlist.
class PendingMark extends StatelessWidget {
  const PendingMark({super.key, this.size = 18});

  final double size;

  static const icon = Icons.cloud_upload_outlined;
  static const words = 'Sent when your server is back';

  @override
  Widget build(BuildContext context) => Tooltip(
    message: words,
    child: Icon(icon, size: size, color: ModuloColors.of(context).textMuted),
  );
}

/// What a cover is marked with while what it is of waits to be sent, as
/// [PendingMark] marks a row.
const pendingBadge = (
  icon: PendingMark.icon,
  label: PendingMark.words,
  muted: true,
);

/// A line saying, once, why the rows below it that are grayed out are:
/// [words], beside the mark they have.
class OfflineNote extends StatelessWidget {
  const OfflineNote(this.words, {super.key});

  final String words;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Row(
        children: [
          Icon(
            Availability.notDownloaded.icon,
            size: 16,
            color: colors.textMuted,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              words,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The mark an album gets on its cover or row, or `null` for the plain
/// case: on the server, and not downloaded. Most albums end up there, so
/// only what differs from it is marked.
CoverBadge? albumBadge({
  required bool downloaded,
  required bool partlyDownloaded,
  int? tracks,
  int? tracksWithAudio,
}) {
  if (downloaded) {
    return (
      icon: Availability.downloaded.icon,
      label: Availability.downloaded.explanation,
      muted: false,
    );
  }
  if (partlyDownloaded) {
    return (
      icon: Availability.downloading.icon,
      label: 'Partly downloaded to this device',
      muted: true,
    );
  }
  if (tracks != null && tracks > 0 && tracksWithAudio == 0) {
    return (
      icon: Availability.streams.icon,
      label: 'Streams when played. None of it is on your server yet',
      muted: true,
    );
  }
  return null;
}

/// Where an album's audio is, in words for its page: how much of it is on
/// the server, and whether it is downloaded. Empty for an album with no
/// tracks.
List<String> albumAudioWords({
  required int tracks,
  required int tracksWithAudio,
  required bool streaming,
  required bool downloaded,
  required bool partlyDownloaded,
}) {
  if (tracks == 0) return const [];
  return [
    if (tracksWithAudio >= tracks)
      'On your server'
    else if (tracksWithAudio > 0)
      '$tracksWithAudio of $tracks on your server'
    else if (streaming)
      'Streams'
    else
      'No audio yet',
    if (downloaded) 'Downloaded' else if (partlyDownloaded) 'Partly downloaded',
  ];
}
