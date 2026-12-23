import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/home/home_page.dart'
    show recommendationsProvider;
import 'package:modulo/features/imports/export_models.dart';
import 'package:modulo/features/imports/import_sender.dart';
import 'package:modulo/features/imports/imports.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/features/search/search.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/system/precise_clock.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/format.dart';

/// Which list of an import is unfolded on the page, as `import/list`: one
/// at a time. Whoever signs in next starts with all of them folded.
class UnfoldedImportList extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(sessionProvider.select((session) => session.value?.identity));
    return null;
  }

  void toggle(String key) => state = state == key ? null : key;
}

final unfoldedImportListProvider =
    NotifierProvider<UnfoldedImportList, String?>(UnfoldedImportList.new);

/// The imports, of those that are done, that are unfolded to their lists.
/// One that is still under way shows them whatever this says.
class UnfoldedImports extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    ref.watch(sessionProvider.select((session) => session.value?.identity));
    return const {};
  }

  void toggle(String import) => state = {
    for (final other in state)
      if (other != import) other,
    if (!state.contains(import)) import,
  };

  /// Keeps [imports] unfolded, as ones the person watched being found are
  /// once that is done.
  void keep(Iterable<String> imports) {
    final more = {...state, ...imports};
    if (more.length != state.length) state = more;
  }
}

final unfoldedImportsProvider = NotifierProvider<UnfoldedImports, Set<String>>(
  UnfoldedImports.new,
);

/// Opens Import, the page that brings in another service's export, over
/// the section on screen.
void openImports(WidgetRef ref) => openPlace(ref, const ImportsPlace());

/// [count] of something, in words: "1 playlist", "34 playlists".
String _some(int count, String one, [String? many]) =>
    '${counted(count)} ${count == 1 ? one : many ?? '${one}s'}';

