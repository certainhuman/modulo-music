import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/admin/accounts_section.dart';
import 'package:modulo/features/admin/admin_providers.dart';
import 'package:modulo/features/admin/admin_widgets.dart';
import 'package:modulo/features/admin/attention.dart';
import 'package:modulo/features/admin/cache_card.dart';
import 'package:modulo/features/admin/contact_card.dart';
import 'package:modulo/features/admin/public_address_card.dart';
import 'package:modulo/features/admin/fetches_card.dart';
import 'package:modulo/features/admin/library_card.dart';
import 'package:modulo/features/admin/metadata_section.dart';
import 'package:modulo/features/admin/server_card.dart';
import 'package:modulo/features/admin/sources_section.dart';
import 'package:modulo/features/admin/storage_card.dart';
import 'package:modulo/features/settings/settings_group.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/server/admin_models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/empty_state.dart';
import 'package:modulo/widgets/settling_width.dart';

/// Administration: how the server is, who can use it, and where its audio
/// comes from. For administrators, and nobody else is shown any of it.
class AdminPage extends ConsumerWidget {
  const AdminPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAdmin = ref.watch(
      sessionProvider.select((session) => session.value?.user.isAdmin ?? false),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageTopBar(),
        Expanded(
          child: isAdmin
              ? const _Dashboard()
              : const StateMessage(
                  icon: Icons.admin_panel_settings_outlined,
                  title: 'For administrators',
                  message:
                      'An administrator of this server can make your account '
                      'one.',
                ),
        ),
      ],
    );
  }
}

class _Dashboard extends ConsumerStatefulWidget {
  const _Dashboard();

  /// The page width from which the cards stand in two columns.
  static const twoColumnsFrom = 720.0;

  @override
  ConsumerState<_Dashboard> createState() => _DashboardState();
}

class _DashboardState extends ConsumerState<_Dashboard> {
  /// How often what changes from moment to moment is asked for again.
  static const _every = Duration(seconds: 5);

  /// And of those times, how often the rest is: once a minute.
  static const _restEvery = 12;

  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  int _ticks = 0;

  /// Whether the page can be seen, under nothing that covers it.
  bool _onScreen = false;

  /// Whether the whole app is out of sight.
  bool _hidden = false;
  bool _hasRun = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: () {
        _hidden = true;
        _follow();
      },
      onShow: () {
        _hidden = false;
        _follow();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _onScreen = TickerMode.valuesOf(context).enabled;
    _follow();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  /// Keeps the page up to date while it can be seen, and only then.
  void _follow() {
    final running = _timer != null;
    final wanted = _onScreen && !_hidden;
    if (running == wanted) return;
    if (!wanted) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _ticks = 0;
    _timer = Timer.periodic(_every, (_) => _tick());
    // Opening loads it all. Coming back to it, all of it may be old.
    if (_hasRun) {
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          if (mounted) _refreshAll();
        })
        ..ensureVisualUpdate();
    }
    _hasRun = true;
  }

  void _tick() {
    // Finding the server again is the connection monitor's.
    if (!ref.read(onlineProvider)) return;
    _ticks++;
    if (!ref.read(adminStatusProvider).isLoading) {
      ref.invalidate(adminStatusProvider);
    }
    if (_ticks % _restEvery != 0) return;
    // Asking again while an answer is on its way would lose that answer.
    if (!ref.read(adminFailuresProvider).isLoading) {
      ref.invalidate(adminFailuresProvider);
    }
    if (!ref.read(adminAccountsProvider).isLoading) {
      ref.invalidate(adminAccountsProvider);
    }
    if (!ref.read(adminStorageProvider).isLoading) {
      ref.invalidate(adminStorageProvider);
    }
    if (!ref.read(adminToolsProvider).isLoading) {
      ref.invalidate(adminToolsProvider);
    }
  }

  void _refreshAll() {
    ref
      ..invalidate(adminStatusProvider)
      ..invalidate(adminFailuresProvider)
      ..invalidate(adminAccountsProvider)
      ..invalidate(adminStorageProvider)
      ..invalidate(adminToolsProvider)
      ..invalidate(sourcesProvider)
      ..invalidate(metadataServicesProvider)
      ..invalidate(adminContactProvider);
  }

  void _listen() {
    ref.listen(adminStatusProvider, (_, next) {
      // Made no longer an administrator since the app last asked who this
      // is: asking again puts the page away.
      if (next.error case ServerException(code: 'forbidden')) {
        unawaited(ref.read(sessionProvider.notifier).refreshUser());
      }
    });
    // Back from being offline, any of it may be old or missing.
    ref.listen(onlineProvider, (_, online) {
      if (online && _timer != null) _refreshAll();
    });
    // A queue that moved may have left a failure behind.
    ref.listen(
      adminStatusProvider.select(
        (status) => (status.value?.fill, status.value?.upgrade),
      ),
      (before, after) {
        if (before?.$1 != null && before != after) {
          ref.invalidate(adminFailuresProvider);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    _listen();
    final theme = Theme.of(context);
    final status = ref.watch(adminStatusProvider);
    return LayoutBuilder(
      builder: (context, constraints) {
        final two =
            settledWidth(context, constraints.maxWidth) >=
            _Dashboard.twoColumnsFrom;
        const server = [
          ServerCard(),
          LibraryCard(),
          FetchesCard(),
          StorageCard(),
          CacheCard(),
        ];
        const people = [
          AccountsSection(),
          SourcesSection(),
          MetadataSection(),
          ContactCard(),
          PublicAddressCard(),
        ];
        return ListView(
          padding: const EdgeInsets.only(bottom: Space.xxl),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: two ? 1200 : 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        Space.lg + Space.xs,
                        0,
                        Space.lg,
                        0,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                'Administration',
                                style: theme.textTheme.headlineMedium,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Refresh',
                            icon: const Icon(Icons.refresh),
                            onPressed: _refreshAll,
                          ),
                        ],
                      ),
                    ),
                    if (status.value != null && status.hasError)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Space.lg + Space.xs,
                          Space.xs,
                          Space.lg,
                          0,
                        ),
                        child: Text(
                          'Not up to date. ${status.error}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ),
                    const _AttentionCard(),
                    if (two)
                      const Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: _Stacked(server)),
                          Expanded(child: _Stacked(people)),
                        ],
                      )
                    else
                      const _Stacked([...server, ...people]),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Stacked extends StatelessWidget {
  const _Stacked(this.cards);

  final List<Widget> cards;

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: cards);
}

/// What is wrong, above everything else, and nothing when nothing is.
class _AttentionCard extends ConsumerWidget {
  const _AttentionCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ServerStatus? status = ref.watch(adminStatusProvider).value;
    final ServerTools? tools = ref.watch(adminToolsProvider).value;
    final ServerStorage? storage = ref.watch(adminStorageProvider).value;
    final ServerContact? contact = ref.watch(adminContactProvider).value;
    final wrong = needingAttention(
      now: DateTime.now(),
      clock: (moment) => clockTime(context, moment),
      status: status,
      tools: tools,
      storage: storage,
      contact: contact,
    );
    if (wrong.isEmpty) return const SizedBox.shrink();
    final danger = Theme.of(context).colorScheme.error;
    return SettingsGroup(
      title: 'Needs attention',
      children: [
        for (final (:title, :detail) in wrong)
          ListTile(
            leading: Icon(Icons.warning_amber, color: danger),
            title: Text(title),
            subtitle: Text(detail),
          ),
      ],
    );
  }
}
