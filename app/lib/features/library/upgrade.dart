import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';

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

/// Which of an album's tracks are being upgraded. Asks again while any is.
final albumUpgradeProvider = FutureProvider.autoDispose
    .family<AlbumFetch, String>((ref, albumId) async {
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
  ref.invalidate(albumUpgradeProvider(album.album.id));
}

/// Shows what audio a track has, and lets better be looked for or chosen.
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
    ref.invalidate(trackUpgradeProvider(_trackId));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: switch (upgrade) {
          AsyncData(:final value) => _content(theme, value),
          AsyncError(:final error) => Padding(
            padding: const EdgeInsets.all(24),
            child: Text('$error'),
          ),
          _ => const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          ),
        },
      ),
    );
  }

  Widget _content(ThemeData theme, TrackUpgrade upgrade) {
    final current = upgrade.current;
    final status = switch (upgrade.state) {
      UpgradeState.queued => 'Waiting its turn to be looked for.',
      UpgradeState.running =>
        upgrade.offers.isEmpty
            ? 'Looking for better audio.'
            : 'Fetching the best of what was found. This can take a while.',
      UpgradeState.done => 'Done: the track has the audio chosen below.',
      UpgradeState.failed => upgrade.error ?? 'No better audio was found.',
      null => null,
    };
    final canChoose =
        upgrade.isAvailable && !upgrade.isBusy && upgrade.offers.isNotEmpty;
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
        if (status != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              if (upgrade.isBusy) ...[
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  status,
                  style: upgrade.state == UpgradeState.failed
                      ? TextStyle(color: theme.colorScheme.error)
                      : null,
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        if (!upgrade.isAvailable)
          Text(
            'This server has nowhere to look for better audio. An '
            'administrator can turn on Soulseek or Prowlarr in Settings.',
            style: theme.textTheme.bodySmall,
          )
        else if (!upgrade.isBusy)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              icon: const Icon(Icons.high_quality),
              label: Text(
                upgrade.state == null ? 'Find better audio' : 'Look again',
              ),
              onPressed: _busy
                  ? null
                  : () => _ask((api) => api.requestTrackUpgrade(_trackId)),
            ),
          ),
        if (upgrade.offers.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('What was found', style: theme.textTheme.titleSmall),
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
      if (size != null)
        '${(size / 1000000).toStringAsFixed(size < 10000000 ? 1 : 0)} MB',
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
