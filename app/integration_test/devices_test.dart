// Two copies of the app, signed in as the same person, hand playback to
// each other and control each other through a real Modulo server, with the
// real audio engine and the real devices channel.
//
// Run two copies at once, one in each role, against a test server whose
// first album (by title) has at least two playable tracks of a minute or
// more, and that already has the test account (see `support/sign_in.dart`):
//
//   first:  plays, is taken over by the second, then controls the second
//           and finally takes playback back;
//   second: carries on from the first, and obeys it.
//
// The role and server come as --dart-define=MODULO_TEST_ROLE=first and
// --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651, or, for a test
// bundle started by hand, as environment variables of the same names. It is
// skipped without them.

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

String _setting(String name, String defined) =>
    defined.isNotEmpty ? defined : Platform.environment[name] ?? '';

final _server = _setting(
  'MODULO_TEST_SERVER',
  const String.fromEnvironment('MODULO_TEST_SERVER'),
);
final _role = _setting(
  'MODULO_TEST_ROLE',
  const String.fromEnvironment('MODULO_TEST_ROLE'),
);

/// What each copy calls itself, and so what the other looks for.
String _nameOf(String role) => 'test $role';

/// Generous: each step waits on the other copy, which may still be
/// starting or signing in.
const _patience = Duration(minutes: 3);

void _say(String what) =>
    // ignore: avoid_print
    print('DEVICES ${_role.toUpperCase()}: $what');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'two copies hand playback to each other and control each other',
    skip: _server.isEmpty || _role.isEmpty,
    timeout: const Timeout(Duration(minutes: 12)),
    (tester) async {
      MediaKit.ensureInitialized();
      SharedPreferences.setMockInitialValues({'server_url': _server});
      final preferences = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
            offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
            coreVersionProvider.overrideWithValue('not loaded'),
            deviceNameProvider.overrideWithValue(_nameOf(_role)),
          ],
          child: const ModuloApp(),
        ),
      );
      await signInThroughTheApp(tester);
      final copy = _Copy(
        tester,
        ProviderScope.containerOf(tester.element(find.byType(ModuloApp))),
      );
      await waitFor(
        tester,
        'the devices channel',
        () => copy.devices.connected,
        timeout: _patience,
      );
      _say('connected as ${copy.devices.self?.name}');
      if (_role == 'first') {
        await copy.first();
      } else {
        await copy.second();
      }
      _say('done');
    },
  );
}

class _Copy {
  _Copy(this.tester, this.container);

  final WidgetTester tester;
  final ProviderContainer container;

  PlaybackState get playback => container.read(playbackProvider);

  PlaybackController get controller =>
      container.read(playbackProvider.notifier);

  DevicesState get devices => container.read(devicesProvider);

  Duration get position =>
      container.read(playbackPositionProvider).value ?? Duration.zero;

  /// The other copy, as the server last told of it.
  RemoteDevice? get other {
    final name = _nameOf(_role == 'first' ? 'second' : 'first');
    return devices.online.where((device) => device.name == name).firstOrNull;
  }

  Duration get otherPosition =>
      other?.positionAt(DateTime.now()) ?? Duration.zero;

  Future<void> until(String what, bool Function() condition) =>
      waitFor(tester, what, condition, timeout: _patience);

  Future<void> settle([int ms = 600]) =>
      tester.pump(Duration(milliseconds: ms));

  /// Shows the devices, unless they show already: beside the page in a
  /// window, and in the full player on a phone.
  Future<void> openDevices() async {
    if (shown(find.byType(DevicesList))) return;
    await tester.tap(find.byTooltip('Account').first);
    await until('the account menu', () => shown(find.text('Devices')));
    await settle(400);
    await tester.tap(find.text('Devices'));
    await until('the devices', () => shown(find.byType(DevicesList)));
    await settle();
  }

  /// Closes what the devices show in: the panel, or the full player.
  Future<void> closeDevices() async {
    final panel = find.byTooltip('Close the panel');
    await tester.tap(
      shown(panel) ? panel.first : find.byTooltip('Close the player').first,
    );
    await until('the devices to close', () => !shown(find.byType(DevicesList)));
    await settle();
  }

  Finder inDevices(Finder finder) =>
      find.descendant(of: find.byType(DevicesList), matching: finder);

  /// In the player at the foot: the desktop's bar or a phone's mini player.
  Finder inPlayer(Finder finder) =>
      find.descendant(of: find.byType(NowPlayingBar), matching: finder).first;

