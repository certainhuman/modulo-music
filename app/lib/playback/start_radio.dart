import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/radio.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/widgets/actions_menu.dart';

/// Starts a radio station built around [seed], named [title], playing
/// [first] first if given; says why in a message if none can start.
Future<void> startRadioAndSay(
  BuildContext context,
  WidgetRef ref,
  RadioSeed seed, {
  required String title,
  QueueItem? first,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await ref
        .read(playbackProvider.notifier)
        .startRadio(seed, title: title, first: first);
  } on ServerException catch (error) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(error.message)));
  }
}

/// "Start radio", as a menu entry: only while the server can be reached,
/// which finds the songs.
MenuAction radioMenuItem(
  BuildContext context,
  WidgetRef ref,
  RadioSeed seed, {
  required String title,
  QueueItem? first,
}) => MenuAction(
  'Start radio',
  () => unawaited(
    startRadioAndSay(context, ref, seed, title: title, first: first),
  ),
  icon: Icons.sensors,
  enabled: ref.read(onlineProvider),
);

/// What a station is called where it is shown: built around something, or
/// started by itself once the queue was done.
String stationName(RadioStation station) =>
    station.autoplay ? 'Songs like what you played' : station.title;
