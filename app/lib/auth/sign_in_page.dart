import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/address_safety.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/offline/connection.dart' show ConnectionMonitor;
import 'package:modulo/offline/offline_owner.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/bits.dart';
import 'package:modulo/widgets/error_state.dart';
import 'package:modulo/widgets/format.dart';
import 'package:modulo/widgets/wordmark.dart';

/// Shown while signed out: choose the server, then sign in to it, or create
/// its first account if it has none yet. In a web browser the server is the
/// one the app came from, so there is no choosing.
class SignInPage extends ConsumerWidget {
  const SignInPage({super.key, this.restoreError});

  /// Why a saved sign-in could not be restored at start-up, if that is how
  /// the app got here.
  final Object? restoreError;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final restoreError = this.restoreError;
    final fixedAddress = ref.watch(fixedServerUrlProvider) != null;
    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Semantics(
            header: true,
            label: 'Modulo',
            child: const ExcludeSemantics(child: Wordmark(size: 44)),
          ),
        ),
        const SizedBox(height: Space.sm),
        Text(
          'Your music, from your own server.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.textSecondary,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: Space.xxl),
        if (fixedAddress)
          const _InTheClearWarning(below: Space.xl)
        else ...[
          const _ServerAddress(),
          const _InTheClearWarning(),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: Space.xl),
            child: Divider(),
          ),
        ],
        if (restoreError != null)
          _Problem(
            message: '$restoreError',
            onRetry: () => ref.invalidate(sessionProvider),
          )
        else
          const _Account(),
        const _KeptDownloads(),
      ],
    );
    return Scaffold(
      backgroundColor: colors.canvas,
      body: DecoratedBox(
        // A glow of the accent from above, where there is no cover yet to
        // take a color from.
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -1.4),
            radius: 1.3,
            colors: [colors.accent.withValues(alpha: 0.16), colors.canvas],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // A card on a wide screen; the whole screen on a phone.
              final card = constraints.maxWidth >= 600;
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(Space.lg),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: card
                        ? Material(
                            color: colors.panel,
                            borderRadius: BorderRadius.circular(
                              Radii.panel * 2,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                40,
                                44,
                                40,
                                36,
                              ),
                              child: form,
                            ),
                          )
                        : Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: Space.sm,
                              vertical: Space.xl,
                            ),
                            child: form,
                          ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _ServerAddress extends ConsumerStatefulWidget {
  const _ServerAddress();

  @override
  ConsumerState<_ServerAddress> createState() => _ServerAddressState();
}

class _ServerAddressState extends ConsumerState<_ServerAddress> {
  late final _controller = TextEditingController(
    text: ref.read(serverUrlProvider).toString(),
  );
  String? _problem;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final url = ServerApi.parseBaseUrl(_controller.text);
    setState(() {
      _problem = url == null
          ? 'Enter an address such as http://192.168.1.10:4650'
          : null;
    });
    if (url == null) return;
    await ref.read(serverUrlProvider.notifier).set(url);
    // Ask again even if the address is unchanged, so "Connect" doubles as
    // "try again".
    ref.invalidate(needsSetupProvider);
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: TextField(
            controller: _controller,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'Server address',
              prefixIcon: const Icon(Icons.dns_outlined),
              errorText: _problem,
            ),
            onSubmitted: (_) => _connect(),
          ),
        ),
        const SizedBox(width: Space.sm),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: const Size(64, 48)),
            onPressed: _connect,
            child: const Text('Connect'),
          ),
        ),
      ],
    );
  }
}

/// Says so when the chosen address would send the password unencrypted
/// across the internet.
class _InTheClearWarning extends ConsumerWidget {
  const _InTheClearWarning({this.below = 0});

