import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/playback/playback_controller.dart';
import 'package:modulo/features/admin/admin_format.dart';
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
    final current = upgrade.current;
    final status = upgrade.status;
    final canChoose =
        upgrade.isAvailable && !upgrade.isBusy && upgrade.offers.isNotEmpty;
    final showOffers =
        _showOffers ??
        (upgrade.state == UpgradeState.failed ||
            upgrade.state == UpgradeState.stopped);
    final small = _smallButton(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Once upgraded, the last step says what from and what to.
        if (upgrade.state != UpgradeState.done)
          Text(
            current == null ? 'No audio yet.' : 'Now: ${current.description}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.textSecondary,
            ),
          ),
        if (status.state != null) UpgradeTimeline(upgrade: upgrade),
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
                    status.state == null ? 'Find better audio' : 'Look again',
                  ),
                  onPressed: _busy
                      ? null
                      : () => _ask((api) => api.requestTrackUpgrade(_trackId)),
                ),
              if (upgrade.offers.isNotEmpty)
                TextButton.icon(
                  style: small,
                  icon: Icon(
                    showOffers ? Icons.expand_less : Icons.expand_more,
                  ),
                  label: Text('Copies found (${upgrade.offers.length})'),
                  onPressed: () => setState(() => _showOffers = !showOffers),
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
  }
}

/// A copy's size as its source gives it, in millions of bytes: "42 MB",
/// "4.2 MB".
String megabytes(int size) =>
    '${(size / 1000000).toStringAsFixed(size < 10000000 ? 1 : 0)} MB';

/// How a step of an upgrade stands.
enum StepMark { done, current, ahead, failed }

/// One step of an upgrade, as its row on the Upgrades page shows it.
class UpgradeStepView {
  const UpgradeStepView({
    required this.title,
    required this.mark,
    this.details = const [],
    this.progress,
    this.tone,
  });

  final String title;
  final StepMark mark;

  /// Lines under the title.
  final List<String> details;

  /// How far along, for a bar under it.
  final double? progress;

  /// How the title is coloured, where not as its mark says.
  final UpgradeTone? tone;
}

/// The steps of an upgrade, from searching to putting the new audio in
/// place, each with how it stands.
List<UpgradeStepView> upgradeSteps(
  TrackUpgrade upgrade, {
  required DateTime now,
  required String Function(DateTime) timeOfDay,
}) {
  final status = upgrade.status;
  final stage = status.stage;
  final step = stage?.step;
  final state = status.state;
  final found = upgrade.offers.length;
  final searchedWords = switch (found) {
    0 => 'Searched · nothing found',
    1 => 'Searched · 1 copy found',
    _ => 'Searched · $found copies found',
  };
  final ended = !status.isBusy;
  final failed = state == UpgradeState.failed;
  final stopped = state == UpgradeState.stopped;
  // An upgrade that ended before a copy was fetched ended at the search. A
  // copy being fetched is marked chosen, and one given up on is listed.
  final fetched =
      upgrade.offers.any((offer) => offer.chosen) || status.tried.isNotEmpty;
  final endedAtSearch = ended && !fetched && state != UpgradeState.done;

  final search = switch (step) {
    UpgradeStep.waiting || UpgradeStep.searching => UpgradeStepView(
      title: stageWords(stage!).text,
      mark: StepMark.current,
      details: [
        if (step == UpgradeStep.waiting && status.requestedAt != null)
          'Asked ${formatAgo(status.requestedAt!, now)}',
      ],
    ),
    _ when endedAtSearch && (failed || stopped) => UpgradeStepView(
      title: stopped ? 'Stopped before a copy was fetched' : searchedWords,
      mark: StepMark.failed,
      details: [if (failed) ?status.error],
    ),
    _ => UpgradeStepView(title: searchedWords, mark: StepMark.done),
  };

  final UpgradeStepView download;
  if (step == UpgradeStep.waiting || step == UpgradeStep.searching) {
    download = const UpgradeStepView(title: 'Download', mark: StepMark.ahead);
  } else if (step == UpgradeStep.found) {
    download = UpgradeStepView(
      title: stageWords(stage!).text,
      mark: StepMark.current,
      tone: UpgradeTone.waiting,
    );
  } else if (step == UpgradeStep.fetching) {
    final copy = stage!.copy;
    final transfer = stage.transfer;
    final words = stageWords(stage);
    download = UpgradeStepView(
      title: words.text,
      mark: StepMark.current,
      tone: words.tone,
      progress: transfer?.fraction,
      details: [
        if (copy != null)
          [
            ?copy.quality,
            if (copy.sizeBytes case final size?) megabytes(size),
          ].join(' · '),
        if (copy != null) [copy.sourceName, ?copy.detail].join(': '),
        if (transfer?.peers case final peers? when peers > 0)
          peers == 1 ? '1 sharing it' : '$peers sharing it',
        if (stage.attempts case final attempts? when attempts > 1)
          'Copy ${stage.attempt ?? 1} of up to $attempts',
        if (stage.since case final since?)
          'For ${formatSpan(now.difference(since))}',
        if (stage.givesUpAt case final at?) 'Gives up at ${timeOfDay(at)}',
      ],
    );
  } else if (step == UpgradeStep.checking || state == UpgradeState.done) {
    download = const UpgradeStepView(title: 'Downloaded', mark: StepMark.done);
  } else if (endedAtSearch) {
    download = const UpgradeStepView(title: 'Download', mark: StepMark.ahead);
  } else {
    download = UpgradeStepView(
      title: stopped
          ? 'Stopped while downloading'
          : 'No copy turned out better',
      mark: StepMark.failed,
      details: [if (failed) ?status.error],
    );
  }

  final audioNow = upgrade.current?.description;
  final replace = switch (state) {
    _ when step == UpgradeStep.checking => const UpgradeStepView(
      title: 'Checking and putting it in place…',
      mark: StepMark.current,
    ),
    UpgradeState.done => UpgradeStepView(
      title: 'Upgraded',
      mark: StepMark.done,
      tone: UpgradeTone.done,
      details: [
        switch ((status.replaced, audioNow)) {
          (final before?, final after?) => '$before → $after',
          (null, final after?) => 'Now $after',
          _ => 'The track has new audio',
        },
        if (status.finishedAt case final at?) formatAgo(at, now),
      ],
    ),
    _ => const UpgradeStepView(
      title: 'Check and put in place',
      mark: StepMark.ahead,
    ),
  };
  return [search, download, replace];
}

