import 'package:material_ui/material_ui.dart';

/// How the room a page has is changing in one movement, as when the
/// desktop sidebar folds or unfolds; at rest, not at all.
@immutable
class WidthChange {
  const WidthChange({this.toCome = 0, this.all = 0});

  static const none = WidthChange();

  /// How much wider than now the page will be at the end: less than 0 for
  /// narrower.
  final double toCome;

  /// How much wider the page will be at the end than at the start.
  final double all;

  bool get atRest => toCome == 0;

  /// How far along it is, from 0 at the start to 1 at the end.
  double get done => all == 0 ? 1 : (1 - toCome / all).clamp(0, 1);

  @override
  bool operator ==(Object other) =>
      other is WidthChange && other.toCome == toCome && other.all == all;

  @override
  int get hashCode => Object.hash(toCome, all);
}

/// Tells the page in [child] how its width is changing, frame by frame.
///
/// The page follows its width as it goes, so that what is at its right
/// stays there and what is at its left moves with its edge. What it lays
/// out in steps by its width takes its step at the start, by the width it
/// will end at ([settledWidth]), rather than snapping somewhere on the
/// way; a grid whose number across changes eases from the one layout to
/// the other ([SettlingWidth.of], [cellOnTheWay]).
class SettlingWidth extends InheritedNotifier<ValueNotifier<WidthChange>> {
  const SettlingWidth({
    super.key,
    required super.notifier,
    required super.child,
  });

  static WidthChange of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SettlingWidth>()
          ?.notifier
          ?.value ??
      WidthChange.none;
}

/// [width], of something that grows and shrinks with the page, as it will
/// be once the page's width has stopped changing: see [SettlingWidth].
double settledWidth(BuildContext context, double width) =>
    width + SettlingWidth.of(context).toCome;

/// Where the [index]th thing in a grid is, by row and column, [done] of the
/// way from rows [fromAcross] across to rows [toAcross] across, and how
/// much of it shows. One that keeps its row and moves along it by a column
/// at most slides there; any other fades out where it was over the first
/// part of the way, and in where it goes over the last, rather than
/// sweeping across the others.
({double row, double column, double shown}) cellOnTheWay(
  int index, {
  required int fromAcross,
  required int toAcross,
  required double done,
}) {
  final fromRow = index ~/ fromAcross;
  final fromColumn = index % fromAcross;
  final toRow = index ~/ toAcross;
  final toColumn = index % toAcross;
  if (fromRow == toRow && (toColumn - fromColumn).abs() <= 1) {
    return (
      row: fromRow.toDouble(),
      column: fromColumn + (toColumn - fromColumn) * done,
      shown: 1,
    );
  }
  // Gone a little before it moves, and a little after.
  return done < 0.5
      ? (
          row: fromRow.toDouble(),
          column: fromColumn.toDouble(),
          shown: (1 - done / 0.4).clamp(0, 1),
        )
      : (
          row: toRow.toDouble(),
          column: toColumn.toDouble(),
          shown: ((done - 0.6) / 0.4).clamp(0, 1),
        );
}