/// The years two moments span: "2019 to 2026", or "2026" within one.
String _years(DateTime first, DateTime last) {
  final from = first.toLocal().year;
  final to = last.toLocal().year;
  return from == to ? '$from' : '$from to $to';
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// The day of [at], as against [now]: "today", "yesterday", "11 Dec", and
/// with its year once that is another.
String _day(DateTime at, DateTime now) {
  final day = DateUtils.dateOnly(at.toLocal());
  final today = DateUtils.dateOnly(now.toLocal());
  final ago = today.difference(day).inDays;
  if (ago <= 0) return 'today';
  if (ago == 1) return 'yesterday';
  final date = '${day.day} ${_months[day.month - 1]}';
  return day.year == today.year ? date : '$date ${day.year}';
}

/// What a list of an import is called: a playlist by its name, the others
/// by what they are.
String _listName(ImportedListStatus list) =>
    switch (ImportedListKind.named(list.kind)) {
      ImportedListKind.liked => 'Liked songs',
      ImportedListKind.albums => 'Albums',
      ImportedListKind.artists => 'Artists',
      _ => list.name ?? 'Playlist',
    };

/// Where each service gives out an export, and what to ask it for.
const _howTo = [
  (
    ExportService.spotify,
    'Account › Privacy › Download your data. Playlists and library come in '
        'days; "extended streaming history" has every play and takes up to '
        '30.',
    'spotify.com/account/privacy',
  ),
  (
    ExportService.appleMusic,
    'Request a copy of your data, choosing Apple Media Services.',
    'privacy.apple.com',
  ),
  (
    ExportService.youtubeMusic,
    'Choose YouTube and YouTube Music only, with history set to JSON.',
    'takeout.google.com',
  ),
];

/// Brings in what the person had on another service: its playlists, liked
/// songs, albums and artists, and what they listened to there. One button
/// has an export chosen, which says itself whose it is; what is in it is
/// shown to tick before any of it is sent. Under that, everything brought
/// in so far, each with how the server is getting on finding its songs.
class ImportsPage extends ConsumerStatefulWidget {
  const ImportsPage({super.key});

  @override
  ConsumerState<ImportsPage> createState() => _ImportsPageState();
}

class _ImportsPageState extends ConsumerState<ImportsPage> {
  /// Whether how to get an export is shown.
  bool _how = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final online = ref.watch(onlineProvider);
    final can = ref.watch(canImportProvider);
    final bringIn = ref.watch(bringInProvider);
    final imports = ref.watch(importsProvider);
    final busy = bringIn is ReadingExport || bringIn is SendingExport;
    final still = Motion.reduced(context);
    // What is watched while its songs are found stays open once they are.
    ref.listen(importsProvider, (before, now) {
      final under = [
        for (final import in now.value ?? const <Import>[])
          if (import.busy) import.id,
      ];
      if (under.isNotEmpty) {
        ref.read(unfoldedImportsProvider.notifier).keep(under);
      }
      if (now.value case final ready?) {
        final wasMatching =
            before?.value
                ?.where((item) => item.state == Import.matching)
                .map((item) => item.id)
                .toSet() ??
            const <String>{};
        if (ready.any(
          (item) => item.state == Import.done && wasMatching.contains(item.id),
        )) {
          ref.invalidate(recommendationsProvider);
        }
      }
    });

    Widget note(String text, {Color? color}) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, 0),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: color ?? colors.textSecondary,
        ),
      ),
    );

    final chooser = Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.lg, 0),
      child: Wrap(
        spacing: Space.md,
        runSpacing: Space.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: busy
                ? null
                : () => ref.read(bringInProvider.notifier).choose(),
            icon: const Icon(Icons.add),
            label: const Text('Choose an export'),
          ),
          Text(
            'Spotify, Apple Music or YouTube Music',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.textSecondary,
            ),
          ),
          Semantics(
            expanded: _how,
            child: TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                minimumSize: const Size(0, 36),
                textStyle: theme.textTheme.labelMedium,
              ),
              onPressed: () => setState(() => _how = !_how),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('How to get one'),
                  AnimatedRotation(
                    turns: _how ? 0.5 : 0,
                    duration: still ? Duration.zero : Motion.page,
                    curve: Motion.enter,
                    child: const Icon(Icons.expand_more, size: 18),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    final how = !_how
        ? const SizedBox(width: double.infinity)
        : Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (service, words, address) in _howTo) ...[
                  const SizedBox(height: Space.sm),
                  Text(service.label, style: theme.textTheme.labelLarge),
                  const SizedBox(height: 2),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Text(
                      words,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                  _OutsideLink(address),
                ],
              ],
            ),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageTopBar(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: Space.xxl),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Space.lg,
                          0,
                          Space.lg,
                          Space.xs,
                        ),
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Import',
                            style: theme.textTheme.headlineMedium,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.lg,
                        ),
                        child: Text(
                          'Playlists, liked songs, albums, and what you '
                          'listened to.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                      if (!online)
                        note('Unavailable offline.')
                      else if (!can)
                        note("This server can't import.")
                      else ...[
                        chooser,
                        if (still)
                          how
                        else
                          AnimatedSize(
                            duration: Motion.page,
                            curve: Motion.enter,
                            alignment: Alignment.topCenter,
                            child: how,
                          ),
                        ..._chosen(context, bringIn, note),
                        ...switch (imports) {
                          AsyncData(:final value) when value.isNotEmpty => [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                Space.lg,
                                Space.xl,
                                Space.lg,
                                2,
                              ),
                              child: Semantics(
                                header: true,
                                child: Text(
                                  'Imported',
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                            for (final import in value)
                              _ImportBlock(
                                key: ValueKey(import.id),
                                import: import,
                              ),
                          ],
                          AsyncError(:final error) => [note('$error')],
                          _ => const <Widget>[],
                        },
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// What shows of the export chosen: that it is being read, what is in it
  /// to tick, or why nothing could be made of it.
  List<Widget> _chosen(
    BuildContext context,
    BringIn bringIn,
    Widget Function(String text, {Color? color}) note,
  ) {
    final colors = ModuloColors.of(context);
    final theme = Theme.of(context);
    List<Widget> unread(ExportReading reading) => [
      for (final file in reading.unread)
        note('${file.name}: ${file.why}', color: colors.textMuted),
    ];
    switch (bringIn) {
      case NothingChosen() || ExportSent():
        return const [];
      case ReadingExport():
        return [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.lg, 0),
            child: Row(
              children: [
                const SmallSpinner(label: 'Reading'),
                const SizedBox(width: Space.md),
                ExcludeSemantics(
                  child: Text(
                    'Reading…',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ];
      case ReadFailed():
        return [note('That could not be read.')];
      case ExportRead(:final reading) when reading.service == null:
        return [
          note(
            'Nothing in that is an export from Spotify, Apple Music or '
            'YouTube Music.',
          ),
          ...unread(reading),
        ];
      case ExportRead(:final reading) when reading.isEmpty:
        return [
          note('${reading.service!.label}: nothing in it to import.'),
          ...unread(reading),
        ];
      case ExportRead(:final reading, :final parts):
        return [_ReadCard(reading: reading, parts: parts)];
      case SendingExport(:final reading, :final parts, :final progress):
        return [_ReadCard(reading: reading, parts: parts, sending: progress)];
      case SendFailed(:final reading, :final parts, :final error):
        return [_ReadCard(reading: reading, parts: parts, failed: error)];
    }
  }
}

/// An address on the web, in the accent: pressed, it is copied, since the
/// app opens nothing outside itself.
class _OutsideLink extends StatelessWidget {
  const _OutsideLink(this.address);

  final String address;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: 'Copy link',
      child: Semantics(
        link: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(Radii.cover),
          onTap: () async {
            final messenger = ScaffoldMessenger.of(context);
            await Clipboard.setData(ClipboardData(text: 'https://$address'));
            messenger
              ..hideCurrentSnackBar()
              ..showSnackBar(SnackBar(content: Text('Copied $address')));
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.xs),
            child: Text(
              address,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What was found in the export chosen, set apart: each part with a tick,
/// and the button that brings in what is ticked. While it is sent, how far
/// that has got; when sending failed, why, and the way to go on.
class _ReadCard extends ConsumerWidget {
  const _ReadCard({
    required this.reading,
    required this.parts,
    this.sending,
    this.failed,
  });

  final ExportReading reading;
  final Set<ExportPart> parts;
  final ImportProgress? sending;
  final Object? failed;

  /// The parts in the order they are shown.
  static const _order = [
    ExportPart.playlists,
    ExportPart.liked,
    ExportPart.albums,
    ExportPart.artists,
    ExportPart.plays,
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final controller = ref.read(bringInProvider.notifier);
    final files = controller.chosen;
    final file = switch (files) {
      [] => null,
      [final one] => one,
      _ => '${files.length} files',
    };
    final settled = sending == null;
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: colors.textSecondary,
    );

    (IconData, String, String?) words(ExportPart part) => switch (part) {
      ExportPart.playlists => (
        Icons.queue_music,
        _some(reading.playlists.length, 'playlist'),
        _some(reading.count(ImportedListKind.playlist), 'song'),
      ),
      ExportPart.liked => (
        Icons.favorite_border,
        _some(reading.liked, 'liked song'),
        null,
      ),
      ExportPart.albums => (
        Icons.album_outlined,
        _some(reading.albums, 'album'),
        null,
      ),
      ExportPart.artists => (
        Icons.person_outline,
        _some(reading.artists, 'artist'),
        null,
      ),
      ExportPart.plays => (
        Icons.headphones_outlined,
        _some(reading.plays.length, 'play'),
        switch ((reading.firstPlay, reading.lastPlay)) {
          (final first?, final last?) => _years(first, last),
          _ => null,
        },
      ),
    };

    final Widget foot;
    if (sending case final progress?) {
      foot = Row(
        children: [
          SmallSpinner(value: progress.fraction, label: 'Sending'),
          const SizedBox(width: Space.md),
          Expanded(
            child: ExcludeSemantics(child: Text('Sending…', style: quiet)),
          ),
        ],
      );
    } else if (failed case final error?) {
      foot = Row(
        children: [
          Expanded(
            child: Text(switch (error) {
              ServerUnreachableException() =>
                "The server can't be reached. What was sent is kept.",
              ServerException(:final message) => message,
              _ => 'Sending stopped part way.',
            }, style: quiet),
          ),
          const SizedBox(width: Space.md),
          FilledButton(
            onPressed: controller.send,
            child: const Text('Try again'),
          ),
        ],
      );
    } else {
      foot = Row(
        children: [
          Expanded(
            child: Text(
              'Only these are sent to your server. The file stays here.',
              style: quiet,
            ),
          ),
          const SizedBox(width: Space.md),
          FilledButton(
            onPressed: parts.isEmpty ? null : controller.send,
            child: const Text('Import'),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.sm, Space.lg, Space.sm, 0),
      child: Material(
        color: colors.raised,
        borderRadius: BorderRadius.circular(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, Space.xs, 0, Space.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: Space.lg, right: Space.sm),
                child: Row(
                  children: [
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          text: reading.service!.label,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          children: [
                            if (file != null)
                              TextSpan(text: ' · $file', style: quiet),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    TextButton(
                      // Another export, in place of this one.
                      onPressed: settled ? controller.choose : null,
                      child: const Text('Change'),
                    ),
                  ],
                ),
              ),
              for (final part in _order)
                if (reading.parts.contains(part))
                  _PartRow(
                    part: part,
                    words: words(part),
                    ticked: parts.contains(part),
                    // What is on its way is no longer chosen among.
                    onChanged: settled && failed == null
                        ? (ticked) => controller.setPart(part, bringIn: ticked)
                        : null,
                  ),
              for (final unread in reading.unread)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Space.lg,
                    Space.xs,
                    Space.lg,
                    0,
                  ),
                  child: Text(
                    '${unread.name}: ${unread.why}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textMuted,
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  Space.lg,
                  Space.sm,
                  Space.lg,
                  0,
                ),
                child: foot,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A part of an export: its tick, what it is and how much of it.
class _PartRow extends StatelessWidget {
  const _PartRow({
    required this.part,
    required this.words,
    required this.ticked,
    required this.onChanged,
  });

  final ExportPart part;

  /// Its icon, what there is of it, and what more is said at its end.
  final (IconData, String, String?) words;
  final bool ticked;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final (icon, label, more) = words;
    final onChanged = this.onChanged;
    return MergeSemantics(
      child: Semantics(
        checked: ticked,
        enabled: onChanged != null,
        child: InkWell(
          onTap: onChanged == null ? null : () => onChanged(!ticked),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.sm),
              child: Row(
                children: [
                  // The row is what is pressed; the box only shows it.
                  ExcludeSemantics(
                    child: IgnorePointer(
                      child: Checkbox(
                        value: ticked,
                        onChanged: onChanged == null ? null : (_) {},
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                  ),
                  const SizedBox(width: Space.xs),
                  Icon(icon, size: 18, color: colors.textSecondary),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Text(
                      label,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                        color: ticked ? null : colors.textMuted,
                      ),
                    ),
                  ),
                  if (more != null)
                    Padding(
                      padding: const EdgeInsets.only(right: Space.sm),
                      child: Text(
                        more,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Something brought in: whose export and when, and how far finding its
/// songs has got. While that goes on its lists show under it; once done it
/// folds to one line, which says what it brought and how much was not
/// found, and unfolds, where it is, to its lists and the way to remove it.
class _ImportBlock extends ConsumerWidget {
  const _ImportBlock({super.key, required this.import});

  final Import import;

  Future<void> _remove(BuildContext context, WidgetRef ref, String from) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove what came from $from?'),
        content: const Text(
          'Its plays go. The playlists, favorites, albums and follows it '
          'made stay yours.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: dangerButton(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(serverApiProvider).removeImport(import.id);
      if (context.mounted) ref.invalidate(recommendationsProvider);
    } on ServerException catch (error) {
      sayRefusal(messenger, error);
    }
    ref.invalidate(importsProvider);
  }

  /// What it brought, in a few words: its plays, or else its lists.
  String? get _brought {
    if ((import.plays, import.firstPlay, import.lastPlay)
        case (final count, final first?, final last?) when count > 0) {
      return '${_some(count, 'play')}, ${_years(first, last)}';
    }
    int of(ImportedListKind kind) => [
      for (final list in import.lists)
        if (list.kind == kind.wire) list,
    ].length;
    int in_(ImportedListKind kind) => [
      for (final list in import.lists)
        if (list.kind == kind.wire) list.items,
    ].fold(0, (sum, items) => sum + items);
    final playlists = of(ImportedListKind.playlist);
    if (playlists > 0) return _some(playlists, 'playlist');
    final liked = in_(ImportedListKind.liked);
    if (liked > 0) return _some(liked, 'liked song');
    final albums = in_(ImportedListKind.albums);
    if (albums > 0) return _some(albums, 'album');
    final artists = in_(ImportedListKind.artists);
    return artists > 0 ? _some(artists, 'artist') : null;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: colors.textSecondary,
    );
    final from = ExportService.named(import.service)?.label ?? import.service;
    final done = import.state == Import.done;
    final matching = import.state == Import.matching;
    final when = _day(import.createdAt, ref.read(clockProvider)());
    final brought = _brought;
    final songs = import.songs;
    final still = Motion.reduced(context);
    // What is still under way shows all it has; what is done, when asked.
    final folds = done && import.lists.isNotEmpty;
    final unfolded =
        !folds ||
        ref.watch(
          unfoldedImportsProvider.select((open) => open.contains(import.id)),
        );
    final missing = import.lists.fold(
      0,
      (sum, list) => sum + list.counts.missing,
    );

    final title = Text.rich(
      TextSpan(
        text: from,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
        children: [
          TextSpan(
            text: ['', when, if (done && brought != null) brought].join(' · '),
            style: quiet,
          ),
        ],
      ),
    );

    final head = InkWell(
      onTap: folds
          ? () => ref.read(unfoldedImportsProvider.notifier).toggle(import.id)
          : null,
      borderRadius: BorderRadius.circular(Radii.card),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm),
          child: Row(
            children: [
              Expanded(child: title),
              const SizedBox(width: Space.md),
              if (matching)
                Text(
                  'Finding songs · '
                  '${counted(songs.found + songs.missing)} of '
                  '${counted(songs.all)}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.textSecondary,
                  ),
                )
              // Still on its way, here or from another device.
              else if (!done)
                Text('Arriving', style: quiet)
              else if (!unfolded && missing > 0)
                Text('${counted(missing)} not found', style: quiet),
              if (folds) ...[
                const SizedBox(width: Space.xs),
                AnimatedRotation(
                  turns: unfolded ? 0.5 : 0,
                  duration: still ? Duration.zero : Motion.page,
                  curve: Motion.enter,
                  child: Icon(
                    Icons.expand_more,
                    size: 18,
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    final lists = !unfolded
        ? const SizedBox(width: double.infinity)
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final list in import.lists)
                _ListRow(
                  key: ValueKey('${import.id}/${list.id}'),
                  import: import,
                  list: list,
                ),
            ],
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm),
          child: Row(
            children: [
              Expanded(
                // Said as one thing, with whether it is unfolded.
                child: MergeSemantics(
                  child: Semantics(
                    button: folds ? true : null,
                    expanded: folds ? unfolded : null,
                    child: head,
                  ),
                ),
              ),
              // Not while its songs are being found: there is nothing to
              // remove it from yet but the middle of that.
              if (!matching && unfolded)
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: colors.textSecondary,
                  ),
                  onPressed: () => _remove(context, ref, from),
                  child: const Text('Remove'),
                ),
            ],
          ),
        ),
        if (still)
          lists
        else
          AnimatedSize(
            duration: Motion.page,
            curve: Motion.enter,
            alignment: Alignment.topCenter,
            child: lists,
          ),
      ],
    );
  }
}

/// A list of an import: its name, and how many of its things were found, or
/// while they are looked for, how far that has got. One with some not found
/// unfolds, where it is, into those, each with the way to look for it.
class _ListRow extends ConsumerWidget {
  const _ListRow({super.key, required this.import, required this.list});

  final Import import;
  final ImportedListStatus list;

  String get _key => '${import.id}/${list.id}';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final counts = list.counts;
    final settled = counts.waiting == 0 && import.state != Import.receiving;
    final opens = settled && counts.missing > 0;
    final unfolded =
        opens && ref.watch(unfoldedImportListProvider.select((k) => k == _key));
    final still = Motion.reduced(context);
    final name = _listName(list);
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: colors.textSecondary,
    );
    final looked = counts.found + counts.missing;

    final header = InkWell(
      onTap: opens
          ? () => ref.read(unfoldedImportListProvider.notifier).toggle(_key)
          : null,
      borderRadius: BorderRadius.circular(Radii.card),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm),
          child: Row(
            children: [
              SizedBox(
                width: 18,
                child: !settled
                    ? null
                    : opens
                    ? AnimatedRotation(
                        turns: unfolded ? 0.5 : 0,
                        duration: still ? Duration.zero : Motion.page,
                        curve: Motion.enter,
                        child: Icon(
                          Icons.expand_more,
                          size: 18,
                          color: colors.textSecondary,
                        ),
                      )
                    : Icon(
                        Icons.check,
                        size: 18,
                        color: theme.colorScheme.primary,
                        semanticLabel: 'All found',
                      ),
              ),
              const SizedBox(width: Space.md),
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: Space.md),
              if (!settled && list.items > 0) ...[
                ExcludeSemantics(child: _Bar(fraction: looked / list.items)),
                const SizedBox(width: Space.md),
              ],
              Text(
                '${counted(settled ? counts.found : looked)} of '
                '${counted(list.items)}',
                style: quiet?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: Space.sm),
            ],
          ),
        ),
      ),
    );

    final rest = !unfolded
        ? const SizedBox(width: double.infinity)
        : _Missing(import: import.id, list: list.id);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Said as one thing, with whether it is unfolded.
          MergeSemantics(
            child: Semantics(
              button: opens ? true : null,
              expanded: opens ? unfolded : null,
              child: header,
            ),
          ),
          if (still)
            rest
          else
            AnimatedSize(
              duration: Motion.page,
              curve: Motion.enter,
              alignment: Alignment.topCenter,
              child: rest,
            ),
        ],
      ),
    );
  }
}

/// How far along, as a thin bar.
class _Bar extends StatelessWidget {
  const _Bar({required this.fraction});

  final double fraction;

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    return SizedBox(
      width: 72,
      height: 4,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: ColoredBox(
          color: colors.selected,
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: fraction.clamp(0.0, 1.0),
            child: ColoredBox(color: Theme.of(context).colorScheme.primary),
          ),
        ),
      ),
    );
  }
}

/// What was not found of a list, by name, each with the way to look for it
/// in Search.
class _Missing extends ConsumerWidget {
  const _Missing({required this.import, required this.list});

  final String import;
  final String list;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final missing = ref.watch(
      missingOfImportProvider((import: import, list: list)),
    );
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: colors.textSecondary,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.sm + 18 + Space.md,
        0,
        Space.sm,
        Space.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Not found',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ),
          ...switch (missing) {
            AsyncData(:final value) => [
              for (final one in value) _MissingRow(one),
            ],
            AsyncError(:final error) => [
              Padding(
                padding: const EdgeInsets.only(top: Space.sm),
                child: Text('$error', style: quiet),
              ),
            ],
            _ => const [
              Padding(
                padding: EdgeInsets.only(top: Space.sm),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SmallSpinner(label: 'Looking'),
                ),
              ),
            ],
          },
        ],
      ),
    );
  }
}

/// A song, album or artist that was not found, with the button that looks
/// for it in Search.
class _MissingRow extends ConsumerWidget {
  const _MissingRow(this.missing);

  final MissingImport missing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    // An artist has only a name; a song known by nothing but its video,
    // nothing to show at all.
    final title = missing.title ?? missing.artist ?? 'Unnamed';
    final by = missing.title == null ? null : missing.artist;
    final words = [?missing.title, ?missing.artist].join(' ');
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (by != null && by.isNotEmpty)
                  Text(
                    by,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          if (words.isNotEmpty) ...[
            const SizedBox(width: Space.md),
            Tooltip(
              message: 'Look for it in Search',
              child: OutlinedButton(
                style: ButtonStyle(
                  minimumSize: const WidgetStatePropertyAll(Size(0, 30)),
                  padding: const WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: Space.md),
                  ),
                  tapTargetSize: MaterialTapTargetSize.padded,
                  visualDensity: VisualDensity.standard,
                  textStyle: WidgetStatePropertyAll(
                    theme.textTheme.labelMedium,
                  ),
                ),
                onPressed: () {
                  ref.read(searchProvider.notifier).submit(words);
                  goToSearch(ref);
                },
                child: const Text('Find'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
