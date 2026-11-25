import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/social/people.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';

/// The listen party, under the devices: starting one, and in the one this
/// device hosts, who may change the music, who is invited and listening,
/// and inviting more, in place; in one it listens to, whose it is and who
/// listens; and the parties its account is invited to, to join.
class PartySection extends ConsumerStatefulWidget {
  const PartySection({super.key});

  @override
  ConsumerState<PartySection> createState() => _PartySectionState();
}

class _PartySectionState extends ConsumerState<PartySection> {
  /// Whether the accounts to invite are shown.
  bool _inviting = false;

  @override
  Widget build(BuildContext context) {
    final connected = ref.watch(
      devicesProvider.select((devices) => devices.connected),
    );
    if (!connected) return const SizedBox.shrink();
    final state = ref.watch(partyProvider);
    final sync = ref.read(playbackSyncProvider);
    final party = state.party;

    final List<Widget> rows;
    if (party == null) {
      _inviting = false;
      rows = [
        for (final invite in state.invites)
          _Row(
            icon: Icons.groups,
            title: "${invite.hostName}'s listen party",
            subtitle: invite.mode.forListeners(invite.hostName),
            trailing: FilledButton.tonal(
              style: _compact,
              onPressed: () => sync.joinParty(invite.id),
              child: const Text('Join'),
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.groups_outlined),
            label: const Text('Start a listen party'),
            onPressed: sync.startParty,
          ),
        ),
      ];
    } else if (state.hosting) {
      final invited = {for (final person in party.people) person.accountId};
      rows = [
        _Row(
          icon: Icons.groups,
          title: 'Listen party',
          subtitle: party.listening.isEmpty
              ? 'Invite people to listen along'
              : '${party.listening.length} listening',
          trailing: OutlinedButton(
            style: _compact,
            onPressed: sync.endParty,
            child: const Text('End'),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(_inset, 0, Space.sm, Space.xs),
          child: Semantics(
            label: 'Who changes the music',
            child: SegmentedButton<PartyMode>(
              showSelectedIcon: false,
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              segments: [
                for (final mode in PartyMode.values)
                  ButtonSegment(value: mode, label: Text(mode.label)),
              ],
              selected: {party.mode},
              onSelectionChanged: (chosen) => sync.setPartyMode(chosen.first),
            ),
          ),
        ),
        for (final person in party.people)
          _Row(
            icon: person.listening ? Icons.headphones : Icons.mail_outline,
            title: person.username,
            subtitle: switch (person) {
              PartyPerson(listening: true, online: true) => 'Listening',
              PartyPerson(listening: true) => 'Away',
              _ => 'Invited',
            },
            dim: !person.listening,
            trailing: IconButton(
              tooltip: 'Remove ${person.username}',
              icon: const Icon(Icons.close, size: 20),
              onPressed: () => sync.removeFromParty(person.accountId),
            ),
          ),
        if (_inviting)
          _Invite(
            invited: invited,
            onInvite: (person) => sync.inviteToParty([person.id]),
          )
        else
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: _inset - Space.sm),
              child: TextButton.icon(
                icon: const Icon(Icons.person_add_alt),
                label: const Text('Invite'),
                onPressed: () => setState(() => _inviting = true),
              ),
            ),
          ),
      ];
    } else {
      _inviting = false;
      final me = ref.watch(
        sessionProvider.select((session) => session.value?.user.id),
      );
      final others = [
        for (final person in party.listening)
          if (person.accountId != me) person.username,
      ];
      rows = [
        _Row(
          icon: Icons.groups,
          title: "${party.hostName}'s listen party",
          subtitle: [
            party.mode.forListeners(party.hostName),
            if (others.isNotEmpty) 'with ${others.join(', ')}',
          ].join(' · '),
          trailing: OutlinedButton(
            style: _compact,
            onPressed: sync.leaveParty,
            child: const Text('Leave'),
          ),
        ),
      ];
    }
    return Padding(
      padding: const EdgeInsets.only(top: Space.sm),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: Theme.of(context).dividerColor),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.only(top: Space.xs),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      ),
    );
  }
}

/// How far in what is under a row starts: under its name.
const _inset = Space.sm + 24 + Space.md;

final _compact = ButtonStyle(
  visualDensity: VisualDensity.compact,
  padding: const WidgetStatePropertyAll(
    EdgeInsets.symmetric(horizontal: Space.sm),
  ),
);

/// One line of the party: an icon, a name, a few words under it, and what
/// can be done at the end.
class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.dim = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;

  /// For someone invited but not listening.
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final quiet = dim ? colors.textMuted : colors.textSecondary;
    final subtitle = this.subtitle;
    final trailing = this.trailing;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 4),
        child: Row(
          children: [
            Icon(icon, color: quiet),
            const SizedBox(width: Space.md),
            Expanded(
              child: MergeSemantics(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: dim ? colors.textSecondary : null,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: quiet,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: Space.xs),
              trailing,
            ],
          ],
        ),
      ),
    );
  }
}

/// The accounts on the server not yet invited, each to invite with a tap.
class _Invite extends ConsumerWidget {
  const _Invite({required this.invited, required this.onInvite});

  final Set<String> invited;
  final void Function(Person person) onInvite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = ModuloColors.of(context);
    final people = ref.watch(peopleProvider);
    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(_inset, Space.xs, Space.sm, Space.sm),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: colors.textSecondary),
      ),
    );
    return switch (people) {
      AsyncData(value: final people) => switch ([
        for (final person in people)
          if (!invited.contains(person.id)) person,
      ]) {
        [] =>
          people.isEmpty
              ? note('Nobody else has an account on this server.')
              : note('Everyone here is invited.'),
        final left => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final person in left)
              _Row(
                icon: Icons.person_outline,
                title: person.username,
                trailing: FilledButton.tonal(
                  style: _compact,
                  onPressed: () => onInvite(person),
                  child: Text(
                    'Invite',
                    semanticsLabel: 'Invite ${person.username}',
                  ),
                ),
              ),
          ],
        ),
      },
      AsyncError() => note("Who is on the server can't be found just now."),
      _ => note('Finding who is on the server…'),
    };
  }
}
