import 'package:modulo/server/admin_models.dart';

/// Something wrong with the server that an administrator can do something
/// about, or should know of.
typedef Attention = ({String title, String detail});

/// What is wrong just now, going by what has been found out so far. What
/// has yet to load is not wrong. [clock] says a moment as a time of day.
List<Attention> needingAttention({
  required DateTime now,
  required String Function(DateTime) clock,
  ServerStatus? status,
  ServerTools? tools,
  ServerStorage? storage,
  ServerContact? contact,
}) {
  String until(DirectStatus direct) =>
      clock(now.add(direct.restingFor ?? Duration.zero));

  final streams = status?.streams;
  final searches = status?.searches;
  final scanError = status?.scan?.error;
  // With YouTube Music turned off there is no need of yt-dlp.
  final wantsYtdlp = status?.youtubeEnabled ?? false;
  return [
    if (wantsYtdlp)
      ...switch (tools?.ytdlp.state) {
        ToolState.notSet => [
          (
            title: 'yt-dlp is not set up',
            detail:
                'Nothing can be streamed or fetched from YouTube Music. '
                'Set MODULO_YTDLP on the server.',
          ),
        ],
        ToolState.notFound => [
          (
            title: 'yt-dlp is missing',
            detail:
                'Nothing is where MODULO_YTDLP says, so YouTube Music '
                'cannot be fetched from.',
          ),
        ],
        ToolState.failed => [
          (
            title: 'yt-dlp will not run',
            detail: 'It did not say which version it is when asked.',
          ),
        ],
        ToolState.ready || null => const [],
      },
    if (tools != null && tools.ffmpeg.state != ToolState.ready)
      (
        title: 'ffmpeg cannot be run',
        detail:
            'Some audio, Opus among it, cannot be measured, and streams '
            'cannot be kept. Set MODULO_FFMPEG on the server.',
      ),
    if (wantsYtdlp && streams != null && streams.resting)
      (
        title: 'YouTube Music is resting for streams',
        detail:
            'It kept refusing, so only yt-dlp is asked until '
            '${until(streams)}. Streams are slower to start.',
      ),
    if (searches != null && searches.resting)
      (
        title: 'YouTube Music is resting for searches',
        detail:
            'It kept refusing, so searches go without it until '
            '${until(searches)}.',
      ),
    if (scanError != null)
      (title: 'The music folder scan stopped early', detail: scanError),
    if (contact != null && contact.inUse == null)
      (
        title: 'No contact is set',
        detail:
            'MusicBrainz may slow down a server that names nobody to '
            'contact about it. Set one under Contact.',
      ),
    for (final disk in storage?.disks ?? const <ServerDisk>[])
      if (disk.low)
        (
          title: '${disk.name} is nearly full',
          detail: 'Less than 5 GB is free.',
        ),
  ];
}
