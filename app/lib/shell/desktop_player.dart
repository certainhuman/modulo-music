import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/playback/volume.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/shell/cover_flight.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/levels_backdrop.dart';
import 'package:modulo/shell/lyrics_view.dart';
import 'package:modulo/shell/now_playing_bar.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/player_showing.dart';
import 'package:modulo/shell/player_stage.dart';
import 'package:modulo/shell/seek_bar.dart';
import 'package:modulo/shell/transport_controls.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/party_list.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/art_image.dart';
import 'package:modulo/widgets/linked_text.dart';
import 'package:modulo/widgets/play_button.dart';

/// The full player in a wide window.
///
/// It is a stage over the player bar: the window above the bar becomes the
/// player, over the cover blurred, and the bar stays where it is, every
/// control in its place ([NowPlayingBar.onStage]). On the stage are the
/// cover with the track's names under it, the lyrics beside it, and at the
/// right a panel with what is up next, or the devices or the listen party
/// while they are asked for. The bar's own buttons turn the lyrics and the
/// panel on and off, as L, Q and D do; the cover and the lyrics have the
/// room of whichever is off.
///
/// One step on is the theater, from the bar's first button or F: the bar
/// and the panel go, and the cover and the lyrics grow to fill the window,
/// over bars that move with the music. At rest there is nothing else but a
/// line along the foot for how far the song is, and what plays next. One
/// line of controls comes with the pointer and goes three seconds after it
/// rests, and the pointer with it. Esc, or F again, is back on the stage.
///
/// Where the window can, F11 has the theater over the whole screen, and
/// F11 or Esc brings the window back with the theater still in it. Out of
/// the theater, or of the player, the window is back too.
///
/// It comes in over what it opens over: the cover blurred behind it first,
/// its cover out of the one pressed, or the player bar's ([CoverFlight]),
/// and the rest rising into place once that has begun. The bar's controls
/// are there from the first, over the ones they match. Going, the same the
/// other way. [coming] is how far in it is, where anything moves.
class DesktopPlayer extends ConsumerStatefulWidget {
  const DesktopPlayer({
    super.key,
    required this.current,
    required this.onClose,
    this.coming,
  });

  final QueueItem current;
  final VoidCallback onClose;
  final Animation<double>? coming;

  /// How long the controls of the theater stay once the pointer rests.
  static const restAfter = Duration(seconds: 3);

  /// How far an arrow key moves the song, and the volume.
  static const seekStep = Duration(seconds: 5);
  static const volumeStep = 0.05;

  @override
  ConsumerState<DesktopPlayer> createState() => DesktopPlayerState();
}

/// The blurred cover behind the player comes in over the first half of its
/// way in, and goes over the last half of its way out.
const _backdropShown = Interval(0, 0.5, curve: Curves.easeOut);

/// The lyrics, and the panel, show over the last part of their way in, once
/// the cover has made room for them.
const _beside = Interval(0.4, 1, curve: Curves.easeOut);

/// Between the stage and the theater the lyrics go over the first part of
/// the way, and come back, set for where they are going, over the last.
const _wordsGo = Interval(0, 0.35, curve: Curves.easeOut);
const _wordsCome = Interval(0.65, 1, curve: Curves.easeIn);

