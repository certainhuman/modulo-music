import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/features/imports/export_models.dart';
import 'package:modulo/features/imports/export_reader.dart';
import 'package:modulo/features/imports/import_sender.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// How often the server is asked how an import stands while it is finding
/// songs.
const importsPollMatching = Duration(seconds: 5);

/// How often while one is still being sent, perhaps from another device.
const importsPollReceiving = Duration(seconds: 30);

/// What the signed-in person has brought in from other services, newest
/// first. Asked again every [importsPollMatching] while the server works
/// on any of them, for as long as something shows it. Empty while the
/// server cannot be reached, or cannot bring anything in.
final importsProvider = FutureProvider.autoDispose<List<Import>>((ref) async {
  if (!ref.watch(onlineProvider)) return const [];
  if (!ref.watch(canImportProvider)) return const [];
  final api = ref.watch(serverApiProvider);
  Duration? again;
  try {
    final imports = await api.imports();
    if (imports.any((one) => one.state == Import.matching)) {
      again = importsPollMatching;
    } else if (imports.any((one) => one.busy)) {
      again = importsPollReceiving;
    }
    return imports;
  } finally {
    if (again != null && ref.mounted) {
      final timer = Timer(again, ref.invalidateSelf);
      ref.onDispose(timer.cancel);
    }
  }
});

/// Whether the server can bring in another service's export.
final canImportProvider = Provider<bool>(
  (ref) => ref.watch(capabilitiesProvider).value?.imports ?? false,
);

/// What the server could not find of an import: of one of its lists, or,
/// with no list, of all the songs it names.
final missingOfImportProvider = FutureProvider.autoDispose
    .family<List<MissingImport>, ({String import, String? list})>(
      (ref, of) => ref
          .watch(serverApiProvider)
          .missingOfImport(of.import, list: of.list),
    );

/// Asks the person for an export's files: its zip, or files from it.
/// Nothing chosen is an empty list.
typedef ExportChooser = Future<List<ChosenFile>> Function();

/// How the person is asked for an export's files: the system's own file
/// chooser. A test gives the files instead.
final exportChooserProvider = Provider<ExportChooser>((ref) => chooseExport);

/// Opens the system's file chooser for an export: a zip, or the JSON and
/// CSV files inside one.
Future<List<ChosenFile>> chooseExport() async {
  const exports = XTypeGroup(
    label: 'Exports',
    extensions: ['zip', 'json', 'csv'],
    mimeTypes: [
      'application/zip',
      'application/x-zip-compressed',
      'application/json',
      'text/csv',
      'text/comma-separated-values',
    ],
    uniformTypeIdentifiers: [
      'public.zip-archive',
      'public.json',
      'public.comma-separated-values-text',
    ],
  );
  final files = await openFiles(acceptedTypeGroups: const [exports]);
  return [
    for (final file in files)
      // A browser gives no path, only the file itself.
      if (kIsWeb || file.path.isEmpty)
        ChosenFile(
          name: file.name,
          size: await file.length(),
          open: file.openRead,
        )
      else
        ChosenFile.at(file.path, name: file.name),
  ];
}

/// Where bringing an export in has got to on this device.
sealed class BringIn {
  const BringIn();
}

/// Nothing has been chosen.
final class NothingChosen extends BringIn {
  const NothingChosen();
}

/// The files chosen are being read.
final class ReadingExport extends BringIn {
  const ReadingExport(this.files);

  /// The names of the files chosen.
  final List<String> files;
}

/// The files could not be read at all.
final class ReadFailed extends BringIn {
  const ReadFailed(this.error);

  final Object error;
}

/// The files have been read, and nothing has been sent: what is in them is
/// shown, for the person to bring in or not. [ExportReading.service] is
/// `null` when nothing in them was an export.
final class ExportRead extends BringIn {
  const ExportRead(this.reading, this.parts);

  final ExportReading reading;

  /// The parts ticked to bring in: at first, all there are.
  final Set<ExportPart> parts;
}

/// What was read is on its way to the server.
final class SendingExport extends BringIn {
  const SendingExport(this.reading, this.parts, this.progress);

  final ExportReading reading;
  final Set<ExportPart> parts;
  final ImportProgress progress;
}

/// Sending stopped part way. Sending again goes on from there.
final class SendFailed extends BringIn {
  const SendFailed(this.reading, this.parts, this.progress, this.error);

  final ExportReading reading;
  final Set<ExportPart> parts;
  final ImportProgress progress;

  /// What the request that failed threw.
  final Object error;
}

/// All of it is with the server, which is finding the songs: the import
/// is among [importsProvider]'s from now on.
final class ExportSent extends BringIn {
  const ExportSent(this.reading, this.importId);

  final ExportReading reading;
  final String importId;
}

/// Brings in an export: has its files chosen, reads them, and sends what
/// the person ticks.
class BringInController extends Notifier<BringIn> {
  ImportSender? _sender;

  /// The names of the files last chosen.
  List<String> get chosen => _chosen;
  List<String> _chosen = const [];

  /// Counts what was begun, so that what an earlier choice was doing does
  /// not show over a later one.
  var _turn = 0;

  @override
  BringIn build() => const NothingChosen();

  /// Has the person choose files, and reads them. Choosing nothing changes
  /// nothing.
  Future<void> choose() async {
    final files = await ref.read(exportChooserProvider)();
    if (files.isEmpty || !ref.mounted) return;
    await read(files);
  }

  /// Reads [files], leaving what was found in them to be looked at.
  Future<void> read(List<ChosenFile> files) async {
    final turn = ++_turn;
    _sender = null;
    _chosen = [for (final file in files) file.name];
    state = ReadingExport(_chosen);
    try {
      final reading = await readExport(files);
      if (!ref.mounted || turn != _turn) return;
      state = ExportRead(reading, reading.parts);
    } on Object catch (error) {
      if (!ref.mounted || turn != _turn) return;
      state = ReadFailed(error);
    }
  }

  /// Ticks or unticks a part of what was read.
  void setPart(ExportPart part, {required bool bringIn}) {
    final now = state;
    if (now is! ExportRead || !now.reading.parts.contains(part)) return;
    state = ExportRead(now.reading, {
      for (final other in now.parts)
        if (other != part) other,
      if (bringIn) part,
    });
  }

  /// Sends what is ticked, or, after a failure, the rest of it.
  Future<void> send() async {
    final now = state;
    final (reading, parts) = switch (now) {
      ExportRead(:final reading, :final parts) => (reading, parts),
      SendFailed(:final reading, :final parts) => (reading, parts),
      _ => (null, const <ExportPart>{}),
    };
    if (reading == null || reading.service == null || parts.isEmpty) return;
    final turn = _turn;
    final sender = _sender ??= ImportSender(
      ref.read(serverApiProvider),
      reading,
      parts: parts,
    );
    state = SendingExport(reading, parts, sender.progress);
    try {
      final id = await sender.send(
        onProgress: (progress) {
          if (ref.mounted && turn == _turn) {
            state = SendingExport(reading, parts, progress);
          }
        },
      );
      if (!ref.mounted || turn != _turn) return;
      _sender = null;
      state = ExportSent(reading, id);
      ref.invalidate(importsProvider);
    } on Object catch (error) {
      if (!ref.mounted || turn != _turn) return;
      state = SendFailed(reading, parts, sender.progress, error);
    }
  }

  /// Lets go of what was chosen. What has been sent stays with the
  /// server, among the imports.
  void clear() {
    _turn++;
    _sender = null;
    state = const NothingChosen();
  }
}

final bringInProvider = NotifierProvider<BringInController, BringIn>(
  BringInController.new,
);
