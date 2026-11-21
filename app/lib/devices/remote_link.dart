import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/devices/device_models.dart';
import 'package:modulo/server/models.dart';

/// How playback reaches the device the app controls: the devices channel
/// fills it in while it runs.
///
/// Kept apart from the channel itself, which listens to playback: playback
/// asking the channel directly would make each depend on the other.
class RemoteLink {
  /// Asks a device to do something; `null` while there is no channel.
  void Function(RemoteDevice device, String action, Json arguments)? send;

  void command(
    RemoteDevice device,
    String action, [
    Json arguments = const {},
  ]) => send?.call(device, action, arguments);
}

final remoteLinkProvider = Provider<RemoteLink>((ref) => RemoteLink());
