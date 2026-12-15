import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/system/system_media_session.dart';

/// Keeps the operating system's media controls told what this device
/// plays: the song, its cover, whether it plays, and where it is when that
/// jumps.
class NowPlayingPublisher {
  NowPlayingPublisher(this._ref, this._system, this._showing);

  final Ref _ref;
  final SystemMediaSession _system;

  /// What the system's controls are for now, and how far into its track
  /// it is: this device's own playback, or `null` while they control
  /// nothing here.
  final ({PlaybackState? own, Duration position}) Function() _showing;

  /// What the system was last told, to avoid telling it the same again.
  NowPlayingInfo? _published;

  /// The cover file to show the system for the track [_artworkOf], once
  /// found.
  Uri? _artwork;
  String? _artworkOf;

  /// How wide a cover the system is given.
  static const _artworkSize = 500;

  /// Set when the system asks playback to stop, for example when the
  /// Android notification is dismissed. Until something plays again, the
  /// system is told that nothing is playing, although the queue remains.
  bool stopped = false;

  /// Finds the cover of what is playing, for the system to show, if that
  /// is not done already.
  void _findArtwork(QueueItem current) {
    final trackId = current.track.id;
    if (_artworkOf == trackId) return;
    _artworkOf = trackId;
    _artwork = null;
    final art = current.art;
    if (art == null) return;
    _ref
        .read(artCacheProvider)
        .fileOf(art, _artworkSize)
        .then((file) {
          if (!_ref.mounted || _artworkOf != trackId || file == null) return;
          _artwork = file;
          publish();
        })
        .catchError((Object error) {
          log(
            'Could not find the cover to show',
            name: 'modulo.system',
            error: error,
          );
        });
  }

  /// Tells the system what is playing, if that has changed.
  ///
  /// The position moves all the time and the system tracks it by itself, so
  /// it is only sent along with another change or when it has
  /// [positionJumped] through a seek.
  void publish({bool positionJumped = false}) {
    final (:own, :position) = _showing();
    final current = own?.current;
    if (current != null) _findArtwork(current);
    final info = own == null || current == null || stopped
        ? null
        : NowPlayingInfo(
            id: current.track.id,
            title: current.track.title,
            artist: current.track.artist,
            album: current.albumTitle,
            playing: own.playing,
            hasNext: own.hasNext,
            position: position,
            // The engine learns the length a moment after a track starts;
            // until then, use what the catalog says.
            duration: own.duration > Duration.zero
                ? own.duration
                : current.track.duration,
            artwork: _artwork,
          );

    if (info == null && _published == null) return;
    if (!positionJumped && (info?.sameExceptPosition(_published) ?? false)) {
      return;
    }
    _published = info;
    unawaited(
      _system.publish(info).catchError((Object error, StackTrace stackTrace) {
        log(
          'Could not update the system media controls',
          name: 'modulo.system',
          error: error,
          stackTrace: stackTrace,
        );
      }),
    );
  }
}
