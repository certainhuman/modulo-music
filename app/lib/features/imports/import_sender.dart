import 'package:modulo/features/imports/export_models.dart';
import 'package:modulo/server/models.dart' show Json;
import 'package:modulo/server/server_api.dart';

/// How far sending an export has got.
final class ImportProgress {
  const ImportProgress({
    this.plays = 0,
    this.playsSent = 0,
    this.items = 0,
    this.itemsSent = 0,
  });

  /// The listens to send, and how many the server has.
  final int plays;
  final int playsSent;

  /// The things in lists to send, and how many the server has.
  final int items;
  final int itemsSent;

  /// From nothing sent, 0, to all of it, 1.
  double get fraction {
    final all = plays + items;
    return all == 0 ? 1 : (playsSent + itemsSent) / all;
  }
}

/// Sends what was read of an export to the server, a piece at a time.
///
/// The server takes little in one request, and an export is large, so the
/// listens go a thousand at a time and each list in pieces. A request that
/// fails is thrown on; [send] called again goes on from the piece that
/// failed, and a piece the server already has changes nothing there.
final class ImportSender {
  ImportSender(this._api, this.reading, {Set<ExportPart>? parts})
    : parts = parts ?? reading.parts,
      assert(reading.service != null, 'Nothing was read to send.');

  /// Listens in one request: the most the server takes.
  static const playsPerRequest = 1000;

  /// Things of a list in one piece, which keeps a request far under the
  /// 2 MB the server reads.
  static const itemsPerPiece = 1000;

  final ServerApi _api;
  final ExportReading reading;

  /// The parts of the export being brought in.
  final Set<ExportPart> parts;

  /// The import on the server, once begun.
  String? importId;

  var _playsSent = 0;

  /// The list being sent, among [_lists], and how much of it has been.
  var _list = 0;
  var _itemsOfList = 0;
  var _itemsSent = 0;
  var _finished = false;

  late final List<ImportedPlay> _plays = parts.contains(ExportPart.plays)
      ? reading.plays
      : const [];

  late final List<ImportedList> _lists = [
    for (final list in reading.lists)
      if (parts.contains(partOf(list.kind)) && list.items.isNotEmpty) list,
  ];

  late final int _items = _lists.fold(0, (sum, l) => sum + l.items.length);

  ImportProgress get progress => ImportProgress(
    plays: _plays.length,
    playsSent: _playsSent,
    items: _items,
    itemsSent: _itemsSent,
  );

  /// Whether everything has been sent and the server told so.
  bool get finished => _finished;

  /// Sends everything not yet sent, saying how far it has got after each
  /// piece, and answers the import's ID. Throws what a request threw; call
  /// it again to go on.
  Future<String> send({
    void Function(ImportProgress progress)? onProgress,
  }) async {
    final id = importId ??= await _api.startImport(reading.service!.wire);
    onProgress?.call(progress);

    while (_playsSent < _plays.length) {
      final piece = _plays.skip(_playsSent).take(playsPerRequest).toList();
      await _api.sendImportPlays(id, [for (final play in piece) play.toJson()]);
      _playsSent += piece.length;
      onProgress?.call(progress);
    }

    while (_list < _lists.length) {
      final list = _lists[_list];
      if (_itemsOfList >= list.items.length) {
        _list++;
        _itemsOfList = 0;
        continue;
      }
      final piece = list.items.skip(_itemsOfList).take(itemsPerPiece).toList();
      await _api.sendImportLists(id, [_piece(list, _itemsOfList, piece)]);
      _itemsOfList += piece.length;
      _itemsSent += piece.length;
      onProgress?.call(progress);
    }

    if (!_finished) {
      await _api.finishImport(id);
      _finished = true;
    }
    return id;
  }

  static Json _piece(ImportedList list, int from, List<ImportedItem> items) => {
    'key': list.key,
    'kind': list.kind.wire,
    'name': list.name,
    'from': from,
    'items': [for (final item in items) item.toJson()],
  };
}