  /// Plays, is taken over, controls the other copy, and takes it back.
  Future<void> first() async {
    await openFirstAlbum(tester);
    final firstTrack = find.byType(ListTile).first;
    await tester.tap(firstTrack);
    await until(
      'playback to start',
      () => playback.playing && position > const Duration(seconds: 1),
    );
    await controller.seek(const Duration(seconds: 20));
    await until('the seek', () => position >= const Duration(seconds: 20));
    final track = playback.current!.track;
    _say('playing "${track.title}" from 0:20; waiting to be taken over');

    // The second copy carries on from here, and this one pauses.
    await until(
      'the second copy to take over',
      () =>
          !playback.playing &&
          (other?.playing ?? false) &&
          other?.state?.current?.track.id == track.id,
    );
    expect(otherPosition, greaterThanOrEqualTo(const Duration(seconds: 20)));
    _say(
      'taken over: paused here at ${position.inSeconds} s; the second copy '
      'plays "${other!.state!.current!.track.title}" at '
      '${otherPosition.inSeconds} s',
    );

    // Control it.
    await openDevices();
    await saveScreenshot(tester, 'first-devices');
    await tester.tap(inDevices(find.text(other!.name)));
    await until(
      'to control the second copy',
      () => playback.remote?.name == other?.name,
    );
    await settle();
    // The list is still there, and says so too.
    expect(shown(find.byType(DevicesList)), isTrue);
    expect(find.text('Playing on ${other!.name}'), findsWidgets);
    await saveScreenshot(tester, 'first-controlling');
    await closeDevices();
    _say('controlling it; the player shows "${playback.current?.track.title}"');

    await tester.tap(inPlayer(find.byTooltip('Pause')));
    await until('it to pause', () => other?.state?.playing == false);
    _say('paused it from here');
    await settle();
    await tester.tap(inPlayer(find.byTooltip('Play')));
    await until('it to play on', () => other?.state?.playing ?? false);
    _say('played it on from here');

    // With the devices showing, the player beside them is still the
    // other copy's.
    await openDevices();
    await saveScreenshot(tester, 'first-devices-controlling');
    await tester.tap(find.byTooltip('Next').hitTestable().first);
    await until(
      'it to go on to the next track',
      () => other?.state?.index == 1,
    );
    await closeDevices();
    _say('skipped it to "${other!.state!.current!.track.title}"');

    await controller.seek(const Duration(seconds: 30));
    await until(
      'it to seek',
      () =>
          otherPosition >= const Duration(seconds: 29) &&
          otherPosition < const Duration(seconds: 45) &&
          other?.state?.index == 1,
    );
    _say('sought it to ${otherPosition.inSeconds} s');

    container.read(volumeProvider.notifier).set(0.5);
    await until('its volume to change', () => other?.state?.volume == 0.5);
    _say('set its volume to half');

    // An album's track played here plays there.
    await tester.tap(firstTrack);
    await until(
      'it to play the first track',
      () =>
          other?.state?.index == 0 &&
          other?.state?.current?.track.id == track.id &&
          (other?.playing ?? false),
    );
    expect(controller.localState.playing, isFalse);
    _say('played "${track.title}" on it by tapping the track here');

    // And back to this copy, with a tap on it.
    await openDevices();
    await tester.tap(inDevices(find.text('This device')));
    await until(
      'playback to come back here',
      () =>
          playback.remote == null &&
          playback.playing &&
          playback.current?.track.id == track.id &&
          position > Duration.zero,
    );
    // Paused, or gone: the second copy's test ends once it is paused.
    await until('the second copy to pause', () => !(other?.playing ?? false));
    _say('took it back: playing here at ${position.inSeconds} s');
    await tester.pump(const Duration(seconds: 3));
    await controller.stop();
  }

  /// Carries on from the first copy, then does as it says.
  Future<void> second() async {
    await until(
      'the first copy to play from 0:20',
      () =>
          (other?.playing ?? false) &&
          otherPosition >= const Duration(seconds: 20),
    );
    final track = other!.state!.current!.track;
    final from = otherPosition;
    _say('the first copy plays "${track.title}" at ${from.inSeconds} s');
    await saveScreenshot(tester, 'second-idle');

    await openDevices();
    await saveScreenshot(tester, 'second-devices');
    // Online devices come first, the first copy alone among them.
    await tester.tap(
      inDevices(find.byTooltip('Play "${track.title}" here')).first,
    );
    await until(
      'playback to carry on here',
      () =>
          playback.playing &&
          playback.current?.track.id == track.id &&
          position >= const Duration(seconds: 20),
    );
    expect(position, lessThan(from + const Duration(seconds: 15)));
    _say('carrying on here at ${position.inSeconds} s');

    await until('to be paused', () => !playback.playing);
    _say('paused by the first copy');
    await until('to play on', () => playback.playing);
    _say('played on by the first copy');
    await until('to go on to the next track', () => playback.index == 1);
    _say('skipped to "${playback.current!.track.title}"');
    await until(
      'to be sought',
      () =>
          position >= const Duration(seconds: 29) &&
          position < const Duration(seconds: 45),
    );
    _say('sought to ${position.inSeconds} s');
    await until(
      'the volume to change',
      () => container.read(volumeProvider) == 0.5,
    );
    _say('volume set to half');
    await until(
      'to play the first track',
      () => playback.index == 0 && playback.playing,
    );
    _say('playing "${playback.current!.track.title}" as asked');
    await until('to be paused as playback moves back', () => !playback.playing);
    _say('paused: playback went back to the first copy');
    // Long enough for the first copy to hear so.
    await tester.pump(const Duration(seconds: 3));
  }
}
