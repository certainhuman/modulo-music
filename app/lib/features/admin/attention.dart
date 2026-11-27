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
                "MODULO_YTDLP points to nothing, so YouTube Music can't "
                'be used.',
          ),
        ],
        ToolState.failed => [
          (title: "yt-dlp won't run", detail: "It didn't report its version."),
        ],
        ToolState.ready || null => const [],
      },
    if (tools != null && tools.ffmpeg.state != ToolState.ready)
      (
        title: "ffmpeg won't run",
        detail:
            "Some audio, including Opus, can't be measured, and streams "
            "can't be cached. Set MODULO_FFMPEG on the server.",
      ),
    if (wantsYtdlp && streams != null && streams.resting)
      (
        title: 'YouTube Music paused for streams',
        detail:
            'It kept refusing, so only yt-dlp is used until '
            '${until(streams)}. Streams start slower.',
      ),
    if (searches != null && searches.resting)
      (
        title: 'YouTube Music paused for searches',
        detail:
            'It kept refusing, so searches skip it until ${until(searches)}.',
      ),
    if (scanError != null)
      (title: 'The music folder scan stopped early', detail: scanError),
    if (contact != null && contact.inUse == null)
      (
        title: 'No contact set',
        detail:
            'MusicBrainz may throttle servers without one. Set one under '
            'Contact.',
      ),
    for (final disk in storage?.disks ?? const <ServerDisk>[])
      if (disk.low)
        (title: '${disk.name} is nearly full', detail: 'Less than 5 GB free.'),
  ];
}
