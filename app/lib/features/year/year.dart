import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/features/year/year_words.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

/// Whether the server looks back at the signed-in person's years, and can
/// be asked now: an older one does not, and nothing of a year shows then.
final yearsAvailableProvider = Provider<bool>(
  (ref) =>
      ref.watch(onlineProvider) &&
      (ref.watch(capabilitiesProvider).value?.years ?? false),
);

/// The years that can be looked back at, newest first, by this device's
/// clock. Empty where the server has none to show, or cannot be asked.
final yearsProvider = FutureProvider<List<YearOf>>((ref) async {
  if (!ref.watch(yearsAvailableProvider)) return const [];
  ref.watch(sessionProvider.select((session) => session.value?.identity));
  try {
    return await ref
        .watch(serverApiProvider)
        .years(utcOffset: ref.read(clockProvider)().timeZoneOffset);
  } on ServerException {
    return const [];
  }
});

/// The look back at one year, for as long as something shows it. `null`
/// for a year the server has none of.
final yearProvider = FutureProvider.autoDispose.family<YearSummary?, int>((
  ref,
  year,
) {
  if (!ref.watch(yearsAvailableProvider)) return null;
  ref.watch(sessionProvider.select((session) => session.value?.identity));
  return ref
      .watch(serverApiProvider)
      .year(year, utcOffset: ref.read(clockProvider)().timeZoneOffset);
});

/// How the year just over shows on Home.
enum YearArrival {
  /// Not opened yet: a row at the top.
  row,

  /// Opened, and it is still the December it arrived in: first among the
  /// shortcuts.
  shortcut,
}

/// The year that is just over on [day]. A year runs from 1 December to 30
/// November and is over on its 1 December: through December it is that
/// calendar year, and from January to November the one before.
int yearJustOver(DateTime day) => yearOfDay(day) - 1;

/// The year just over, where Home has something of it to show: `null` when
/// the server has no such year, and from January once it has been opened.
final yearOnHomeProvider = Provider<({int year, YearArrival as, bool today})?>((
  ref,
) {
  final years = ref.watch(yearsProvider).value;
  if (years == null) return null;
  final now = ref.watch(clockProvider)();
  final over = yearJustOver(now);
  final one = years.where((one) => one.year == over).firstOrNull;
  if (one == null) return null;
  final december = now.month == DateTime.december;
  if (!one.seen) {
    return (year: over, as: YearArrival.row, today: december && now.day == 1);
  }
  if (!december) return null;
  return (year: over, as: YearArrival.shortcut, today: false);
});

/// What a year is called: "Your 2027".
String yearName(int year) => 'Your $year';

/// The cover an album among those played shows, by where it is found:
/// in the catalog, or by its MusicBrainz release group alone.
ArtSource? heardAlbumArt(HeardAlbum? album) => switch (album) {
  HeardAlbum(:final albumId?) => ArtSource.album(albumId),
  HeardAlbum(:final releaseGroup?) => ArtSource.releaseGroup(releaseGroup),
  _ => null,
};

/// The cover of a song among those played: its album's, where the catalog
/// has the song.
ArtSource? heardSongArt(HeardSong song) => song.track?.art;

/// The picture of an artist among those played.
ArtSource? heardArtistArt(HeardArtist artist) =>
    switch (artist.musicbrainzId ?? artist.artistId) {
      final id? => ArtSource.artist(id),
      null => null,
    };

/// The covers that stand for a year, each once, the most played first: its
/// top albums, then each month's.
List<ArtSource> yearCovers(YearSummary year) {
  final covers = <ArtSource>[];
  for (final album in [
    ...year.albums,
    for (final month in year.months) ?month.album,
    ...?year.biggestDay?.albums,
  ]) {
    final cover = heardAlbumArt(album);
    if (cover != null && !covers.contains(cover)) covers.add(cover);
  }
  for (final song in year.songs) {
    final cover = heardSongArt(song);
    if (cover != null && !covers.contains(cover)) covers.add(cover);
  }
  return covers;
}