  /// Space to leave after it, when it is shown.
  final double below;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!sendsInTheClear(ref.watch(serverUrlProvider))) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    // In a web browser the address is the page's own.
    final page = ref.watch(fixedServerUrlProvider) != null;
    return Padding(
      padding: EdgeInsets.only(top: 12, bottom: below),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.lock_open, size: 20, color: theme.colorScheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              page
                  ? "This page isn't encrypted, so others could read your "
                        'password and music. Use an https:// address for a '
                        'server outside your network.'
                  : "This address isn't encrypted, so others could read "
                        'your password and music. Use https:// for a server '
                        'outside your network.',
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

/// Says what an account that signed out left downloaded on this device,
/// how long it stays and who can have it, with a way to remove it now.
class _KeptDownloads extends ConsumerWidget {
  const _KeptDownloads();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kept = ref.watch(keptDownloadsProvider);
    final until = kept?.keptUntil?.toLocal();
    if (kept == null || until == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final (tracks, stay, them) = kept.tracks == 1
        ? ('downloaded track', 'stays', 'it')
        : ('${kept.tracks} downloaded tracks', 'stay', 'them');
    // Named only when it is not the server chosen above.
    final server = ref.watch(serverUrlProvider).toString() == kept.server
        ? ''
        : ' on ${Uri.tryParse(kept.server)?.host ?? kept.server}';
    final day = formatReleaseDate('${until.year}-${until.month}-${until.day}');
    return Padding(
      padding: const EdgeInsets.only(top: Space.xl),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.download_done, size: 20, color: colors.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "${kept.username}'s $tracks$server $stay on this device "
                  'until $day. Signing in as someone else removes $them.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () =>
                      ref.read(keptDownloadsProvider.notifier).remove(),
                  child: const Text('Remove downloads now'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A failure to reach the server, with a way to try again.
class _Problem extends StatelessWidget {
  const _Problem({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) =>
      ErrorState(message: message, onRetry: onRetry);
}

/// Asks the server whether it has been set up, and shows the matching form.
///
/// While the server cannot be reached, the sign-in form stays, saying so,
/// and the server is asked again by itself, as the app does when offline:
/// after 2 seconds, then 5, 10, 30, and every 60 seconds.
class _Account extends ConsumerStatefulWidget {
  const _Account();

  @override
  ConsumerState<_Account> createState() => _AccountState();
}

class _AccountState extends ConsumerState<_Account> {
  Timer? _again;
  int _tries = 0;

  @override
  void initState() {
    super.initState();
    ref.listenManual(needsSetupProvider, (_, next) {
      if (next.isLoading) return;
      if (next.error is ServerUnreachableException) {
        _askAgainLater();
      } else {
        _again?.cancel();
        _tries = 0;
      }
    }, fireImmediately: true);
  }

  void _askAgainLater() {
    _again?.cancel();
    const waits = ConnectionMonitor.waits;
    _again = Timer(waits[min(_tries, waits.length - 1)], () {
      _tries++;
      if (mounted) ref.invalidate(needsSetupProvider);
    });
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ref
        .watch(needsSetupProvider)
        .when(
          loading: () => const Padding(
            padding: EdgeInsets.all(Space.xl),
            child: Center(child: ConnectingMark(label: 'Connecting…')),
          ),
          error: (error, _) => error is ServerUnreachableException
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Note(icon: Icons.cloud_off, message: error.message),
                    const SizedBox(height: Space.lg),
                    const _CredentialsForm(
                      key: ValueKey(false),
                      firstAccount: false,
                    ),
                  ],
                )
              : _Problem(
                  message: '$error',
                  onRetry: () => ref.invalidate(needsSetupProvider),
                ),
          // Keyed so that switching between the two starts with empty fields.
          data: (needsSetup) => _CredentialsForm(
            key: ValueKey(needsSetup),
            firstAccount: needsSetup,
          ),
        );
  }
}

/// A line above the form, saying what stands in the way of signing in, or
/// what happened to the last sign-in.
class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: colors.textSecondary),
        const SizedBox(width: Space.sm),
        Expanded(
          child: Text(
            message,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

class _CredentialsForm extends ConsumerStatefulWidget {
  const _CredentialsForm({super.key, required this.firstAccount});

  /// Whether this creates the server's first account rather than signing in
  /// to an existing one.
  final bool firstAccount;

  @override
  ConsumerState<_CredentialsForm> createState() => _CredentialsFormState();
}

class _CredentialsFormState extends ConsumerState<_CredentialsForm> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _repeated = TextEditingController();
  String? _problem;
  bool _busy = false;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _repeated.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final username = _username.text.trim();
    final password = _password.text;
    final problem = switch (null) {
      _ when username.isEmpty => 'Enter a username.',
      _ when password.isEmpty => 'Enter a password.',
      _ when widget.firstAccount && password != _repeated.text =>
        "Passwords don't match.",
      _ => null,
    };
    setState(() {
      _problem = problem;
      _busy = problem == null;
    });
    if (problem != null) return;

    final session = ref.read(sessionProvider.notifier);
    try {
      if (widget.firstAccount) {
        await session.setUp(username: username, password: password);
      } else {
        await session.signIn(username: username, password: password);
      }
    } on ServerException catch (error) {
      if (mounted) {
        setState(() {
          _problem = error.message;
          _busy = false;
        });
      }
    }
    // On success this page is replaced by the app, so there is nothing to
    // reset.
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final problem = _problem;
    return AutofillGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A sign-in the server stopped accepting, found on starting up or
          // in use, as when the password was changed on another device.
          if (!widget.firstAccount && ref.watch(sessionEndedProvider)) ...[
            const _Note(
              icon: Icons.logout,
              message: 'You have been signed out. Sign in again to continue.',
            ),
            const SizedBox(height: Space.lg),
          ],
          if (widget.firstAccount) ...[
            Text('Create the first account', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              'This server has no accounts yet. This one will be its '
              'administrator.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
          ],
          TextField(
            controller: _username,
            autocorrect: false,
            autofillHints: const [AutofillHints.username],
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Username',
              prefixIcon: Icon(Icons.person_outline),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _password,
            obscureText: true,
            autofillHints: [
              if (widget.firstAccount)
                AutofillHints.newPassword
              else
                AutofillHints.password,
            ],
            textInputAction: widget.firstAccount
                ? TextInputAction.next
                : TextInputAction.done,
            decoration: const InputDecoration(
              labelText: 'Password',
              prefixIcon: Icon(Icons.lock_outline),
            ),
            onSubmitted: widget.firstAccount ? null : (_) => _submit(),
          ),
          if (widget.firstAccount) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _repeated,
              obscureText: true,
              autofillHints: const [AutofillHints.newPassword],
              decoration: const InputDecoration(
                labelText: 'Confirm password',
                prefixIcon: Icon(Icons.lock_outline),
              ),
              onSubmitted: (_) => _submit(),
            ),
          ],
          if (problem != null) ...[
            const SizedBox(height: Space.md),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.error_outline,
                  size: 20,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Text(
                    problem,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: Space.xl),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(64, 52)),
            onPressed: _busy ? null : _submit,
            child: Text(widget.firstAccount ? 'Create account' : 'Sign in'),
          ),
        ],
      ),
    );
  }
}
