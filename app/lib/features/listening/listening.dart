import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// What the Listening page looks back over: always a stretch ending today,
/// never a calendar year, which is the year's summary's to tell.
enum ListeningWindow {
  fourWeeks('4w', '4 weeks'),
  sixMonths('6m', '6 months');

  const ListeningWindow(this.wire, this.label);

  /// As the server is asked for it.
  final String wire;
  final String label;
}

/// The window chosen on the Listening page: the last four weeks until
/// someone chooses otherwise, and again for whoever signs in next.
class ListeningWindowChoice extends Notifier<ListeningWindow> {
  @override
  ListeningWindow build() {
    ref.watch(sessionProvider.select((session) => session.value?.identity));
    return ListeningWindow.fourWeeks;
  }

  // ignore: use_setters_to_change_properties
  void choose(ListeningWindow window) => state = window;
}

final listeningWindowProvider =
    NotifierProvider<ListeningWindowChoice, ListeningWindow>(
      ListeningWindowChoice.new,
    );

/// What the signed-in person listened to over a window, by their own days
/// as this device's clock has them. Asked again once more plays have
/// reached the server.
final listeningProvider = FutureProvider.autoDispose
    .family<Listening, ListeningWindow>((ref, window) {
      ref.watch(playsHeardProvider);
      return ref
          .watch(serverApiProvider)
          .listening(
            window.wire,
            utcOffset: ref.read(clockProvider)().timeZoneOffset,
          );
    });

/// One bar of that window, by its first day as `YYYY-MM-DD` and how many
/// days it is of: what was listened to in it.
typedef ListeningStretch = ({String from, int days});

final listeningSpanProvider = FutureProvider.autoDispose
    .family<ListeningSpan?, ListeningStretch>((ref, stretch) {
      ref.watch(playsHeardProvider);
      return ref
          .watch(serverApiProvider)
          .listeningSpan(
            stretch.from,
            days: stretch.days,
            utcOffset: ref.read(clockProvider)().timeZoneOffset,
          );
    });

/// The songs played most lately, newest first. Empty where the server
/// cannot be asked.
final recentPlaysProvider = FutureProvider.autoDispose<List<RecentPlay>>((ref) {
  if (!ref.watch(listeningAvailableProvider)) return const [];
  ref.watch(playsHeardProvider);
  return ref.watch(serverApiProvider).recentPlays(limit: 6);
});

/// A day the server gave, as it is asked for again: `YYYY-MM-DD`.
String wireDay(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}-'
    '${day.month.toString().padLeft(2, '0')}-'
    '${day.day.toString().padLeft(2, '0')}';
