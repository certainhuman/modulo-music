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
import 'package:modulo/widgets/skeleton.dart';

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

/// Asks the server to look for better audio for every track of an album.
Future<void> upgradeAlbum(
  BuildContext context,
  WidgetRef ref,
  AlbumDetail album,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref.read(serverApiProvider).requestAlbumUpgrade(album.album.id);
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'Looking for better audio for the album. This can take a while.',
        ),
      ),
    );
  } on ServerException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(error.message)));
  }
  ref
    ..invalidate(albumUpgradeProvider(album.album.id))
    ..invalidate(upgradesProvider);
}

/// Shows what audio a track has and how looking for better is going, and
/// lets better be looked for or chosen, or the looking stopped.
Future<void> showUpgradeSheet(BuildContext context, ListedTrack listed) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => UpgradeSheet(listed: listed),
    );

class UpgradeSheet extends ConsumerStatefulWidget {
  const UpgradeSheet({super.key, required this.listed});

  final ListedTrack listed;

  @override
  ConsumerState<UpgradeSheet> createState() => _UpgradeSheetState();
}

class _UpgradeSheetState extends ConsumerState<UpgradeSheet> {
  bool _busy = false;

  /// Whether the copies the sources offered are shown, once someone has
  /// said. Until then they are once an upgrade ended without better audio,
  /// when one of them might be chosen instead.
  bool? _showOffers;

  String get _trackId => widget.listed.track.id;

  Future<void> _ask(Future<void> Function(ServerApi api) request) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await request(ref.read(serverApiProvider));
    } on ServerException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    ref
      ..invalidate(trackUpgradeProvider(_trackId))
      ..invalidate(upgradesProvider);
    if (widget.listed.album case final album?) {
      ref.invalidate(albumUpgradeProvider(album.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    // When an upgrade lands, the album shown behind has new audio.
    ref.listen(trackUpgradeProvider(_trackId), (before, now) {
      final was = before?.value?.state;
      final is_ = now.value?.state;
      final album = widget.listed.album;
      if (was != is_ && is_ == UpgradeState.done && album != null) {
        ref.invalidate(albumProvider(album.id));
      }
    });
    final upgrade = ref.watch(trackUpgradeProvider(_trackId));
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: switch (upgrade) {
          AsyncData(:final value) => _content(context, value),
          AsyncError(:final error) => Padding(
            padding: const EdgeInsets.all(24),
            child: Text('$error'),
          ),
          _ => const Padding(
            padding: EdgeInsets.only(bottom: 24),
            child: SkeletonRows(count: 3),
          ),
        },
      ),
    );
  }

  Widget _content(BuildContext context, TrackUpgrade upgrade) {
    final theme = Theme.of(context);
    final current = upgrade.current;
    final status = upgrade.status;
    final canChoose =
        upgrade.isAvailable && !upgrade.isBusy && upgrade.offers.isNotEmpty;
    final showOffers =
        _showOffers ??
        (upgrade.state == UpgradeState.failed ||
            upgrade.state == UpgradeState.stopped);
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        Text(widget.listed.track.title, style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          current == null ? 'No audio yet.' : 'Now: ${current.description}',
          style: theme.textTheme.bodyMedium,
        ),
        if (status.state != null) ...[
          const SizedBox(height: Space.md),
          UpgradeTimeline(upgrade: upgrade),
        ],
        const SizedBox(height: Space.md),
        if (!upgrade.isAvailable && !upgrade.isBusy)
          Text(
            'This server has nowhere to look for better audio. An '
            'administrator can turn on Soulseek or Prowlarr in Administration.',
            style: theme.textTheme.bodySmall,
          )
        else
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              if (upgrade.isBusy && status.canStop)
                OutlinedButton.icon(
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('Stop'),
                  onPressed: _busy
                      ? null
                      : () => _ask((api) => api.stopUpgrade(_trackId)),
                )
              else if (!upgrade.isBusy)
                FilledButton.icon(
                  icon: const Icon(Icons.high_quality),
                  label: Text(
                    status.state == null ? 'Find better audio' : 'Look again',
                  ),
                  onPressed: _busy
                      ? null
                      : () => _ask((api) => api.requestTrackUpgrade(_trackId)),
                ),
              if (upgrade.offers.isNotEmpty)
                TextButton.icon(
                  icon: Icon(
                    showOffers ? Icons.expand_less : Icons.expand_more,
                  ),
                  label: Text('Copies found (${upgrade.offers.length})'),
                  onPressed: () => setState(() => _showOffers = !showOffers),
                ),
            ],
          ),
        if (showOffers && upgrade.offers.isNotEmpty) ...[
          const SizedBox(height: Space.sm),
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

/// One step of an upgrade, as its sheet shows it.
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
/// place, each with how it stands: what the sheet shows.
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
        if (copy != null) ['From ${copy.sourceName}', ?copy.detail].join(': '),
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

/// An upgrade's steps one under another, the one under way marked, then
/// the copies given up on and why.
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
    final tried = upgrade.status.tried;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final step in steps)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.xs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox.square(
                  dimension: 20,
                  child: switch (step.mark) {
                    StepMark.current => SmallSpinner(
                      size: 18,
                      value: step.progress,
                    ),
                    StepMark.done => Icon(
                      Icons.check_circle_outline,
                      size: 20,
                      color: colors.textSecondary,
                    ),
                    StepMark.failed => Icon(
                      Icons.error_outline,
                      size: 20,
                      color: theme.colorScheme.error,
                    ),
                    StepMark.ahead => Icon(
                      Icons.radio_button_unchecked,
                      size: 20,
                      color: colors.textMuted,
                    ),
                  },
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        step.title,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: switch (step.mark) {
                            StepMark.ahead => colors.textMuted,
                            StepMark.failed => theme.colorScheme.error,
                            _ when step.tone != null => upgradeToneColor(
                              context,
                              step.tone!,
                            ),
                            _ => null,
                          },
                        ),
                      ),
                      for (final detail in step.details)
                        Text(
                          detail,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      if (step.progress case final progress?)
                        Padding(
                          padding: const EdgeInsets.only(top: Space.xs),
                          child: LinearProgressIndicator(
                            value: progress,
                            minHeight: 4,
                            borderRadius: BorderRadius.circular(Radii.pill),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        if (tried.isNotEmpty) ...[
          const SizedBox(height: Space.sm),
          Text('Copies given up on', style: theme.textTheme.titleSmall),
          for (final copy in tried)
            Padding(
              padding: const EdgeInsets.only(top: Space.xs),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: [
                        copy.copy.sourceName,
                        ?copy.copy.quality,
                      ].join(' · '),
                      style: theme.textTheme.bodySmall,
                    ),
                    TextSpan(
                      text: ': ${copy.reason}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _OfferTile extends StatelessWidget {
  const _OfferTile({required this.offer, required this.onChoose});

  final UpgradeOffer offer;
  final VoidCallback? onChoose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = offer.sizeBytes;
    final facts = [
      offer.sourceName,
      ?offer.quality,
      if (size != null) megabytes(size),
      ?offer.detail,
    ];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        offer.chosen ? Icons.check_circle : Icons.music_note_outlined,
        color: offer.chosen ? theme.colorScheme.primary : null,
        semanticLabel: offer.chosen ? 'Chosen' : null,
      ),
      title: Text(offer.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [...facts, if (!offer.better) 'not better than now'].join(' · '),
      ),
      trailing: onChoose == null
          ? null
          : TextButton(onPressed: onChoose, child: const Text('Use this one')),
    );
  }
}
