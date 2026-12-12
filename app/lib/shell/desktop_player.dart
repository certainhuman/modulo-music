import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/devices_list.dart';
import 'package:modulo/features/listening/heard.dart';
import 'package:modulo/features/library/add_to_playlist.dart';
import 'package:modulo/features/library/favorite_button.dart';
import 'package:modulo/features/library/listed_track_tile.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/playback/levels.dart';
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
import 'package:modulo/widgets/set_large.dart';
import 'package:modulo/widgets/song_line.dart';

/// The full player in a wide window.
///
/// The cover and the lyrics fill the window, over the cover blurred: the
/// cover with the track's names under it, the lyrics beside it, large, and
/// at the right what is up next, the devices or the listen party for as
/// long as one is asked for: a column set large, as the lyrics are, on the
/// backdrop itself, with nothing drawn around it. The cover has the room
/// of what is not there. Along the foot are bars that move with the music, in a
/// band of their own that the cover, the names and the lyrics all keep
/// above. At rest there is nothing else but a line along the foot for how
/// far the song is, and what plays next, with its cover. One line of
/// controls comes with the pointer, or a key, and goes three seconds after
/// it rests, and the pointer and the window's own buttons with it: what is
/// done with the track at its start, under the track's names, and apart
/// from it the rest, playing in the middle and the player's own at its
/// end. Its buttons turn the lyrics and the panel on and off, as L, Q and D
/// do. What is lit in it, of any of them, is lit in the cover's color.
///
/// Where the window can, F11 has it over the whole screen, and F11 or Esc
/// brings the window back, the player still in it. Out of the player, the
/// window is back too.
///
/// It comes in over what it opens over: the cover blurred behind it first,
/// its cover out of the one pressed, or the player bar's ([CoverFlight]),
/// and the rest rising into place once that has begun. Going, the same the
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

  /// How long the controls stay once the pointer rests.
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

