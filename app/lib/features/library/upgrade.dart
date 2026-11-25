import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/features/admin/admin_format.dart';
import 'package:modulo/features/upgrades/upgrade_parts.dart';
import 'package:modulo/features/upgrades/upgrade_words.dart';
import 'package:modulo/features/upgrades/upgrades.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';

/// How often the server is asked how an upgrade is going, while one is.
const upgradePollInterval = Duration(seconds: 3);

/// Where looking for better audio for a track stands. Asks again every
/// [upgradePollInterval] while the server is at it, and stops when it is
/// done or nothing watches.
final trackUpgradeProvider = FutureProvider.autoDispose
    .family<TrackUpgrade, String>((ref, trackId) async {
      final upgrade = await ref.watch(serverApiProvider).trackUpgrade(trackId);
      if (upgrade.isBusy && ref.mounted) {
        final timer = Timer(upgradePollInterval, ref.invalidateSelf);
        ref.onDispose(timer.cancel);
      }
      return upgrade;
    });

/// Which of an album's tracks are being upgraded, and where each has got
/// to. Asks again while any is.
final albumUpgradeProvider = FutureProvider.autoDispose
    .family<AlbumUpgrade, String>((ref, albumId) async {
      final upgrade = await ref.watch(serverApiProvider).albumUpgrade(albumId);
      if (upgrade.waiting > 0 && ref.mounted) {
        final timer = Timer(upgradePollInterval, ref.invalidateSelf);
        ref.onDispose(timer.cancel);
      }
      return upgrade;
    });

//// What is said where the server has no source of better audio turned on.
const nowhereToLook =
    'This server has nowhere to look for better audio. An administrator can '
    'turn on Soulseek or Prowlarr in Administration.';

/// Why the server would not, as the app puts it.
String _refusal(ServerException error) =>
    error.code == 'upgrades_disabled' ? nowhereToLook : error.message;

/// Has everything that follows upgrades ask the server again: the track's
/// own, its album's, and the signed-in person's list of them.
void _upgradesChanged(ProviderContainer container, ListedTrack listed) {
  container
    ..invalidate(trackUpgradeProvider(listed.track.id))
    ..invalidate(upgradesProvider);
  if (listed.album case final album?) {
    container.invalidate(albumUpgradeProvider(album.id));
  }
}

/// Asks the server to look for better audio for a track, there and then.
/// How it goes is said where the track is listed, on the line by the
/// player and on the Upgrades page; only a refusal is said here.
Future<void> upgradeTrack(BuildContext context, ListedTrack listed) async {
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  try {
    await container
        .read(serverApiProvider)
        .requestTrackUpgrade(listed.track.id);
  } on ServerException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(_refusal(error))));
  }
  _upgradesChanged(container, listed);
}

/// Asks the server to look for better audio for every track of an album.
/// Each of its rows then says where it is in line.
Future<void> upgradeAlbum(BuildContext context, AlbumDetail album) async {
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  try {
    await container.read(serverApiProvider).requestAlbumUpgrade(album.album.id);
  } on ServerException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(_refusal(error))));
  }
  container
    ..invalidate(albumUpgradeProvider(album.album.id))
    ..invalidate(upgradesProvider);
}

/// What audio a track has and how looking for better is going, step by
/// step, with a way to stop it, to look again, and to choose among the
/// copies the sources offered: what a track's row on the Upgrades page
/// unfolds into.
class UpgradeDetail extends ConsumerStatefulWidget {
  const UpgradeDetail({super.key, required this.listed});

  final ListedTrack listed;

  @override
  ConsumerState<UpgradeDetail> createState() => _UpgradeDetailState();
}

class _UpgradeDetailState extends ConsumerState<UpgradeDetail> {
  bool _busy = false;

  /// Whether the copies the sources offered are shown, once someone has
  /// said. Until then they are once an upgrade ended without better audio,
  /// when one of them might be chosen instead.
  bool? _showOffers;

  String get _trackId => widget.listed.track.id;

