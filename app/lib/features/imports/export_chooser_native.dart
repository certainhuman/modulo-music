import 'package:file_selector/file_selector.dart';
import 'package:modulo/features/imports/export_reader.dart';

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
      // Some pickers give a stream without a local path.
      if (file.path.isEmpty)
        ChosenFile(
          name: file.name,
          size: await file.length(),
          open: file.openRead,
        )
      else
        ChosenFile.at(file.path, name: file.name),
  ];
}