class DesktopPlayerState extends ConsumerState<DesktopPlayer>
    with TickerProviderStateMixin {
  /// How far in the lyrics are, and the panel; and how far in the controls.
  late final _lyrics = AnimationController(vsync: this, duration: Motion.slide);
  late final _side = AnimationController(vsync: this, duration: Motion.slide);
  late final _awake = AnimationController(
    vsync: this,
    duration: Motion.page,
    value: 1,
  );

  /// What the panel held last, which it holds on its way out.
  StageSide _sideShown = StageSide.queue;

  /// Why what is playing has no lyrics to show, in a few words, which the
  /// lyrics' button says; `null` while it has, or may have. Of a song not
  /// yet known, what the last one known was.
  static String? _lastLyricsNote;
  late String? _lyricsNote = _lastLyricsNote;

  bool get _hasLyrics => _lyricsNote == null;

  /// Whether the pointer is on the controls: they stay while it is, and
  /// while the keyboard's focus is in them, or in a menu of theirs.
  bool _onControls = false;
  final _inControls = FocusNode(
    debugLabel: "the full player's controls",
    canRequestFocus: false,
    skipTraversal: true,
  );
  Timer? _rest;

  /// Whether the controls are wanted: the pointer has moved lately, or is
  /// on them.
  bool _controlsWanted = true;

  /// Set once it has been laid out a first time: until then, where things
  /// are is where they start, not somewhere to move to.
  bool _placed = false;

  late final WindowButtonsAway _windowButtons;

  /// The window, where it can be made to cover the whole screen: `null`
  /// where no runner does that, and with one built before it could.
  WindowStateNotifier? _window;

  /// How far in the player's page is, where there is a [_window]: on its
  /// way out, the window is brought back before the player has gone.
  Animation<double>? _page;

  @override
  void initState() {
    super.initState();
    _windowButtons = ref.read(windowButtonsAwayProvider.notifier);
    if (ref.read(windowAtStartProvider)?.canFullscreen ?? false) {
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
    // Its controls are there as it opens, and go once nothing has moved.
    if (!_placed) _restSoon();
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
    _inControls.dispose();
    _page?.removeStatusListener(_pageTurned);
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

  StageSide? get _sideWanted => stageSide(ref.read(playerShowingProvider));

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
        ref.read(stageLyricsProvider) &&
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
  }

  // ---- The whole screen -------------------------------------------------

  /// Whether the window covers the whole screen.
  bool get _wholeScreen =>
      _window != null && ref.read(windowStateProvider).fullscreen;

  /// F11: over the whole screen, and back into its window. Left to the app
  /// where the window cannot.
  KeyEventResult _toggleWholeScreen({required bool repeated}) {
    final window = _window;
    if (window == null) return KeyEventResult.ignored;
    if (!repeated) window.setFullscreen(!_wholeScreen);
    return KeyEventResult.handled;
  }

  // ---- The controls -----------------------------------------------------

  /// The pointer moved, or something was pressed: the controls come, and
  /// go again [DesktopPlayer.restAfter] after.
  void _stir() {
    _show(true);
    _restSoon();
  }

  void _restSoon() {
    _rest?.cancel();
    _rest = Timer(DesktopPlayer.restAfter, () {
      if (!mounted) return;
      // Looked at again in a while, rather than when the focus is said to
      // leave: a menu of theirs that closes takes it away without a word.
      if (_onControls || _inControls.hasFocus) return _restSoon();
      _show(false);
    });
  }

  /// Whether it is at rest: its controls gone, and the pointer and the
  /// window's own buttons with them.
  bool get _asleep => !_controlsWanted;

  void _show(bool awake) {
    final to = awake ? 1.0 : 0.0;
    if (Motion.reduced(context)) {
      _awake.value = to;
    } else if (_awake.value != to || _awake.isAnimating) {
      unawaited(_awake.animateTo(to));
    }
    _windowButtons.set(!awake);
    // For the pointer, which goes with them.
    if (awake != _controlsWanted) setState(() => _controlsWanted = awake);
  }

  // ---- Keys -------------------------------------------------------------

  /// What a key pressed in the player does here, if anything: L for the
  /// lyrics, Q for what is up next and D for the devices; F11 over the
  /// whole screen, and back; Esc out of the whole screen; and, with the
  /// keyboard's focus on nothing of the player's ([onPlayer]), the arrows
  /// along the song and for how loud it is. Not with the cursor in a text
  /// field, but for F11, which is no letter, nor with a modifier held:
  /// those are the app's. Any key brings the controls back, for where the
  /// keyboard's focus goes to be seen.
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
      // Out of the whole screen first, the player still in its window;
      // there, Esc is the app's, which closes the player.
      if (!_wholeScreen || repeated) return KeyEventResult.ignored;
      _window?.setFullscreen(false);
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
      case LogicalKeyboardKey.keyL:
        if (!_hasLyrics) return KeyEventResult.ignored;
        final shown = ref.read(stageLyricsProvider);
        ref.read(stageLyricsProvider.notifier).show(!shown);
      case LogicalKeyboardKey.keyQ:
        ref.read(playerShowingProvider.notifier).toggle(PlayerShowing.queue);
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
    ref.listen(stageLyricsProvider, (_, _) => _aim());
    ref.listen(onlineProvider, (_, _) => _aim());
    if (!current.isUpcoming) {
      ref.listen(lyricsProvider(current.track.id), (_, _) => _aim());
    }
    final failed = ref.watch(
      playbackProvider.select((state) => state.notice != null),
    );
    // Whether how often a song was played is said under its names.
    final heard = ref.watch(listeningAvailableProvider);
    // Whether the bars along the foot can show: they have a band of their
    // own then, whatever of them the song has just now.
    final bars = ref.watch(visualizerProvider) && !Motion.reduced(context);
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

    return Theme(
      data: _inColor(theme, accent),
      child: PlayerStage(
        onClose: widget.onClose,
        lyricsNote: _lyricsNote,
        child: MouseRegion(
          // Gone with the controls, and back as it moves.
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
                  bars: bars,
                  heard: heard,
                );
                final art = _Cover(
                  current: current,
                  flown: flown,
                  size: _Places.largestCoverIn(size, type),
                );
                return AnimatedBuilder(
                  animation: Listenable.merge([_lyrics, _side, _awake]),
                  builder: (context, _) {
                    final withLyrics = Curves.easeInOutCubic.transform(
                      _lyrics.value,
                    );
                    final withSide = Curves.easeInOutCubic.transform(
                      _side.value,
                    );
                    final awake = _awake.value;
                    final places = _Places.between(
                      size,
                      type,
                      lyrics: withLyrics,
                      side: withSide,
                    );
                    return Stack(
                      children: [
                        // Over what it opens over first, so that the two are
                        // never seen through each other for long.
                        Positioned.fill(
                          child: _Backdrop(current: current, shown: behind),
                        ),
                        // In their band, which the loudest of them fills.
                        if (bars)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            height: type.foot - Space.md,
                            child: fades(
                              LevelsBackdrop(
                                color: accent.withValues(alpha: 0.12),
                                bar: 14,
                                space: 6,
                                reach: 1,
                              ),
                            ),
                          ),
                        // Where the window is taken hold of, with the way
                        // back at its start, there with the controls.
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
                                        opacity: awake,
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
                            rect: places.lyrics,
                            child: rises(
                              Opacity(
                                opacity: _beside.transform(_lyrics.value),
                                child: MediaQuery(
                                  data: MediaQuery.of(context).copyWith(
                                    textScaler: TextScaler.linear(
                                      scaler.scale(places.scale),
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
                                child: _SideColumn(side: _sideShown),
                              ),
                            ),
                          ),
                        Positioned.fromRect(
                          rect: places.names,
                          child: rises(
                            _Names(
                              current: current,
                              title: type.title,
                              credits: type.credits,
                              facts: heard ? type.facts : null,
                              centered: 1 - withLyrics,
                            ),
                          ),
                        ),
                        // Over those, as it flies over them on the way in
                        // and out.
                        Positioned.fromRect(rect: places.cover, child: art),
                        Positioned.fill(
                          child: fades(
                            _Foot(
                              current: current,
                              awake: awake,
                              edge: _Places.edge(size),
                              onEnter: (on) {
                                _onControls = on;
                                _stir();
                              },
                              focusNode: _inControls,
                              onFocus: (_) => _stir(),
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
      ),
    );
  }

  /// [theme] with what is lit in it lit in [accent], the cover's color: the
  /// buttons that say something is on take theirs from one or the other of
  /// these, and the heart from the cover already.
  ThemeData _inColor(ThemeData theme, Color accent) {
    if (identical(theme, _themeFrom) && accent == _themeAccent) {
      return _themed!;
    }
    _themeFrom = theme;
    _themeAccent = accent;
    final colors = theme.extension<ModuloColors>() ?? const ModuloColors();
    return _themed = theme.copyWith(
      colorScheme: theme.colorScheme.copyWith(primary: accent),
      extensions: [
        for (final extension in theme.extensions.values)
          if (extension is! ModuloColors) extension,
        colors.copyWith(accent: accent),
      ],
    );
  }

  ThemeData? _themeFrom;
  Color? _themeAccent;
  ThemeData? _themed;
}

/// The type the names are set in, and how high that makes them.
class _Type {
  const _Type({
    required this.title,
    required this.credits,
    required this.facts,
    required this.names,
    required this.under,
    required this.foot,
  });

  factory _Type.of(
    ThemeData theme,
    TextScaler scaler,
    Size size, {
    required bool failed,
    required bool bars,
    required bool heard,
  }) {
    final text = theme.textTheme;
    final large = size.width >= 1500 && size.height >= 800;
    final title = (large ? text.displaySmall : text.headlineMedium)!.copyWith(
      fontWeight: FontWeight.w800,
    );
    final credits = (large ? text.titleLarge : text.titleMedium)!;
    final facts = (large ? text.bodyLarge : text.bodyMedium)!;
    double line(TextStyle style) =>
        scaler.scale(style.fontSize ?? 14) * (style.height ?? 1.2);
    // Why it could not be played, under them, where that is so.
    final why = failed ? Space.sm + 2 * line(text.bodySmall!) : 0.0;
    // How often it was played, where that is said: room is kept for it
    // whether or not this song has been, so nothing moves as one follows
    // another.
    final played = heard ? Space.xs + line(facts) : 0.0;
    return _Type(
      title: title,
      credits: credits,
      facts: facts,
      names: (line(title) + Space.xs + line(credits) + played + why + 2)
          .ceilToDouble(),
      under: large ? Space.xl : Space.lg,
      // The bars' band, where they can show: higher in a higher window,
      // and never less than the controls need.
      foot: bars
          ? math.max(_Places.controls, (size.height * 0.18).roundToDouble())
          : _Places.controls,
    );
  }

  final TextStyle title;
  final TextStyle credits;

  /// What how often it was played is set in.
  final TextStyle facts;

  /// How high the names are, and how far under the cover.
  final double names;
  final double under;

  /// What is kept clear along the foot, for the controls and, where they
  /// can show, the bars that move with the music: the cover, the names and
  /// the lyrics are all above it.
  final double foot;
}

/// Where everything is: the cover, the names under it, the lyrics, the
/// panel, and how large the lyrics are set.
///
/// With the lyrics or without, and with the panel or without, each has its
/// place ([_Places.at]); between any of those it is that far between
/// ([_Places.between]), so one becomes another in a single movement. The
/// lyrics and the panel keep the place they have when they are there while
/// they come and go: the lyrics show as the cover makes room, and the panel
/// comes in from a little way to its right.
class _Places {
  const _Places({
    required this.cover,
    required this.names,
    required this.lyrics,
    required this.panel,
    required this.scale,
  });

  /// With the [lyrics] or without, and with the panel at the [side] or
  /// without.
  factory _Places.at(
    Size size,
    _Type type, {
    required bool lyrics,
    required bool side,
  }) {
    final edge = _Places.edge(size);
    final room = math.max(0.0, size.height - _top - type.foot);
    // Wider in a wider window, as its type is larger there; in one too
    // narrow for the lyrics beside it, it has their room.
    final panelWidth = size.width < DesktopPanels.from
        ? (size.width * 0.42).clamp(320.0, 400.0)
        : (size.width * 0.23).clamp(380.0, 560.0);
    final panel = Rect.fromLTWH(
      size.width - edge - panelWidth,
      _top,
      panelWidth,
      room,
    );
    final right = side ? panel.left - Space.xl : size.width - edge;
    final width = math.max(0.0, right - edge);
    final tallest = room - type.under - type.names;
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
        _top + math.max(0.0, (room - cover - type.under - type.names) / 2);
    final left = lyrics ? edge : edge + (width - cover) / 2;
    final wordsLeft = math.min(right, left + cover + edge);
    return _Places(
      cover: Rect.fromLTWH(left, top, cover, cover),
      names: Rect.fromLTWH(left, top + cover + type.under, cover, type.names),
      lyrics: Rect.fromLTRB(wordsLeft, _top, right, _top + room),
      panel: panel,
      // Larger in a large window, to be read from as far.
      scale: (size.height / 800).clamp(1.1, 1.9),
    );
  }

  /// As far in as the [lyrics] and the panel at the [side] are, each from
  /// 0 to 1.
  factory _Places.between(
    Size size,
    _Type type, {
    required double lyrics,
    required double side,
  }) {
    final known = <int, _Places>{};
    _Places at(bool lyrics, bool side) =>
        known[(lyrics ? 2 : 0) | (side ? 1 : 0)] ??= _Places.at(
          size,
          type,
          lyrics: lyrics,
          side: side,
        );
    // Each only where it is needed: at rest, that is one.
    Rect among(Rect Function(_Places places) of) {
      Rect across(bool withLyrics) => side == 0
          ? of(at(withLyrics, false))
          : side == 1
          ? of(at(withLyrics, true))
          : Rect.lerp(
              of(at(withLyrics, false)),
              of(at(withLyrics, true)),
              side,
            )!;
      return lyrics == 0
          ? across(false)
          : lyrics == 1
          ? across(true)
          : Rect.lerp(across(false), across(true), lyrics)!;
    }

    // The lyrics where they are with the lyrics there, whether or not the
    // panel is.
    final without = side == 1 ? null : at(true, false);
    final withSide = side == 0 ? null : at(true, true);
    return _Places(
      cover: among((places) => places.cover),
      names: among((places) => places.names),
      lyrics: Rect.lerp(
        (without ?? withSide!).lyrics,
        (withSide ?? without!).lyrics,
        side,
      )!,
      // In from a little way to its right.
      panel: (withSide ?? without!).panel.shift(
        Offset((1 - side) * Space.xxl, 0),
      ),
      scale: (without ?? withSide!).scale,
    );
  }

  final Rect cover;
  final Rect names;
  final Rect lyrics;
  final Rect panel;
  final double scale;

  /// The row along the top with the way back in it.
  static const strip = 48.0;

  /// The largest the cover is drawn, however large the window: about as
  /// sharp as the largest picture there is of it.
  static const largestCover = 840.0;

  /// How far it keeps from the window's sides.
  static double edge(Size size) => (size.width * 0.045).clamp(40.0, 140.0);

  /// How many times larger than on a page the column at the right is set:
  /// more in a higher window, as the lyrics are, to be read from as far.
  static double large(Size size) => 1.3 * (size.height / 1080).clamp(0.85, 1.4);

  /// The largest the cover is drawn in a window of [size].
  static double largestCoverIn(Size size, _Type type) {
    var largest = 0.0;
    for (final lyrics in const [false, true]) {
      for (final side in const [false, true]) {
        largest = math.max(
          largest,
          _Places.at(size, type, lyrics: lyrics, side: side).cover.width,
        );
      }
    }
    return largest;
  }

  /// What it keeps clear at the top, for the way back and the window's
  /// own buttons, and at the foot at least, for its controls: see
  /// [_Type.foot].
  static const _top = 56.0;
  static const controls = 104.0;
}

/// Behind the player: the cover, blurred and darkened, as far in as
/// [shown] says where it comes in.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.current, this.shown});

  final QueueItem current;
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
                    // The bar's, until this one is ready.
                    standIn: NowPlayingBar.coverSize,
                  ),
                ),
              ),
            ),
          ),
        ),
        const ColoredBox(color: Color(0xB3000000)),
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
/// with what is beside it, not a new one asked for on the way.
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
          // The bar's, which it comes out of, until this one is ready.
          standIn: NowPlayingBar.coverSize,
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
/// the page a name opens. A right click on them has the track's menu.
///
/// [centered] is how far they are from the start of their room, at 0, to
/// its middle, at 1, as under the cover with no lyrics beside it.
class _Names extends ConsumerWidget {
  const _Names({
    required this.current,
    required this.title,
    required this.credits,
    required this.centered,
    this.facts,
  });

  final QueueItem current;
  final TextStyle title;
  final TextStyle credits;

  /// What how often it was played is set in: `null` where that is not
  /// said.
  final TextStyle? facts;
  final double centered;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final (notice, failure) = ref.watch(
      playbackProvider.select((state) => (state.notice, state.error != null)),
    );
    final middle = centered > 0.5;
    return Align(
      alignment: Alignment(centered - 1, -1),
      child: PlayingMenuArea(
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
            if (facts case final facts?)
              SongHeardLine(
                trackId: current.track.id,
                first: true,
                padding: const EdgeInsets.only(top: Space.xs),
                style: facts.copyWith(
                  color: ModuloColors.of(context).textSecondary,
                ),
              ),
            // Why it could not play, or that it waits for the server.
            if (notice != null) ...[
              const SizedBox(height: Space.sm),
              Text(
                notice,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: failure
                      ? theme.colorScheme.error
                      : ModuloColors.of(context).textSecondary,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The lyrics of what is playing, fading out at the top and the foot of
/// their room instead of being cut off there.
class _Lyrics extends StatelessWidget {
  const _Lyrics();

  @override
  Widget build(BuildContext context) => const _FadedEnds(
    top: 64,
    foot: 160,
    // Their first line under where they fade, and their last over it.
    child: LyricsView(
      large: true,
      lead: 64 - _FadedEnds.inside,
      tail: 120 - _FadedEnds.inside,
    ),
  );
}

/// [child] fading out towards its top, over [top], and its foot, over
/// [foot] ([_fadeEnds]), where it is cut off.
///
/// It is cut off a little inside the fade, where that is already clear:
/// where an edge falls between pixels, as at 125%, the row of pixels on it
/// can be inside what [child] clips to and outside what the fade is drawn
/// over, and the words under it would be drawn there at full strength, a
/// line of their tops on the edge.
class _FadedEnds extends StatelessWidget {
  const _FadedEnds({this.top = 0, required this.foot, required this.child});

  final double top;
  final double foot;
  final Widget child;

  /// How far inside the fade [child] is cut off.
  static const inside = 4.0;

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (rect) => _fadeEnds(rect, top: top, foot: foot),
    child: Padding(
      padding: EdgeInsets.only(top: top > 0 ? inside : 0, bottom: inside),
      // Only at the top and the foot: what reaches past its sides, as a
      // row's highlight may, is not cut off.
      child: ClipRect(clipper: const _AcrossOnly(), child: child),
    ),
  );
}

/// Clips at the top and the foot, and not at the sides.
class _AcrossOnly extends CustomClipper<Rect> {
  const _AcrossOnly();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-size.width, 0, size.width * 2, size.height);

  @override
  bool shouldReclip(_AcrossOnly oldClipper) => false;
}

/// A mask for [rect] that fades what it is over out towards its top, over
/// [top], and its foot, over [foot], or a fifth and three tenths of its
/// height where that is less.
///
/// What is cut off at an edge is gone before it gets there: the fade eases
/// out, and the last fifth of it is clear, so that a line starting just
/// above the edge shows nothing of itself rather than a sliver of its top.
Shader _fadeEnds(Rect rect, {double top = 0, required double foot}) {
  final height = math.max(1.0, rect.height);
  top = math.min(top, height * 0.2);
  foot = math.min(foot, height * 0.3);
  const steps = 8;
  final colors = <Color>[];
  final stops = <double>[];
  void at(double y, double shown) {
    colors.add(Colors.white.withValues(alpha: shown));
    stops.add(y / height);
  }

  // Smoothstep: still at both ends, where it meets the clear and the rest.
  double eased(double t) => t * t * (3 - 2 * t);
  if (top > 0) {
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      at(top * (0.2 + 0.8 * t), eased(t));
    }
  } else {
    at(0, 1);
  }
  for (var i = steps; i >= 0; i--) {
    final t = i / steps;
    at(height - foot * (0.2 + 0.8 * t), eased(t));
  }
  return LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: colors,
    stops: stops,
  ).createShader(rect);
}

/// The column at the right: what is up next, the devices or the listen
/// party, under a heading. It is set large ([SetLarge]), as the lyrics
/// beside it are, on the backdrop itself: nothing is drawn around it, and
/// it fades at its foot where the lyrics do.
class _SideColumn extends ConsumerWidget {
  const _SideColumn({required this.side});

  final StageSide side;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final large = _Places.large(MediaQuery.sizeOf(context));
    final next = side == StageSide.queue
        ? ref.watch(playbackProvider.select((state) => state.upNext))
        : const <QueueItem>[];
    // A station fills what is next as it goes: how much there is says
    // little while one plays.
    final endless =
        side == StageSide.queue &&
        ref.watch(playbackProvider.select((state) => state.radio)) != null;
    final title = switch (side) {
      StageSide.queue => 'Up next',
      StageSide.devices => 'Devices',
      StageSide.party => partyHeading(ref.watch(partyProvider)),
    };
    // How much of it there is, beside its name.
    final minutes = next
        .fold<Duration>(
          Duration.zero,
          (sum, item) => sum + (item.track.duration ?? Duration.zero),
        )
        .inMinutes;
    final note = next.isEmpty || endless
        ? null
        : [
            next.length == 1 ? '1 song' : '${next.length} songs',
            if (minutes > 0) '$minutes min',
          ].join(' · ');
    final quiet = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 11 * large,
      color: colors.textSecondary,
    );
    final heading = Padding(
      padding: const EdgeInsetsDirectional.only(
        start: Space.lg,
        end: Space.sm,
        bottom: Space.sm,
      ),
      // As high whichever it is, with a button in it or not, so that
      // what is under it starts on one line.
      child: SizedBox(
        height: math.max(40, 32 * large),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // All the room but the button's, which is so at its end.
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Semantics(
                      header: true,
                      child: Text(
                        title,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontSize: 18.5 * large,
                          fontWeight: FontWeight.w800,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  if (note != null) ...[
                    SizedBox(width: Space.sm * large),
                    // On the heading's line, a little under its middle; the
                    // first thing to give way where there is little room.
                    Flexible(
                      child: Padding(
                        padding: EdgeInsets.only(top: 4 * large),
                        child: Text(
                          note,
                          style: quiet,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (next.isNotEmpty)
              TextButton(
                onPressed: ref.read(playbackProvider.notifier).clear,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: Space.md),
                  foregroundColor: colors.textSecondary,
                  textStyle: quiet?.copyWith(fontWeight: FontWeight.w600),
                ),
                child: const Text('Clear'),
              ),
          ],
        ),
      ),
    );
    // Material, for the rows' ink; with no color of its own.
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // What is up next has its heading in its list, under the songs
          // that played: those are over it, and all of it scrolls together.
          if (side != StageSide.queue) heading,
          Expanded(
            child: _FadedEnds(
              foot: 110,
              child: SetLarge(
                by: large,
                child: KeyedSubtree(
                  key: ValueKey(side),
                  child: switch (side) {
                    StageSide.queue => QueueView(
                      bare: true,
                      spread: true,
                      // Sized already: not set large a second time.
                      heading: MediaQuery(
                        data: MediaQuery.of(context),
                        child: heading,
                      ),
                    ),
                    StageSide.devices => const DevicesList(),
                    StageSide.party => const PartyList(headed: true),
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What the player has along its foot. At rest: a line for how far the
/// song is, and what plays next, with its cover. While the pointer moves,
/// and for a while after ([awake], from 0 to 1): one line of controls
/// instead, which [onEnter] is told the pointer is on, and [onFocus] that
/// the keyboard's focus is in, by way of [focusNode], for it to stay while
/// they are.
///
/// The line is in three: at its start, under the track's names, what is
/// done with the track (the heart, adding it to a playlist, its menu);
/// apart from that, playing, with the seek bar; and at its end the
/// player's own, the lyrics and the panel, the volume, and the button that
/// closes it, where the player bar has the one that opens it.
class _Foot extends ConsumerWidget {
  const _Foot({
    required this.current,
    required this.awake,
    required this.edge,
    required this.onEnter,
    required this.focusNode,
    required this.onFocus,
  });

  final QueueItem current;
  final double awake;
  final double edge;
  final ValueChanged<bool> onEnter;
  final FocusNode focusNode;
  final ValueChanged<bool> onFocus;

  /// How far apart what is done with the track and the rest are.
  static const apart = Space.xxl + Space.lg;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ModuloColors.of(context);
    final next = ref.watch(
      playbackProvider.select((state) => state.upNext.firstOrNull),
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
              bottom: Space.lg,
              child: ExcludeSemantics(
                child: Opacity(
                  opacity: 1 - awake,
                  child: _Next(next: next),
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
                  focusNode: focusNode,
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
                          // The track's, under its names.
                          FavoriteButton(track: current.listed, iconSize: 20),
                          AddToPlaylistButton(
                            iconSize: 20,
                            color: colors.textSecondary,
                            adding: (
                              what: current.track.title,
                              trackIds: () => [current.listed.track.id],
                            ),
                          ),
                          PlayingMoreButton(
                            current: current,
                            inPlayer: true,
                            compact: true,
                          ),
                          const SizedBox(width: apart),
                          // Playing.
                          if (wide) const ShuffleButton(size: 20),
                          const TransportControls(),
                          if (wide) const RepeatButton(size: 20),
                          const SizedBox(width: Space.lg),
                          const Expanded(child: SeekBar(large: true)),
                          const SizedBox(width: Space.lg),
                          // The player's own.
                          const StageLyricsButton(),
                          const StageQueueButton(),
                          // As the bar under it has it: always where there is
                          // the room, and in a party wherever.
                          if (inParty || wide) const PartyButton(),
                          const DevicesButton(),
                          VolumeControl(slider: wide ? 96 : null),
                          const CollapseButton(),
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

/// What plays next, at the foot of the player at rest: its cover, and its
/// name under the word for it.
class _Next extends StatelessWidget {
  const _Next({required this.next});

  final QueueItem next;

  /// How large its cover is.
  static const cover = 40.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ArtImage(source: next.art, size: cover, icon: Icons.music_note),
          const SizedBox(width: Space.md),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Next',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.textMuted,
                  ),
                ),
                Text(
                  next.track.title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// How far along the song is, as a line along the very foot of the player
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
      child: SongLine(progress: along, playing: playback.playing, thickness: 3),
    );
  }
}