  Future<void> _ask(Future<void> Function(ServerApi api) request) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await request(container.read(serverApiProvider));
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(_refusal(error))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    _upgradesChanged(container, widget.listed);
  }

  @override
  Widget build(BuildContext context) {
    // When an upgrade lands, its album, if open under this, has new audio.
    ref.listen(trackUpgradeProvider(_trackId), (before, now) {
      final was = before?.value?.state;
      final is_ = now.value?.state;
      final album = widget.listed.album;
      if (was != is_ && is_ == UpgradeState.done && album != null) {
        ref.invalidate(albumProvider(album.id));
      }
    });
    final upgrade = ref.watch(trackUpgradeProvider(_trackId));
    return switch (upgrade) {
      AsyncValue(:final value?) => _content(context, value),
      AsyncError(:final error) => Text(
        '$error',
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
      _ => Align(
        alignment: AlignmentDirectional.centerStart,
        child: WaitingMark(
          color: Theme.of(context).colorScheme.primary,
          label: 'Finding out how it is going',
        ),
      ),
    };
  }

  Widget _content(BuildContext context, TrackUpgrade upgrade) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final status = upgrade.status;
    final canChoose =
        upgrade.isAvailable && !upgrade.isBusy && upgrade.offers.isNotEmpty;
    final showOffers =
        _showOffers ??
        (upgrade.state == UpgradeState.failed ||
            upgrade.state == UpgradeState.stopped);
    final small = _smallButton(context);
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: colors.textSecondary,
    );
    final now = ref.read(clockProvider)();
    final facts = upgradeFacts(upgrade, now: now);
    // Why it ended without better audio: said once, by the copies given
    // up on where there were any.
    final tried = upgrade.isBusy ? const <UpgradeTried>[] : status.tried;
    final why = status.state == UpgradeState.failed && tried.isEmpty
        ? status.error
        : null;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Narrow, the row over this has only its mark, so this says where
        // it has got to in words; wide, the row says it beside the mark.
        final narrow = constraints.maxWidth < upgradeWordsFrom;
        final words = narrow
            ? upgradeWords(status, now: now, quietToo: true)
            : null;
        final factsText = facts == null
            ? null
            : Text(
                facts,
                style: quiet,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (status.state != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Row(
                  children: [
                    UpgradeStepStrip(marks: upgradeStepMarks(upgrade)),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: words != null
                          ? Text(
                              // Once upgraded, the facts say to what.
                              status.state == UpgradeState.done
                                  ? 'Upgraded'
                                  : words.text,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: upgradeToneColor(context, words.tone),
                              ),
                            )
                          : factsText ?? const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            if (words != null || status.state == null) ?factsText,
            if (why != null)
              Text(
                why,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            for (final copy in tried)
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: [
                        copy.copy.sourceName,
                        ?copy.copy.quality,
                      ].join(' · '),
                      style: theme.textTheme.bodySmall,
                    ),
                    TextSpan(text: ': ${copy.reason}'),
                  ],
                ),
                style: quiet,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            if (!upgrade.isAvailable && !upgrade.isBusy)
              Padding(
                padding: const EdgeInsets.only(top: Space.xs),
                child: Text(nowhereToLook, style: theme.textTheme.bodySmall),
              )
            else
              Wrap(
                spacing: Space.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (upgrade.isBusy && status.canStop)
                    OutlinedButton.icon(
                      style: small,
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: const Text('Stop'),
                      onPressed: _busy
                          ? null
                          : () => _ask((api) => api.stopUpgrade(_trackId)),
                    )
                  else if (!upgrade.isBusy)
                    FilledButton.tonalIcon(
                      style: small,
                      icon: const Icon(Icons.refresh),
                      label: Text(
                        status.state == null
                            ? 'Find better audio'
                            : 'Look again',
                      ),
                      onPressed: _busy
                          ? null
                          : () => _ask(
                              (api) => api.requestTrackUpgrade(_trackId),
                            ),
                    ),
                  if (upgrade.offers.isNotEmpty)
                    TextButton.icon(
                      style: small,
                      icon: Icon(
                        showOffers ? Icons.expand_less : Icons.expand_more,
                      ),
                      label: Text('Copies · ${upgrade.offers.length}'),
                      onPressed: () =>
                          setState(() => _showOffers = !showOffers),
                    ),
                ],
              ),
            if (showOffers)
              for (final offer in upgrade.offers)
                _OfferTile(
                  offer: offer,
                  onChoose: canChoose && !offer.chosen && !_busy
                      ? () => _ask(
                          (api) => api.chooseUpgrade(
                            _trackId,
                            source: offer.source,
                            offerId: offer.id,
                          ),
                        )
                      : null,
                ),
          ],
        );
      },
    );
  }
}

/// A copy's size as its source gives it, in millions of bytes: "42 MB",
/// "4.2 MB".
String megabytes(int size) =>
    '${(size / 1000000).toStringAsFixed(size < 10000000 ? 1 : 0)} MB';

/// How wide an unfolded upgrade is from which the row over it says in
/// words where it has got to, beside its mark.
const upgradeWordsFrom = 420.0;

/// How a step of an upgrade stands.
enum StepMark { done, current, ahead, failed }