class DesktopPlayerState extends ConsumerState<DesktopPlayer>
    with TickerProviderStateMixin {
  /// How far it is from the stage, at 0, to the theater, at 1; how far in
  /// the lyrics are, and the panel; and how far in the theater's controls.
  late final _theater = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  late final _lyrics = AnimationController(vsync: this, duration: Motion.slide);
  late final _side = AnimationController(vsync: this, duration: Motion.slide);
  late final _awake = AnimationController(
    vsync: this,
    duration: Motion.page,
    value: 1,
  );

  bool _inTheater = false;

  /// What the panel held last, which it holds on its way out.
  StageSide _sideShown = StageSide.queue;

  /// Why what is playing has no lyrics to show, in a few words, which the
  /// lyrics' button says; `null` while it has, or may have. Of a song not
  /// yet known, what the last one known was.
  static String? _lastLyricsNote;
  late String? _lyricsNote = _lastLyricsNote;

  bool get _hasLyrics => _lyricsNote == null;

  /// Whether the pointer is on the theater's controls, or the keyboard's
  /// focus in them: they stay while it is.
  bool _onControls = false;
  bool _inControls = false;
  Timer? _rest;

  /// Whether the theater's controls are wanted: the pointer has moved
  /// lately, or is on them.
  bool _controlsWanted = true;

  /// Set once it has been laid out a first time: until then, where things
  /// are is where they start, not somewhere to move to.
  bool _placed = false;

  late final WindowButtonsAway _windowButtons;

  /// The window, where it can be made to cover the whole screen: `null` on
  /// other systems, and with a runner built before it could.
  WindowStateNotifier? _window;

  /// How far in the player's page is, where there is a [_window]: on its
  /// way out, the window is brought back before the player has gone.
  Animation<double>? _page;

  @override
  void initState() {
    super.initState();
    _windowButtons = ref.read(windowButtonsAwayProvider.notifier);
    if (ref.read(windowChromeProvider)?.canFullscreen ?? false) {
      _window = ref.read(windowStateProvider.notifier);
    }
    _ease();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final page = _window == null ? null : ModalRoute.of(context)?.animation;
    if (!identical(page, _page)) {
      _page?.removeStatusListener(_pageTurned);
      _page = page?..addStatusListener(_pageTurned);
    }
    // The window's width decides what there is room for.
    _aim(jump: !_placed);
    _placed = true;
  }

  @override
  void didUpdateWidget(DesktopPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.coming, widget.coming)) _ease();
    if (oldWidget.current.track.id != widget.current.track.id) _aim();
  }

  @override
  void dispose() {
    _rest?.cancel();
    _page?.removeStatusListener(_pageTurned);
    _theater.dispose();
    _lyrics.dispose();
    _side.dispose();
    _awake.dispose();
    // Once the frame is drawn: providers are not to change as it is built.
    // The window is brought back here where the player went some other way
    // than by its page, as with nothing left to play.
    final buttons = _windowButtons;
    final window = _window;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      buttons.set(false);
      window?.setFullscreen(false);
    });
    super.dispose();
  }

  void _pageTurned(AnimationStatus status) {
    if (status == AnimationStatus.reverse) _window?.setFullscreen(false);
  }

  /// How far the cover has come, and the rest, as [DesktopPlayer.coming]
  /// is.
  Animation<double>? _flown;
  Animation<double>? _risen;
  Animation<double>? _behind;

  void _ease() {
    final coming = widget.coming;
    _flown = coming?.drive(CurveTween(curve: Curves.easeInOutCubic));
    _risen = coming?.drive(
      CurveTween(curve: const Interval(0.35, 1, curve: Curves.easeOut)),
    );
    _behind = coming?.drive(CurveTween(curve: _backdropShown));
  }

  // ---- What shows -------------------------------------------------------

  /// Why what is playing has no lyrics to show, as far as is known: see
  /// [_lyricsNote].
  String? _lyricsNoteNow() {
    final current = widget.current;
    // Not added yet, so there is nothing to look them up by.
    if (current.isUpcoming) return _lyricsNote;
    return switch (ref.read(lyricsProvider(current.track.id))) {
      AsyncData(:final value) => _lastLyricsNote = switch (value) {
        null => 'No lyrics for this song',
        _ when _hasWords(value) => null,
        _ => 'Instrumental',
      },
      // With the server there, what went wrong is said in their place,
      // to try again.
      AsyncError() =>
        ref.read(onlineProvider) ? null : 'Lyrics need the server',
      _ => _lyricsNote,
    };
  }

  static bool _hasWords(Lyrics lyrics) =>
      (lyrics.lines?.isNotEmpty ?? false) ||
      (lyrics.plain?.trim().isNotEmpty ?? false);

  StageSide? get _sideWanted => stageSide(
    ref.read(playerShowingProvider),
    ref.read(stageColumnsProvider),
    theater: _inTheater,
  );

  /// Whether the window is too narrow for the lyrics and the panel both:
  /// the panel, asked for, has the lyrics' room.
  bool get _narrow => MediaQuery.sizeOf(context).width < DesktopPanels.from;

  /// Moves everything towards where it now belongs; at once with [jump],
  /// or where as little as can be is to move.
  void _aim({bool jump = false}) {
    if (!mounted) return;
    final note = _lyricsNoteNow();
    final side = _sideWanted;
    final lyrics =
        note == null &&
        ref.read(stageColumnsProvider).lyrics &&
        !(_narrow && side != null);
    if (note != _lyricsNote || (side != null && side != _sideShown)) {
      setState(() {
        _lyricsNote = note;
        if (side != null) _sideShown = side;
      });
    }
    final still = jump || Motion.reduced(context);
    void go(AnimationController controller, bool on) {
      final to = on ? 1.0 : 0.0;
      if (still) {
        controller.value = to;
      } else if (controller.value != to || controller.isAnimating) {
        unawaited(controller.animateTo(to));
      }
    }

    go(_lyrics, lyrics);
    go(_side, side != null);
    go(_theater, _inTheater);
  }

  // ---- The theater ------------------------------------------------------

  /// Goes on to the theater, or back to the stage.
  void toggleTheater() => _setTheater(!_inTheater);

  void _setTheater(bool theater) {
    if (theater == _inTheater) return;
    setState(() => _inTheater = theater);
    if (theater) {
      // Nothing beside the cover but the lyrics, until it is asked for.
      final showing = ref.read(playerShowingProvider.notifier);
      if (_sideWanted != null) showing.show(PlayerShowing.cover);
      _stir();
    } else {
      _rest?.cancel();
      _show(true);
      // Only the theater is over the whole screen.
      _window?.setFullscreen(false);
    }
    _aim();
  }

  /// Whether the window covers the whole screen.
  bool get _wholeScreen =>
      _window != null && ref.read(windowStateProvider).fullscreen;

  /// F11: the theater over the whole screen, from wherever the player is,
  /// and back into its window. Left to the app where the window cannot.
  KeyEventResult _toggleWholeScreen({required bool repeated}) {
    final window = _window;
    if (window == null) return KeyEventResult.ignored;
    if (repeated) return KeyEventResult.handled;
    if (_wholeScreen) {
      window.setFullscreen(false);
    } else {
      _setTheater(true);
      window.setFullscreen(true);
    }
    return KeyEventResult.handled;
  }

  /// The pointer moved, or something was pressed: the theater's controls
  /// come, and go again [DesktopPlayer.restAfter] after.
  void _stir() {
    if (!_inTheater) return;
    _show(true);
    _rest?.cancel();
    _rest = Timer(DesktopPlayer.restAfter, () {
      if (!mounted || !_inTheater) return;
      if (_onControls || _inControls) return;
      _show(false);
    });
  }

  /// Whether the theater is at rest: its controls gone, and the pointer
  /// and the window's own buttons with them.
  bool get _asleep => _inTheater && !_controlsWanted;

  void _show(bool awake) {
    final to = awake ? 1.0 : 0.0;
    if (Motion.reduced(context)) {
      _awake.value = to;
    } else if (_awake.value != to || _awake.isAnimating) {
      unawaited(_awake.animateTo(to));
    }
    _windowButtons.set(_inTheater && !awake);
    // For the pointer, which goes with them.
    if (awake != _controlsWanted) setState(() => _controlsWanted = awake);
  }

  // ---- Keys -------------------------------------------------------------

  /// What a key pressed in the player does here, if anything: F to the
  /// theater and back, L for the lyrics, Q for what is up next and D for
  /// the devices; F11 for the theater over the whole screen, and back; Esc
  /// out of the whole screen, then out of the theater; and, with the
  /// keyboard's focus on nothing of the player's ([onPlayer]), the arrows
  /// along the song and for how loud it is. Not with the cursor in a text
  /// field, but for F11, which is no letter, nor with a modifier held:
  /// those are the app's. Any key brings the theater's controls back, for
  /// where the keyboard's focus goes to be seen.
  KeyEventResult handleKey(KeyEvent event, {required bool onPlayer}) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    _stir();
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final repeated = event is KeyRepeatEvent;
    if (key == LogicalKeyboardKey.f11) {
      return _toggleWholeScreen(repeated: repeated);
    }
    final typing =
        primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() !=
        null;
    if (typing) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.escape) {
      if (!_inTheater || repeated) return KeyEventResult.ignored;
      // A step at a time: the window back first, the theater still in it.
      if (_wholeScreen) {
        _window?.setFullscreen(false);
      } else {
        _setTheater(false);
      }
      return KeyEventResult.handled;
    }
    if (onPlayer) {
      final along = switch (key) {
        LogicalKeyboardKey.arrowLeft => -1,
        LogicalKeyboardKey.arrowRight => 1,
        _ => 0,
      };
      if (along != 0) {
        _seekBy(DesktopPlayer.seekStep * along);
        return KeyEventResult.handled;
      }
      final louder = switch (key) {
        LogicalKeyboardKey.arrowDown => -1,
        LogicalKeyboardKey.arrowUp => 1,
        _ => 0,
      };
      if (louder != 0) {
        final volume = ref.read(volumeProvider);
        ref
            .read(volumeProvider.notifier)
            .set((volume + louder * DesktopPlayer.volumeStep).clamp(0.0, 1.0));
        _stir();
        return KeyEventResult.handled;
      }
    }
    if (repeated) return KeyEventResult.ignored;
    switch (key) {
      case LogicalKeyboardKey.keyF:
        toggleTheater();
      case LogicalKeyboardKey.keyL:
        if (!_hasLyrics) return KeyEventResult.ignored;
        final columns = ref.read(stageColumnsProvider);
        ref.read(stageColumnsProvider.notifier).showLyrics(!columns.lyrics);
      case LogicalKeyboardKey.keyQ:
        toggleStageQueue(ref, theater: _inTheater);
      case LogicalKeyboardKey.keyD:
        ref.read(playerShowingProvider.notifier).toggle(PlayerShowing.devices);
      default:
        return KeyEventResult.ignored;
    }
    _stir();
    return KeyEventResult.handled;
  }

  void _seekBy(Duration by) {
    final playback = ref.read(playbackProvider);
    final length = playback.duration > Duration.zero
        ? playback.duration
        : widget.current.track.duration ?? Duration.zero;
    if (length <= Duration.zero) return;
    final at = ref.read(playbackPositionProvider).value ?? Duration.zero;
    final to = at + by;
    unawaited(
      ref
          .read(playbackProvider.notifier)
          .seek(
            to < Duration.zero
                ? Duration.zero
                : to > length
                ? length
                : to,
          ),
    );
    _stir();
  }

  // ---- Drawing ----------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    // What changes what shows moves it there.
    ref.listen(playerShowingProvider, (_, _) => _aim());
    ref.listen(stageColumnsProvider, (_, _) => _aim());
    ref.listen(onlineProvider, (_, _) => _aim());
    if (!current.isUpcoming) {
      ref.listen(lyricsProvider(current.track.id), (_, _) => _aim());
    }
    final failed = ref.watch(
      playbackProvider.select((state) => state.error != null),
    );
    final cornerRoom = ref.watch(playerCornerRoomProvider);
    final risen = _risen;
    final flown = _flown;
    final behind = _behind;
    final scaler = MediaQuery.textScalerOf(context);

    // Built once here, and only placed as things move.
    const lyrics = _Lyrics();
    final accent = ArtColorsScope.of(context)?.accent ?? colors.accent;

    Widget rises(Widget child) => risen == null
        ? child
        : AnimatedBuilder(
            animation: risen,
            builder: (context, child) => Opacity(
              opacity: risen.value,
              child: Transform.translate(
                offset: Offset(0, Space.lg * (1 - risen.value)),
                child: child,
              ),
            ),
            child: child,
          );
    Widget fades(Widget child) =>
        risen == null ? child : FadeTransition(opacity: risen, child: child);

    return PlayerStage(
      theater: _inTheater,
      onTheater: toggleTheater,
      onClose: widget.onClose,
      lyricsNote: _lyricsNote,
      child: MouseRegion(
        // Gone with the theater's controls, and back as it moves.
        cursor: _asleep ? SystemMouseCursors.none : MouseCursor.defer,
        onHover: (_) => _stir(),
        child: Listener(
          onPointerDown: (_) => _stir(),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest;
              final type = _Type.of(
                theme,
                scaler,
                size,
                failed: failed,
                corner: cornerRoom,
              );
              final art = _Cover(
                current: current,
                flown: flown,
                size: _Places.largestCoverIn(size, type),
              );
              return AnimatedBuilder(
                animation: Listenable.merge([_theater, _lyrics, _side, _awake]),
                builder: (context, _) {
                  final theater = Curves.easeInOutCubic.transform(
                    _theater.value,
                  );
                  final withLyrics = Curves.easeInOutCubic.transform(
                    _lyrics.value,
                  );
                  final withSide = Curves.easeInOutCubic.transform(_side.value);
                  final awake = _awake.value;
                  final places = _Places.between(
                    size,
                    type,
                    theater: theater,
                    lyrics: withLyrics,
                    side: withSide,
                  );
                  // The lyrics do not grow line by line, which would set
                  // every line again each frame: they go, are set as they
                  // are where they are going, and come back.
                  final words = theater == 0 || theater == 1
                      ? places
                      : _Places.between(
                          size,
                          type,
                          theater: theater < 0.5 ? 0 : 1,
                          lyrics: withLyrics,
                          side: withSide,
                        );
                  final wordsShown = theater < 0.5
                      ? 1 - _wordsGo.transform(theater)
                      : _wordsCome.transform(theater);
                  // On the stage it is always there; in the theater, with
                  // the controls.
                  final close = ui.lerpDouble(1, awake, theater)!;
                  return Stack(
                    children: [
                      // Over what it opens over first, so that the two are
                      // never seen through each other for long.
                      Positioned.fill(
                        child: _Backdrop(
                          current: current,
                          shown: behind,
                          dark: ui.lerpDouble(0x8C, 0xB3, theater)! / 0xFF,
                        ),
                      ),
                      if (theater > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: size.height * 0.26,
                          child: fades(
                            Opacity(
                              opacity: theater,
                              child: LevelsBackdrop(
                                color: accent.withValues(alpha: 0.12),
                                bar: 14,
                                space: 6,
                                reach: 1,
                              ),
                            ),
                          ),
                        ),
                      // Where the window is taken hold of, with the way
                      // back at its start.
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: _Places.strip + Space.sm,
                        child: rises(
                          WindowDragArea(
                            child: Align(
                              alignment: AlignmentDirectional.topStart,
                              child: Padding(
                                padding: const EdgeInsetsDirectional.only(
                                  start: Space.sm,
                                  top: Space.sm,
                                ),
                                // In line with the window's own buttons,
                                // at the other end of the row.
                                child: SizedBox(
                                  height: _Places.strip,
                                  child: Center(
                                    widthFactor: 1,
                                    child: Opacity(
                                      opacity: close,
                                      alwaysIncludeSemantics: true,
                                      child: _CloseButton(
                                        onPressed: widget.onClose,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (withLyrics > 0)
                        Positioned.fromRect(
                          rect: words.lyrics,
                          child: rises(
                            Opacity(
                              opacity:
                                  _beside.transform(_lyrics.value) * wordsShown,
                              child: MediaQuery(
                                data: MediaQuery.of(context).copyWith(
                                  textScaler: TextScaler.linear(
                                    scaler.scale(words.scale),
                                  ),
                                ),
                                child: lyrics,
                              ),
                            ),
                          ),
                        ),
                      if (withSide > 0)
                        Positioned.fromRect(
                          rect: places.panel,
                          child: rises(
                            Opacity(
                              opacity: _beside.transform(_side.value),
                              child: _SidePanel(
                                side: _sideShown,
                                endRoom: cornerRoom * (1 - theater),
                              ),
                            ),
                          ),
                        ),
                      Positioned.fromRect(
                        rect: places.names,
                        child: rises(
                          _Names(
                            current: current,
                            title: TextStyle.lerp(
                              type.stageTitle,
                              type.theaterTitle,
                              theater,
                            )!,
                            credits: TextStyle.lerp(
                              type.stageCredits,
                              type.theaterCredits,
                              theater,
                            )!,
                            centered: theater * (1 - withLyrics),
                            buttons: 1 - theater,
                            compact: places.cover.width < 400,
                          ),
                        ),
                      ),
                      if (theater < 1)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: IgnorePointer(
                            ignoring: _inTheater,
                            child: ExcludeFocus(
                              excluding: _inTheater,
                              child: ExcludeSemantics(
                                excluding: _inTheater,
                                child: Opacity(
                                  opacity: 1 - theater,
                                  child: NowPlayingBar.onStage(arriving: risen),
                                ),
                              ),
                            ),
                          ),
                        ),
                      // Last, over the rest, as it flies over them on the
                      // way in and out.
                      Positioned.fromRect(rect: places.cover, child: art),
                      if (theater > 0)
                        Positioned.fill(
                          child: IgnorePointer(
                            ignoring: !_inTheater,
                            child: ExcludeFocus(
                              excluding: !_inTheater,
                              child: ExcludeSemantics(
                                excluding: !_inTheater,
                                child: fades(
                                  Opacity(
                                    opacity: theater,
                                    alwaysIncludeSemantics: true,
                                    child: _TheaterFoot(
                                      current: current,
                                      awake: awake,
                                      edge: _Places.edge(size),
                                      onEnter: (on) {
                                        _onControls = on;
                                        _stir();
                                      },
                                      onFocus: (inside) {
                                        _inControls = inside;
                                        _stir();
                                      },
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The type the names are set in, on the stage and in the theater, and how
/// high that makes them.
class _Type {
  const _Type({
    required this.stageTitle,
    required this.stageCredits,
    required this.theaterTitle,
    required this.theaterCredits,
    required this.stageNames,
    required this.theaterNames,
    required this.theaterUnder,
    required this.corner,
  });

  factory _Type.of(
    ThemeData theme,
    TextScaler scaler,
    Size size, {
    required bool failed,
    required double corner,
  }) {
    final text = theme.textTheme;
    final roomy = size.width >= 1400 && size.height >= 800;
    // Under a cover as large as it gets, in a window that fills a large
    // screen.
    final grand = size.width >= 2200 && size.height >= 1300;
    final stageTitle =
        (grand
                ? text.displaySmall
                : roomy
                ? text.headlineLarge
                : text.headlineSmall)!
            .copyWith(fontWeight: FontWeight.w800);
    final stageCredits = (grand ? text.titleLarge : text.bodyLarge)!;
    final large = size.width >= 1500 && size.height >= 800;
    final theaterTitle = (large ? text.displaySmall : text.headlineMedium)!
        .copyWith(fontWeight: FontWeight.w800);
    final theaterCredits = (large ? text.titleLarge : text.titleMedium)!;
    double line(TextStyle style) =>
        scaler.scale(style.fontSize ?? 14) * (style.height ?? 1.2);
    // Why it could not be played, under them, where that is so.
    final why = failed ? Space.sm + 2 * line(text.bodySmall!) : 0.0;
    double names(TextStyle title, TextStyle credits) =>
        (line(title) + Space.xs + line(credits) + why + 2).ceilToDouble();
    return _Type(
      stageTitle: stageTitle,
      stageCredits: stageCredits,
      theaterTitle: theaterTitle,
      theaterCredits: theaterCredits,
      // Beside the buttons, which are as high as a pointer needs.
      stageNames: math.max(
        names(stageTitle, stageCredits),
        kMinInteractiveDimension,
      ),
      theaterNames: names(theaterTitle, theaterCredits),
      theaterUnder: large ? Space.xl : Space.lg,
      corner: corner,
    );
  }

  final TextStyle stageTitle;
  final TextStyle stageCredits;
  final TextStyle theaterTitle;
  final TextStyle theaterCredits;

  /// How high the names are, and in the theater how far under the cover.
  final double stageNames;
  final double theaterNames;
  final double theaterUnder;

  /// What the window's own buttons take of the top right corner.
  final double corner;
}

/// Where everything is: the cover, the names under it, the lyrics, the
/// panel, and how large the lyrics are set.
///
/// On the stage and in the theater, with the lyrics or without and with
/// the panel or without, each has its place ([_Places.at]); between any of
/// those it is that far between ([_Places.between]), so one becomes another
/// in a single movement. The lyrics and the panel keep the place they have
/// when they are there while they come and go: the lyrics show as the cover
/// makes room, and the panel comes in from the window's edge.
class _Places {
  const _Places({
    required this.cover,
    required this.names,
    required this.lyrics,
    required this.panel,
    required this.scale,
  });

  final Rect cover;
  final Rect names;
  final Rect lyrics;
  final Rect panel;
  final double scale;

  /// The row along the stage's top with the way back in it.
  static const strip = 48.0;

  /// The largest the cover is drawn, however large the window: about as
  /// sharp as the largest picture there is of it.
  static const largestCover = 840.0;

  /// How far the theater keeps from the window's sides.
  static double edge(Size size) => (size.width * 0.045).clamp(40.0, 140.0);

  /// The largest the cover is drawn in a window of [size], on the stage or
  /// in the theater.
  static double largestCoverIn(Size size, _Type type) {
    var largest = 0.0;
    for (final theater in const [false, true]) {
      for (final lyrics in const [false, true]) {
        for (final side in const [false, true]) {
          largest = math.max(
            largest,
            _Places.at(
              size,
              type,
              theater: theater,
              lyrics: lyrics,
              side: side,
            ).cover.width,
          );
        }
      }
    }
    return largest;
  }

  static const _theaterTop = 56.0;
  static const _theaterFoot = 104.0;

  /// On the stage or in the [theater], with the [lyrics] or without, and
  /// with the panel at the [side] or without.
  factory _Places.at(
    Size size,
    _Type type, {
    required bool theater,
    required bool lyrics,
    required bool side,
  }) => theater
      ? _Places._theater(size, type, lyrics: lyrics, side: side)
      : _Places._stage(size, type, lyrics: lyrics, side: side);

  factory _Places._stage(
    Size size,
    _Type type, {
    required bool lyrics,
    required bool side,
  }) {
    final narrow = size.width < DesktopPanels.from;
    // As wide as the app's own panel at the right, and a little wider in
    // a large window.
    final panelWidth = narrow
        ? (size.width * 0.38).clamp(300.0, 340.0)
        : (size.width * 0.15).clamp(340.0, 440.0);
    final foot = size.height - NowPlayingBar.height;
    final panel = Rect.fromLTRB(
      size.width - Space.sm - panelWidth,
      Space.sm,
      size.width - Space.sm,
      math.max(Space.sm, foot),
    );
    final main = Rect.fromLTRB(
      Space.sm,
      Space.sm,
      side ? panel.left - Space.sm : size.width - Space.sm,
      math.max(Space.sm, foot),
    );
    const pad = Space.xxl;
    final widest = math.max(0.0, main.width - 2 * pad);
    final room = main.height - strip - Space.xl;
    final names = type.stageNames;
    final tallest = room - Space.lg - names;
    final cover = math.max(
      math.min(120.0, widest),
      math.min(
        math.min(tallest, largestCover),
        lyrics ? (main.width * 0.42).clamp(200.0, largestCover) : widest,
      ),
    );
    final gap = (main.width * 0.035).clamp(32.0, 96.0);
    // Larger in a large window, to be read from as far.
    final scale = (size.height / 1080).clamp(1.0, 1.4);
    final words = math.max(0.0, math.min(780.0 * scale, widest - cover - gap));
    final group = lyrics ? cover + gap + words : cover;
    final left = main.left + pad + (widest - group) / 2;
    final top =
        main.top + strip + math.max(0.0, (room - cover - Space.lg - names) / 2);
    final wordsLeft = left + cover + gap;
    // Under the window's own buttons, where the lyrics reach them: with
    // the panel there, they are over its heading.
    final under =
        !side && type.corner > 0 && wordsLeft + words > size.width - type.corner
        ? strip
        : 0.0;
    return _Places(
      cover: Rect.fromLTWH(left, top, cover, cover),
      names: Rect.fromLTWH(left, top + cover + Space.lg, cover, names),
      lyrics: Rect.fromLTRB(
        wordsLeft,
        main.top + under,
        wordsLeft + words,
        main.bottom,
      ),
      panel: panel,
      scale: scale,
    );
  }

  factory _Places._theater(
    Size size,
    _Type type, {
    required bool lyrics,
    required bool side,
  }) {
    final edge = _Places.edge(size);
    final room = math.max(0.0, size.height - _theaterTop - _theaterFoot);
    const panelWidth = 360.0;
    final panel = Rect.fromLTWH(
      size.width - edge - panelWidth,
      _theaterTop,
      panelWidth,
      room,
    );
    final right = side ? panel.left - Space.xl : size.width - edge;
    final width = math.max(0.0, right - edge);
    final names = type.theaterNames;
    final tallest = room - type.theaterUnder - names;
    final cover = math.max(
      math.min(120.0, width),
      math.min(
        math.min(tallest, largestCover),
        lyrics
            ? (size.width * (side ? 0.3 : 0.36)).clamp(200.0, largestCover)
            : width,
      ),
    );
    final top =
        _theaterTop +
        math.max(0.0, (room - cover - type.theaterUnder - names) / 2);
    final left = lyrics ? edge : edge + (width - cover) / 2;
    final wordsLeft = math.min(right, left + cover + edge);
    return _Places(
      cover: Rect.fromLTWH(left, top, cover, cover),
      names: Rect.fromLTWH(left, top + cover + type.theaterUnder, cover, names),
      lyrics: Rect.fromLTRB(wordsLeft, _theaterTop, right, _theaterTop + room),
      panel: panel,
      scale: (size.height / 800).clamp(1.1, 1.9),
    );
  }

  /// As far between the stage and the theater as [theater] says, from 0 to
  /// 1, and as far in as the [lyrics] and the panel at the [side] are.
  factory _Places.between(
    Size size,
    _Type type, {
    required double theater,
    required double lyrics,
    required double side,
  }) {
    final known = <int, _Places>{};
    _Places at(bool theater, bool lyrics, bool side) =>
        known[(theater ? 4 : 0) |
            (lyrics ? 2 : 0) |
            (side ? 1 : 0)] ??= _Places.at(
          size,
          type,
          theater: theater,
          lyrics: lyrics,
          side: side,
        );
    // Each only where it is needed: at rest, that is one.
    Rect among(bool theater, Rect Function(_Places places) of) {
      Rect across(bool withLyrics) => side == 0
          ? of(at(theater, withLyrics, false))
          : side == 1
          ? of(at(theater, withLyrics, true))
          : Rect.lerp(
              of(at(theater, withLyrics, false)),
              of(at(theater, withLyrics, true)),
              side,
            )!;
      return lyrics == 0
          ? across(false)
          : lyrics == 1
          ? across(true)
          : Rect.lerp(across(false), across(true), lyrics)!;
    }

    ({Rect cover, Rect names}) block(bool theater) => (
      cover: among(theater, (places) => places.cover),
      names: among(theater, (places) => places.names),
    );

    // The lyrics where they are with the lyrics there, whether or not the
    // panel is.
    ({Rect lyrics, Rect panel, double scale}) beside(bool theater) {
      final without = side == 1 ? null : at(theater, true, false);
      final withSide = side == 0 ? null : at(theater, true, true);
      final panel = (withSide ?? without!).panel;
      return (
        lyrics: Rect.lerp(
          (without ?? withSide!).lyrics,
          (withSide ?? without!).lyrics,
          side,
        )!,
        // From the window's edge, on the stage; in the theater, a little
        // way.
        panel: panel.shift(
          Offset(
            (1 - side) * (theater ? Space.xxl : panel.width + Space.sm),
            0,
          ),
        ),
        scale: (without ?? withSide!).scale,
      );
    }

    if (theater == 0 || theater == 1) {
      final here = theater == 1;
      final cover = block(here);
      final rest = beside(here);
      return _Places(
        cover: cover.cover,
        names: cover.names,
        lyrics: rest.lyrics,
        panel: rest.panel,
        scale: rest.scale,
      );
    }
    final from = (block(false), beside(false));
    final to = (block(true), beside(true));
    return _Places(
      cover: Rect.lerp(from.$1.cover, to.$1.cover, theater)!,
      names: Rect.lerp(from.$1.names, to.$1.names, theater)!,
      lyrics: Rect.lerp(from.$2.lyrics, to.$2.lyrics, theater)!,
      panel: Rect.lerp(from.$2.panel, to.$2.panel, theater)!,
      scale: ui.lerpDouble(from.$2.scale, to.$2.scale, theater)!,
    );
  }
}

/// Behind the player: the cover, blurred and darkened by [dark], as far in
/// as [shown] says where it comes in.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.current, required this.dark, this.shown});

  final QueueItem current;
  final double dark;
  final Animation<double>? shown;

  @override
  Widget build(BuildContext context) {
    final palette = ModuloColors.of(context);
    final tint = ArtColorsScope.of(context)?.tint ?? palette.selected;
    final backdrop = Stack(
      fit: StackFit.expand,
      children: [
        // Not drawn again as what is over it moves.
        RepaintBoundary(
          child: ClipRect(
            child: ImageFiltered(
              imageFilter: ui.ImageFilter.blur(
                sigmaX: 80,
                sigmaY: 80,
                tileMode: TileMode.mirror,
              ),
              child: FittedBox(
                fit: BoxFit.cover,
                child: ExcludeSemantics(
                  child: ArtImage(
                    source: current.art,
                    size: 500,
                    radius: 0,
                    icon: Icons.music_note,
                  ),
                ),
              ),
            ),
          ),
        ),
        ColoredBox(color: Colors.black.withValues(alpha: dark)),
        TweenAnimationBuilder<Color?>(
          tween: ColorTween(end: tint),
          duration: Motion.reduced(context) ? Duration.zero : Motion.tint,
          builder: (context, tint, _) => DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  (tint ?? palette.canvas).withValues(alpha: 0.45),
                  palette.canvas.withValues(alpha: 0.85),
                ],
              ),
            ),
          ),
        ),
      ],
    );
    final shown = this.shown;
    return shown == null
        ? backdrop
        : FadeTransition(opacity: shown, child: backdrop);
  }
}

class _CloseButton extends StatelessWidget {
  const _CloseButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Close the player',
    iconSize: 30,
    color: Theme.of(context).colorScheme.onSurface,
    icon: const Icon(Icons.expand_more),
    onPressed: onPressed,
  );
}

/// The cover, as large as the room it is given, with the shadow it casts.
/// Where the player comes in, it comes out of the cover that was pressed,
/// or the player bar's, as far as [flown] says.
///
/// Its picture is the one for [size], the largest it is drawn in this
/// window, whatever its size just now: one picture as it grows and shrinks
/// between the stage's layouts and the theater's, not a new one asked for
/// on the way.
class _Cover extends ConsumerWidget {
  const _Cover({required this.current, required this.size, this.flown});

  final QueueItem current;
  final double size;
  final Animation<double>? flown;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final flown = this.flown;
    final art = DecoratedBox(
      decoration: const BoxDecoration(
        boxShadow: [
          BoxShadow(
            color: Color(0x73000000),
            blurRadius: 64,
            offset: Offset(0, 24),
          ),
        ],
      ),
      child: FittedBox(
        child: ArtImage(
          source: current.art,
          size: size,
          icon: Icons.music_note,
        ),
      ),
    );
    return flown == null
        ? art
        : CoverFlight(
            progress: flown,
            covers: ref.watch(playingCoversProvider),
            child: art,
          );
  }
}

/// The track's title, who made it and its album, each name opening its
/// page, and why it could not be played; the player goes out of the way of
/// the page a name opens. Beside them on the stage, what is done with the
/// track: favoriting it, adding it to a playlist, and the rest in a menu.
///
/// [centered] is how far they are from the start of their room, at 0, to
/// its middle, at 1, as under the theater's cover with no lyrics beside
/// it; [buttons] how much the buttons show, which the theater has in its
/// own line.
class _Names extends ConsumerWidget {
  const _Names({
    required this.current,
    required this.title,
    required this.credits,
    required this.centered,
    required this.buttons,
    required this.compact,
  });

  final QueueItem current;
  final TextStyle title;
  final TextStyle credits;
  final double centered;
  final double buttons;

  /// Under a small cover: the buttons closer together.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final error = ref.watch(playbackProvider.select((state) => state.error));
    final middle = centered > 0.5;
    final names = PlayingMenuArea(
      current: current,
      inPlayer: true,
      child: Column(
        crossAxisAlignment: middle
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            current.track.title,
            style: title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: Space.xs),
          LinkedText(
            playingParts(current),
            style: credits.copyWith(
              color: ModuloColors.of(context).textSecondary,
            ),
            onOpen: () => Navigator.of(context).pop(),
          ),
          if (error != null) ...[
            const SizedBox(height: Space.sm),
            Text(
              'Could not play: $error',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
    final size = compact ? 22.0 : 26.0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Align(alignment: Alignment(centered - 1, -1), child: names),
        ),
        if (buttons > 0)
          IgnorePointer(
            ignoring: buttons < 1,
            child: ExcludeFocus(
              excluding: buttons < 1,
              child: ExcludeSemantics(
                excluding: buttons < 1,
                child: Opacity(
                  opacity: buttons,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FavoriteButton(track: current.listed, iconSize: size),
                      AddToPlaylistButton(
                        iconSize: size,
                        adding: (
                          what: current.track.title,
                          trackIds: () => [current.listed.track.id],
                        ),
                      ),
                      PlayingMoreButton(current: current, inPlayer: true),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The lyrics of what is playing, fading out at the top and the foot of
/// their room instead of being cut off there.
class _Lyrics extends StatelessWidget {
  const _Lyrics();

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (rect) {
      final top = math.min(0.2, 64 / math.max(1, rect.height));
      final foot = math.min(0.3, 160 / math.max(1, rect.height));
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: const [
          Color(0x00FFFFFF),
          Color(0xFFFFFFFF),
          Color(0xFFFFFFFF),
          Color(0x00FFFFFF),
        ],
        stops: [0, top, 1 - foot, 1],
      ).createShader(rect);
    },
    // Their first line under where they fade, and their last over it.
    child: const LyricsView(large: true, lead: 64, tail: 120),
  );
}

/// The panel beside the cover: what is up next, the devices or the listen
/// party, under a heading in line with the window's own buttons, which it
/// leaves [endRoom] for.
class _SidePanel extends ConsumerWidget {
  const _SidePanel({required this.side, required this.endRoom});

  final StageSide side;
  final double endRoom;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final some = ref.watch(
      playbackProvider.select((state) => state.upNext.isNotEmpty),
    );
    return Material(
      // Material rather than a plain color: rows' ink shows on it.
      color: const Color(0x40000000),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.panel),
        side: const BorderSide(color: Color(0x12FFFFFF)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Where the app has the window's title bar, what is not pressed
          // on the heading moves the window, as its buttons are over its
          // end.
          WindowDragArea(
            child: SizedBox(
              height: _Places.strip,
              child: Padding(
                padding: EdgeInsetsDirectional.only(
                  start: Space.lg,
                  end: Space.sm + endRoom,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          switch (side) {
                            StageSide.queue => 'Up next',
                            StageSide.devices => 'Devices',
                            StageSide.party => 'Listen party',
                          },
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    if (side == StageSide.queue && some)
                      TextButton(
                        onPressed: ref
                            .read(playbackProvider.notifier)
                            .clearUpNext,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 32),
                          padding: const EdgeInsets.symmetric(
                            horizontal: Space.md,
                          ),
                          foregroundColor: ModuloColors.of(context)
                              .textSecondary,
                        ),
                        child: const Text('Clear'),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: KeyedSubtree(
              key: ValueKey(side),
              child: switch (side) {
                StageSide.queue => const QueueView(bare: true),
                StageSide.devices => const DevicesList(),
                StageSide.party => const PartyList(),
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// What the theater has along its foot. At rest: a line for how far the
/// song is, and what plays next. While the pointer moves, and for a while
/// after ([awake], from 0 to 1): one line of controls instead, which
/// [onEnter] is told the pointer is on, and [onFocus] that the keyboard's
/// focus is in, for it to stay while they are.
class _TheaterFoot extends ConsumerWidget {
  const _TheaterFoot({
    required this.current,
    required this.awake,
    required this.edge,
    required this.onEnter,
    required this.onFocus,
  });

  final QueueItem current;
  final double awake;
  final double edge;
  final ValueChanged<bool> onEnter;
  final ValueChanged<bool> onFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final next = ref.watch(
      playbackProvider.select((state) => state.upNext.firstOrNull?.track.title),
    );
    final inParty = ref.watch(
      partyProvider.select((party) => party.party != null),
    );
    final wide = MediaQuery.sizeOf(context).width >= DesktopPanels.from;
    return Stack(
      children: [
        if (awake < 1) ...[
          if (next != null)
            PositionedDirectional(
              end: edge,
              bottom: Space.xl,
              child: ExcludeSemantics(
                child: Opacity(
                  opacity: 1 - awake,
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: 'Next  ',
                          style: TextStyle(color: colors.textMuted),
                        ),
                        TextSpan(text: next),
                      ],
                    ),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Opacity(opacity: 1 - awake, child: const _Along()),
          ),
        ],
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: IgnorePointer(
            ignoring: awake == 0,
            child: Opacity(
              opacity: awake,
              // There to be told of, and for the keyboard to reach, which
              // brings them back.
              alwaysIncludeSemantics: true,
              child: MouseRegion(
                onEnter: (_) => onEnter(true),
                onExit: (_) => onEnter(false),
                child: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onFocusChange: onFocus,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0xCC000000)],
                      ),
                    ),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        edge - Space.sm,
                        Space.xxl + Space.lg,
                        edge - Space.sm,
                        Space.lg,
                      ),
                      child: Row(
                        children: [
                          const TransportControls(),
                          const SizedBox(width: Space.lg),
                          const Expanded(child: SeekBar()),
                          const SizedBox(width: Space.lg),
                          if (wide) ...const [
                            ShuffleButton(size: 20),
                            RepeatButton(size: 20),
                          ],
                          FavoriteButton(track: current.listed, iconSize: 20),
                          const StageLyricsButton(),
                          const StageQueueButton(),
                          if (inParty) const PartyButton(),
                          const DevicesButton(),
                          VolumeControl(slider: wide ? 96 : null),
                          const TheaterButton(),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// How far along the song is, as a line along the very foot of the theater
/// at rest.
class _Along extends ConsumerWidget {
  const _Along();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playback = ref.watch(playbackProvider);
    final position = ref.watch(playbackPositionProvider).value ?? Duration.zero;
    final length = playback.duration > Duration.zero
        ? playback.duration
        : playback.current?.track.duration ?? Duration.zero;
    final along = length > Duration.zero
        ? (position.inMilliseconds / length.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    return ExcludeSemantics(
      child: SizedBox(
        height: 3,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color(0x1FFFFFFF)),
            FractionallySizedBox(
              alignment: AlignmentDirectional.centerStart,
              widthFactor: along,
              child: const ColoredBox(color: Color(0xCCFFFFFF)),
            ),
          ],
        ),
      ),
    );
  }
}
