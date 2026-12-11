import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/devices/drag_drop.dart';
import 'package:modulo/playback/playback_controller.dart';

/// Songs picked in one list, to be carried together: Ctrl-click picks a
/// row or lets it go, and Shift-click picks those from the last picked, or
/// from what plays, to it. Dragging any of them carries them all, in the
/// list's order (see [several]).
///
/// Made by a [SongPicking] around the list, and found by its rows, each
/// named among the others by a key, as [TrackRow]'s `pick`.
class SongPick extends ChangeNotifier {
  SongPick._(this._list);

  final _SongPickingState _list;

  /// The keys of the rows picked, in the order they were.
  final _picked = <Object>{};

  /// The row a Shift-click picks from: the last picked.
  Object? _anchor;

  bool _carried = false;
  Playable? _several;
  bool _known = false;

  /// What [several] made, to know it again when it is dragged.
  final _made = Expando<bool>();

  /// The pick around [context], if its list has one.
  static SongPick? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SongPickScope>()?.notifier;

  bool get isEmpty => _picked.isEmpty;

  /// How many rows are picked.
  int get length => _picked.length;

  bool isPicked(Object key) => _picked.contains(key);

  /// Whether they are being dragged, together.
  bool get carried => _carried;

  /// Picks the row [key], or lets it go if it was picked.
  void toggle(Object key) {
    if (_picked.remove(key)) {
      _anchor = _picked.isEmpty ? null : _picked.last;
    } else {
      _picked.add(key);
      _anchor = key;
    }
    _changed();
  }

  /// Picks the rows from the last picked to [key], or, with nothing
  /// picked, from what plays, if it is in the list, or else from its first
  /// row: in place of those picked, or, [adding], with them.
  void pickTo(Object key, {bool adding = false}) {
    final list = _list.widget;
    final to = _indexOf(key);
    if (to == null) return;
    final from =
        _indexOf(_anchor) ??
        (_picked.isEmpty ? _playingIndex() : null) ??
        (_picked.isEmpty ? 0 : to);
    if (!adding) _picked.clear();
    final (first, last) = from <= to ? (from, to) : (to, from);
    for (var index = first; index <= last; index++) {
      if (list.keyAt(index) case final key?) _picked.add(key);
    }
    _anchor = list.keyAt(from) ?? key;
    _changed();
  }

  /// Lets every row go.
  void clear() {
    if (_picked.isEmpty) return;
    _picked.clear();
    _anchor = null;
    _changed();
  }

  /// Those picked as one [Playable], in the list's order, to be carried
  /// together; `null` unless two or more of them are in it.
  Playable? get several {
    if (_known) return _several;
    _known = true;
    _several = null;
    if (_picked.length < 2) return null;
    final list = _list.widget;
    final songs = <Playable>[];
    var left = _picked.length;
    for (var index = 0; index < list.count && left > 0; index++) {
      final key = list.keyAt(index);
      if (key == null || !_picked.contains(key)) continue;
      left--;
      if (list.playableAt(index) case final playable?) songs.add(playable);
    }
    if (songs.length < 2) return null;
    final several = Playable.several(songs);
    _made[several] = true;
    return _several = several;
  }

  int? _indexOf(Object? key) {
    if (key == null) return null;
    final list = _list.widget;
    for (var index = 0; index < list.count; index++) {
      if (list.keyAt(index) == key) return index;
    }
    return null;
  }

  /// Where in the list what plays is, if it is there.
  int? _playingIndex() {
    final trackIdAt = _list.widget.trackIdAt;
    final playing = _list.playingTrackId();
    if (trackIdAt == null || playing == null) return null;
    final count = _list.widget.count;
    for (var index = 0; index < count; index++) {
      if (trackIdAt(index) == playing) return index;
    }
    return null;
  }

  void _changed() {
    _forget();
    notifyListeners();
  }

  /// What [several] made is out of date: the list changed.
  void _forget() {
    _known = false;
    _several = null;
  }

  /// [dragged] is what is dragged now, if anything.
  void _dragging(Playable? dragged) {
    final carried = dragged != null && (_made[dragged] ?? false);
    if (carried == _carried) return;
    _carried = carried;
    notifyListeners();
  }
}

/// A list of songs in which several can be picked to be carried together
/// (see [SongPick]), around the page it is on: a click on the page where
/// there is no row, or Esc, lets them go. Each row is given its key, as
/// [TrackRow]'s `pick`, and found here by where it is in the list. Not on
/// a phone, which has no keys to pick with.
class SongPicking extends ConsumerStatefulWidget {
  const SongPicking({
    super.key,
    required this.count,
    required this.keyAt,
    required this.playableAt,
    this.trackIdAt,
    required this.child,
  });

  /// How many rows the list has.
  final int count;

  /// What names the row at an index among the others, as its row is given
  /// it; `null` while it has not come.
  final Object? Function(int index) keyAt;

  /// What the row at an index is picked up as; `null` while it has not
  /// come.
  final Playable? Function(int index) playableAt;

  /// The track of the row at an index, to find what plays among them.
  final String? Function(int index)? trackIdAt;

  final Widget child;

  @override
  ConsumerState<SongPicking> createState() => _SongPickingState();
}

class _SongPickingState extends ConsumerState<SongPicking> {
  late final _pick = SongPick._(this)..addListener(_changed);
  bool _hooked = false;

  /// Whether a drag has just ended, as Esc may have ended it: that Esc is
  /// the drag's.
  bool _dragEnded = false;

  String? playingTrackId() => ref.read(playbackProvider).current?.track.id;

  @override
  void didUpdateWidget(SongPicking oldWidget) {
    super.didUpdateWidget(oldWidget);
    _pick._forget();
  }

  @override
  void dispose() {
    _unhook();
    _pick
      ..removeListener(_changed)
      ..dispose();
    super.dispose();
  }

  /// Esc lets them go, while any are picked.
  void _changed() {
    if (_pick.isEmpty) {
      _unhook();
    } else if (!_hooked) {
      HardwareKeyboard.instance.addHandler(_onKey);
      _hooked = true;
    }
  }

  void _unhook() {
    if (!_hooked) return;
    HardwareKeyboard.instance.removeHandler(_onKey);
    _hooked = false;
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        _pick.isEmpty ||
        _dragEnded ||
        !mounted ||
        ref.read(draggingProvider) != null) {
      return false;
    }
    // Not from under what is over the page, nor from a page not shown.
    if (!(ModalRoute.of(context)?.isCurrent ?? true) ||
        !TickerMode.valuesOf(context).enabled) {
      return false;
    }
    _pick.clear();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(draggingProvider, (previous, next) {
      _pick._dragging(next);
      if (previous != null && next == null) {
        _dragEnded = true;
        SchedulerBinding.instance.addPostFrameCallback(
          (_) => _dragEnded = false,
        );
      }
    });
    return ListenableBuilder(
      listenable: _pick,
      builder: (context, child) => GestureDetector(
        // Anywhere on the page a row or a button does not take the click.
        behavior: _pick.isEmpty
            ? HitTestBehavior.deferToChild
            : HitTestBehavior.translucent,
        onTap: _pick.isEmpty ? null : _pick.clear,
        child: child,
      ),
      child: _SongPickScope(notifier: _pick, child: widget.child),
    );
  }
}

class _SongPickScope extends InheritedNotifier<SongPick> {
  const _SongPickScope({required super.notifier, required super.child});
}