/// An upgrade's steps so far, each in a line: what was done, the copy being
/// fetched, how it ended, and the copies given up on and why. A step not
/// reached yet is not listed, and the one under way is not named again
/// where the row over it already says so: only what there is to add.
class UpgradeTimeline extends ConsumerWidget {
  const UpgradeTimeline({super.key, required this.upgrade});

  final TrackUpgrade upgrade;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final localizations = MaterialLocalizations.of(context);
    final steps = upgradeSteps(
      upgrade,
      now: ref.read(clockProvider)(),
      timeOfDay: (at) => localizations.formatTimeOfDay(
        TimeOfDay.fromDateTime(at),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      ),
    );
    final small = theme.textTheme.bodySmall;
    final quiet = small?.copyWith(color: colors.textSecondary);

    Widget line(Widget mark, List<InlineSpan> words) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Level with the first line of what it marks.
          SizedBox(width: 16, height: 18, child: Center(child: mark)),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Text.rich(
              TextSpan(children: words),
              style: quiet,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final step in steps)
          if (step.mark != StepMark.ahead)
            switch (step) {
              // Under way: the row says what; this, the rest.
              UpgradeStepView(mark: StepMark.current) =>
                step.details.isEmpty
                    ? const SizedBox.shrink()
                    : line(
                        step.progress == null
                            ? WaitingMark(
                                color: theme.colorScheme.primary,
                                size: 12,
                              )
                            : SmallSpinner(size: 12, value: step.progress),
                        [TextSpan(text: step.details.join(' · '))],
                      ),
              UpgradeStepView(mark: StepMark.failed) => line(
                Icon(
                  Icons.error_outline,
                  size: 14,
                  color: theme.colorScheme.error,
                ),
                [
                  TextSpan(
                    text: step.title,
                    style: small?.copyWith(color: theme.colorScheme.error),
                  ),
                  // Why, unless the copies given up on, listed next, say.
                  if (step.details.isNotEmpty && upgrade.status.tried.isEmpty)
                    TextSpan(text: ' · ${step.details.join(' · ')}'),
                ],
              ),
              // Better audio arrived: the row says so; this, from what.
              UpgradeStepView(tone: UpgradeTone.done) => line(
                Icon(Icons.check, size: 14, color: theme.colorScheme.primary),
                [TextSpan(text: step.details.join(' · '))],
              ),
              _ => line(
                Icon(Icons.check, size: 14, color: colors.textSecondary),
                [
                  TextSpan(text: [step.title, ...step.details].join(' · ')),
                ],
              ),
            },
        for (final copy in upgrade.status.tried)
          line(Icon(Icons.close, size: 14, color: colors.textMuted), [
            TextSpan(
              text: [copy.copy.sourceName, ?copy.copy.quality].join(' · '),
              style: small,
            ),
            TextSpan(text: ': ${copy.reason}'),
          ]),
      ],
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
