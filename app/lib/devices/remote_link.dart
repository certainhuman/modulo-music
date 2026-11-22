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

  /// Says that a device being controlled is out of touch, and so was not
  /// asked.
  void Function(RemoteDevice device)? outOfTouch;

  /// Asks [device] to do [action]. Returns whether it was asked: one out of
  /// touch is not, and the person is told. Nothing is ever done here in its
  /// place.
  bool command(
    RemoteDevice device,
    String action, [
    Json arguments = const {},
  ]) {
    final send = this.send;
    if (!device.online || send == null) {
      outOfTouch?.call(device);
      return false;
    }
    send(device, action, arguments);
    return true;
  }
}

final remoteLinkProvider = Provider<RemoteLink>((ref) => RemoteLink());