/// How each of an upgrade's three steps stands: searching, downloading, and
/// checking and putting the new audio in place.
List<StepMark> upgradeStepMarks(TrackUpgrade upgrade) {
  final status = upgrade.status;
  if (status.isBusy) {
    return switch (status.stage?.step) {
      null || UpgradeStep.waiting || UpgradeStep.searching => const [
        StepMark.current,
        StepMark.ahead,
        StepMark.ahead,
      ],
      UpgradeStep.found || UpgradeStep.fetching => const [
        StepMark.done,
        StepMark.current,
        StepMark.ahead,
      ],
      UpgradeStep.checking => const [
        StepMark.done,
        StepMark.done,
        StepMark.current,
      ],
    };
  }
  if (status.state == UpgradeState.done) {
    return const [StepMark.done, StepMark.done, StepMark.done];
  }
  // It ended at the search unless a copy was fetched: one being fetched is
  // marked chosen, and one given up on is listed.
  final fetched =
      upgrade.offers.any((offer) => offer.chosen) || status.tried.isNotEmpty;
  return fetched
      ? const [StepMark.done, StepMark.failed, StepMark.ahead]
      : const [StepMark.failed, StepMark.ahead, StepMark.ahead];
}

/// What an unfolded upgrade says of the audio, in a line: the copy on its
/// way, as "FLAC · 24-bit, 96 kHz · 42 MB · Soulseek", or once done what it
/// replaced and when. Not the audio the track has otherwise: `null` while
/// there is nothing more to say.
String? upgradeFacts(TrackUpgrade upgrade, {required DateTime now}) {
  final status = upgrade.status;
  final stage = status.isBusy ? status.stage : null;
  final copy = stage?.copy;
  if (status.state == UpgradeState.done) {
    final facts = [
      if ((status.replaced, upgrade.current?.description) case (
        final before?,
        final after?,
      ))
        '$before → $after',
      if (status.finishedAt case final at?) formatAgo(at, now),
    ];
    return facts.isEmpty ? null : facts.join(' · ');
  }
  if (copy != null) {
    final attempt = stage!.attempt ?? 1;
    return [
      copy.quality ?? copy.title,
      if (copy.sizeBytes case final size?) megabytes(size),
      copy.sourceName,
      if (attempt > 1)
        switch (stage.attempts) {
          final attempts? => 'copy $attempt of $attempts',
          null => 'copy $attempt',
        },
    ].join(' · ');
  }
  return null;
}

/// An upgrade's three steps as a row of icons, each coloured by how it
/// stands: searching, downloading, then checking and putting it in place.
/// Only for the eye: the words beside it, or the row's mark, say it.
class UpgradeStepStrip extends StatelessWidget {
  const UpgradeStepStrip({super.key, required this.marks});

  final List<StepMark> marks;

  static const _icons = [Icons.search, Icons.arrow_downward, Icons.graphic_eq];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    Color colour(StepMark mark) => switch (mark) {
      StepMark.done => colors.textSecondary,
      StepMark.current => theme.colorScheme.primary,
      StepMark.ahead => colors.textMuted.withValues(alpha: 0.5),
      StepMark.failed => theme.colorScheme.error,
    };
    final join = SizedBox(
      width: 10,
      height: 1,
      child: ColoredBox(color: colors.textMuted.withValues(alpha: 0.4)),
    );
    return ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, mark) in marks.indexed) ...[
            if (index > 0) ...[
              const SizedBox(width: 3),
              join,
              const SizedBox(width: 3),
            ],
            Icon(_icons[index], size: 15, color: colour(mark)),
          ],
        ],
      ),
    );
  }
}

/// A copy a source offered, in a line or two: what it is called, then what
/// it is and who has it.
class _OfferTile extends StatelessWidget {
  const _OfferTile({required this.offer, required this.onChoose});

  final UpgradeOffer offer;
  final VoidCallback? onChoose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final size = offer.sizeBytes;
    final facts = [
      offer.sourceName,
      ?offer.quality,
      if (size != null) megabytes(size),
      ?offer.detail,
      if (!offer.better) 'not better than now',
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 16,
            child: offer.chosen
                ? Icon(
                    Icons.check_circle,
                    size: 14,
                    color: theme.colorScheme.primary,
                    semanticLabel: 'Chosen',
                  )
                : null,
          ),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  offer.title,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  facts.join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.textSecondary,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (onChoose != null) ...[
            const SizedBox(width: Space.sm),
            Tooltip(
              message: 'Use this one',
              child: OutlinedButton(
                style: _smallButton(context),
                onPressed: onChoose,
                child: const Text('Use'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A button as small as the lines it is among, and still as high to press
/// as a thumb needs.
ButtonStyle _smallButton(BuildContext context) => ButtonStyle(
  minimumSize: const WidgetStatePropertyAll(Size(0, 30)),
  padding: const WidgetStatePropertyAll(
    EdgeInsets.symmetric(horizontal: Space.md),
  ),
  tapTargetSize: MaterialTapTargetSize.padded,
  visualDensity: VisualDensity.standard,
  textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.labelMedium),
  iconSize: const WidgetStatePropertyAll(16),
);
