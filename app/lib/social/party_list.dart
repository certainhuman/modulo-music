import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/devices/playback_sync.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/shell/full_player.dart';
import 'package:modulo/shell/now_playing_panel.dart';
import 'package:modulo/shell/player_showing.dart';
import 'package:modulo/social/party.dart';
import 'package:modulo/theme/modulo_theme.dart';
import 'package:modulo/theme/tokens.dart';
import 'package:modulo/widgets/account_picture.dart';
import 'package:modulo/widgets/set_large.dart';

bool _inPlayer(BuildContext context) =>
    context.findAncestorWidgetOfExactType<FullPlayer>() != null;

/// Shows the listen party where the devices show (see `showDevices`), with
/// nothing opened over it: in the panel at the right of a window wide
/// enough for one, and otherwise in the full player.
///
/// With [toggle], as from its button, it goes again if it is showing.
void showParty(BuildContext context, {bool toggle = false}) {
  final container = ProviderScope.containerOf(context, listen: false);
  if (_inPlayer(context)) {
    final showing = container.read(playerShowingProvider.notifier);
    toggle
        ? showing.toggle(PlayerShowing.party)
        : showing.show(PlayerShowing.party);
  } else if (MediaQuery.sizeOf(context).width >= DesktopPanels.from) {
    final panels = container.read(rightPanelsProvider.notifier);
    toggle ? panels.toggle(RightPanel.party) : panels.show(RightPanel.party);
  } else {
    showFullPlayer(context, showing: PlayerShowing.party);
  }
}

/// The listen party in a few words: how many listen to this device, or
/// whose party it listens to. `null` out of one, or hosting one nobody
/// listens to yet.
String? partyInWords(PartyState state) => switch (state.party) {
  null => null,
  final party when state.hosting =>
    party.listening == 0 ? null : '${party.listening} listening',
  _ when state.outOfTouch =>
    state.cantReach ? "can't be reached" : 'reconnecting',
  final party when !party.host.online => 'waiting for ${party.hostName}',
  final party when state.sittingOut => 'with ${party.hostName}, paused here',
  final party => 'with ${party.hostName}',
};

/// Whether this device is in a party and keeping up with it: hosting one,
/// or listening, in touch and not paused here.
bool _lit(PartyState state) =>
    state.party != null &&
    (state.hosting || !state.sittingOut && !state.outOfTouch);

/// What marks the party's button and tab: how many listen to the party
/// this device hosts, by its link too.
Widget _marked(PartyState state, ColorScheme scheme, Widget child) {
  final listening = state.hosting ? state.party!.listening : 0;
  return Badge(
    isLabelVisible: listening > 0,
    label: Text('$listening'),
    backgroundColor: scheme.primary,
    textColor: scheme.onPrimary,
    child: child,
  );
}

/// Shows the listen party, and hides it again where it shows beside it.
/// It is the one place the player says anything of the party: lit while
/// this device keeps up with one, marked with how many listen to the one
/// it hosts, and for a moment lighting up behind it as the party has
/// something to say, which its tooltip says.
class PartyButton extends ConsumerWidget {
  const PartyButton({super.key, this.size = 20, this.forThumb = false});

  final double size;

  /// On a phone: as large as a thumb needs.
  final bool forThumb;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(partyProvider);
    final party = state.party;
    final scheme = Theme.of(context).colorScheme;
    final colors = ModuloColors.of(context);
    final inPlayer = _inPlayer(context);
    final beside =
        inPlayer || MediaQuery.sizeOf(context).width >= DesktopPanels.from;
    final open =
        beside &&
        (inPlayer
            ? ref.watch(playerShowingProvider) == PlayerShowing.party
            : ref.watch(rightPanelsProvider).contains(RightPanel.party));
    // At the foot of a phone's player it is one of the pills there, and
    // filled as they are while what it shows is shown.
    final filled = open && inPlayer && forThumb;
    final hint = party == null && state.endedAway == null
        ? null
        : ref.watch(partyHintProvider);
    return IconButton(
      tooltip:
          hint ??
          switch (partyInWords(state)) {
            null => 'Listen party',
            final words => 'Listen party, $words',
          },
      isSelected: beside ? open : null,
      iconSize: size,
      visualDensity: forThumb ? VisualDensity.standard : VisualDensity.compact,
      constraints: forThumb
          ? const BoxConstraints(minWidth: 48, minHeight: 48)
          : null,
      style: filled
          ? IconButton.styleFrom(
              backgroundColor: scheme.onSurface,
              foregroundColor: colors.panel,
            )
          : hint != null
          ? IconButton.styleFrom(
              backgroundColor: scheme.primary.withValues(alpha: 0.24),
            )
          : null,
      color: filled
          ? colors.panel
          : _lit(state) || open
          ? scheme.primary
          : forThumb
          ? scheme.onSurface
          : colors.textSecondary,
      icon: _marked(
        state,
        scheme,
        Icon(party == null ? Icons.groups_outlined : Icons.groups),
      ),
      onPressed: () => showParty(context, toggle: true),
    );
  }
}

/// What the listen party is called in a heading over its list, where it
/// has one: see [PartyList.headed].
String partyHeading(PartyState state) => switch (state.party) {
  null => 'Listen together',
  _ when state.hosting => 'Listen party',
  final party => "${party.hostName}'s listen party",
};

/// The listen party: starting one, or joining one with its code; in the
/// one this device hosts, its code to give, what everyone listening may do
/// and who listens; in one it listens to, whose it is, how it keeps up,
/// its code and who else listens.
class PartyList extends ConsumerStatefulWidget {
  const PartyList({super.key, this.atFoot = false, this.headed = false});

  /// On a phone: at the foot of the room it has, by the player's controls,
  /// where a thumb reaches it, rather than at its top.
  final bool atFoot;

  /// Under a heading that names it already ([partyHeading]), as in the
  /// full player in a wide window: its first line then has only what there
  /// is to say of the party and what is done with it, and what is under
  /// that starts where the heading does.
  final bool headed;

  @override
  ConsumerState<PartyList> createState() => _PartyListState();
}

class _PartyListState extends ConsumerState<PartyList> {
  /// Whether End has been pressed once, with people listening, and asks to
  /// be pressed again; for a moment.
  bool _ending = false;
  Timer? _endingFor;

  /// Whether Share was pressed, so the link is copied once it comes.
  bool _copyWhenShared = false;

  void _share(PartyNotifier party) {
    _copyWhenShared = true;
    party.share();
  }

  /// Copies the party's link, and says so.
  Future<void> _copyLink(String url) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: url));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('Link copied · ends with the party')),
      );
  }

  void _end(PartyNotifier party, int listening) {
    if (listening == 0 || _ending) {
      _endingFor?.cancel();
      _ending = false;
      party.end();
      return;
    }
    setState(() => _ending = true);
    _endingFor?.cancel();
    _endingFor = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _ending = false);
    });
  }

  @override
  void dispose() {
    _endingFor?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = ModuloColors.of(context);
    final online = ref.watch(onlineProvider);
    final connected = ref.watch(
      devicesProvider.select((devices) => devices.connected),
    );
    final state = ref.watch(partyProvider);
    final parties = ref.read(partyProvider.notifier);
    final party = state.party;
    // The link asked for has come: copied, as Share promised.
    ref.listen(partyProvider.select((state) => state.party?.link?.url), (
      before,
      url,
    ) {
      if (url != null && before == null && _copyWhenShared) {
        _copyWhenShared = false;
        _copyLink(url);
      }
    });
    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.sm, Space.sm, Space.sm, 0),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: colors.textSecondary),
      ),
    );

    final List<Widget> rows;
    // Without the server, nothing can be done with parties but leave the
    // one this device listens to, which shows as it was.
    if ((!online || !connected) && !state.following) {
      _ending = false;
      rows = [
        note(
          online
              ? 'Looking for the server.'
              : 'Listen parties need the server, which can’t be reached '
                    'just now.',
        ),
      ];
    } else if (party == null) {
      _ending = false;
      rows = [
        if (state.endedAway case final ended?) note(ended),
        _Row(
          icon: Icons.groups_outlined,
          title: 'Listen together',
          named: widget.headed,
          subtitle: 'Start a party, or join one with its code',
          trailing: FilledButton.tonal(
            style: _compact,
            onPressed: parties.start,
            child: const Text('Start', semanticsLabel: 'Start a listen party'),
          ),
        ),
        _JoinWithCode(onJoin: parties.join),
      ];
    } else if (state.hosting) {
      final guests = party.link?.guests ?? 0;
      final listening = party.listening;
      rows = [
        _Row(
          icon: Icons.groups,
          title: 'Listen party',
          named: widget.headed,
          subtitle: listening == 0
              ? 'Give others the code to join'
              : '$listening listening',
          // With people listening, it ends for them too, so it asks for a
          // second press, in place.
          trailing: _ending
              ? FilledButton(
                  style: _compact.copyWith(
                    backgroundColor: WidgetStatePropertyAll(
                      Theme.of(context).colorScheme.error,
                    ),
                    foregroundColor: WidgetStatePropertyAll(
                      Theme.of(context).colorScheme.onError,
                    ),
                  ),
                  onPressed: () => _end(parties, listening),
                  child: Text('End for $listening?'),
                )
              : OutlinedButton(
                  style: _compact,
                  onPressed: () => _end(parties, listening),
                  child: const Text('End'),
                ),
        ),
        _Code(party: party, flush: widget.headed),
        _linkRow(party, parties),
        _Modes(
          chosen: party.mode,
          onChosen: parties.setMode,
          flush: widget.headed,
        ),
        ..._people(context, [
          for (final person in party.people)
            _Person(
              name: person.username,
              account: person.accountId,
              away: !person.online,
            ),
          if (guests > 0)
            _Person(
              name: guests == 1 ? '1 by link' : '$guests by link',
              icon: Icons.link,
            ),
        ]),
      ];
    } else {
      _ending = false;
      final me = ref.watch(
        sessionProvider.select((session) => session.value?.user.id),
      );
      rows = [
        _Row(
          icon: Icons.groups,
          title: "${party.hostName}'s listen party",
          named: widget.headed,
          // As for a device controlled that is out of touch.
          subtitle: state.outOfTouch
              ? state.cantReach
                    ? "Can't be reached"
                    : 'Reconnecting'
              : !party.host.online
              ? 'Waiting for ${party.hostName}'
              : state.sittingOut
              ? 'Paused here: play to catch up'
              : party.mode.forListeners(party.hostName),
          trailing: OutlinedButton(
            style: _compact,
            onPressed: parties.leave,
            child: const Text('Leave'),
          ),
        ),
        _Code(party: party, flush: widget.headed),
        // Who is there now is not known out of touch.
        if (!state.outOfTouch)
          ..._people(context, [
            _Person(
              name: party.hostName,
              // Older servers did not say whose account the host is.
              account: party.hostAccount.isEmpty ? null : party.hostAccount,
              away: !party.host.online,
              note: 'host',
            ),
            for (final person in party.people)
              if (person.accountId != me)
                _Person(
                  name: person.username,
                  account: person.accountId,
                  away: !person.online,
                ),
          ]),
      ];
    }
    const padding = EdgeInsets.symmetric(
      horizontal: Space.sm,
      vertical: Space.xs,
    );
    if (!widget.atFoot) return ListView(padding: padding, children: rows);
    // As far down as it goes while there is room to spare, and scrolled,
    // from its top, once there is not.
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: padding,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: constraints.maxHeight - padding.vertical,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      ),
    );
  }
}

/// The host's party's link: a way to share one, or the one shared, how
/// many listen by it, and taking it back.
extension on _PartyListState {
  /// [people] as the list has them: a line each; or, set large, as in a
  /// wide window's player, side by side, each a picture with a name under
  /// it.
  List<Widget> _people(BuildContext context, List<_Person> people) {
    final large = SetLarge.of(context);
    if (large <= 1 || people.isEmpty) return people;
    return [
      Padding(
        padding: EdgeInsets.fromLTRB(
          Space.sm,
          Space.md * large,
          Space.sm,
          Space.sm,
        ),
        child: Wrap(
          spacing: Space.lg * large,
          runSpacing: Space.md,
          children: [for (final person in people) person.stacked()],
        ),
      ),
    ];
  }

  Widget _linkRow(Party party, PartyNotifier parties) {
    final link = party.link;
    if (link == null) {
      return _Row(
        icon: Icons.link,
        title: 'Link',
        subtitle: 'Anyone with it can listen',
        trailing: FilledButton.tonal(
          style: _compact,
          onPressed: () => _share(parties),
          child: const Text('Share', semanticsLabel: 'Share a link'),
        ),
      );
    }
    return _Row(
      icon: Icons.link,
      title: 'Link shared',
      subtitle: 'Ends with the party',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Copy the link',
            icon: const Icon(Icons.copy, size: 20),
            onPressed: () => _copyLink(link.url),
          ),
          OutlinedButton(
            style: _compact,
            onPressed: parties.unshare,
            child: const Text('Stop', semanticsLabel: 'Stop sharing the link'),
          ),
        ],
      ),
    );
  }
}

/// A party's code, large enough to read out, and a button that copies it.
class _Code extends StatefulWidget {
  const _Code({required this.party, this.flush = false});

  final Party party;

  /// Starting where the list does, rather than under a row's name: see
  /// [PartyList.headed].
  final bool flush;

  @override
  State<_Code> createState() => _CodeState();
}

class _CodeState extends State<_Code> {
  /// Whether it was just copied, which the button says for a moment.
  bool _copied = false;
  Timer? _copiedFor;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.party.code));
    if (!mounted) return;
    setState(() => _copied = true);
    _copiedFor?.cancel();
    _copiedFor = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  void dispose() {
    _copiedFor?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final code = widget.party.spacedCode;
    if (code.isEmpty) return const SizedBox.shrink();
    final large = SetLarge.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.flush ? Space.sm : _insetOf(context),
        0,
        Space.xs,
        Space.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              label: 'Code ${widget.party.code.split('').join(' ')}',
              excludeSemantics: true,
              child: SelectableText(
                code,
                // Set large, it is what the party is known by.
                style:
                    (large > 1
                            ? theme.textTheme.headlineLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                              )
                            : theme.textTheme.headlineSmall)
                        ?.copyWith(
                          letterSpacing: 2 * large,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
              ),
            ),
          ),
          IconButton(
            tooltip: _copied ? 'Copied' : 'Copy the code',
            icon: Icon(_copied ? Icons.check : Icons.copy, size: 20),
            onPressed: _copy,
          ),
        ],
      ),
    );
  }
}

/// Where a party's code is typed in, to join it: six boxes in two threes,
/// as the code is shown, each taking a letter or digit in either case. A
/// code pasted with its space or dash fills them all. It joins as the last
/// is filled, and again only once the code is changed.
///
/// Under the boxes is a text field of its own, unseen, which takes what is
/// typed or pasted and is what assistive technology is told of.
class _JoinWithCode extends StatefulWidget {
  const _JoinWithCode({required this.onJoin});

  final void Function(String code) onJoin;

  @override
  State<_JoinWithCode> createState() => _JoinWithCodeState();
}

class _JoinWithCodeState extends State<_JoinWithCode> {
  static const _length = 6;

  final _code = TextEditingController();
  final _focus = FocusNode();

  /// The code last joined with, not tried again until it changes.
  String? _tried;

  @override
  void initState() {
    super.initState();
    // Where the next letter goes is marked only while typing.
    _focus.addListener(() => setState(() {}));
  }

  void _changed(String typed) {
    setState(() {});
    if (typed.length < _length) {
      _tried = null;
    } else if (typed != _tried) {
      _tried = typed;
      widget.onJoin(typed);
    }
  }

  @override
  void dispose() {
    _code.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final typed = _code.text;
    // On its own, in the middle, with room around it.
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.sm,
        Space.lg,
        Space.sm,
        Space.xl,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const gap = Space.sm;
          const between = Space.lg;
          // As wide as a thumb's press, narrower only where they would not
          // fit, as on the narrowest phones.
          final large = SetLarge.of(context);
          final width = math.min(
            44.0 * large,
            (constraints.maxWidth - 4 * gap - between) / _length,
          );
          Widget box(int index) {
            final next =
                _focus.hasFocus && index == math.min(typed.length, _length - 1);
            return Container(
              width: width,
              height: 52 * large,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colors.selected,
                borderRadius: BorderRadius.circular(Radii.card),
                border: Border.all(
                  color: next ? theme.colorScheme.primary : Colors.transparent,
                  width: 2,
                ),
              ),
              child: Text(
                index < typed.length ? typed[index] : '',
                style: theme.textTheme.headlineSmall,
              ),
            );
          }

          return Center(
            child: Stack(
              children: [
                ExcludeSemantics(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var index = 0; index < _length; index++) ...[
                        if (index == _length ~/ 2)
                          const SizedBox(width: between)
                        else if (index > 0)
                          const SizedBox(width: gap),
                        box(index),
                      ],
                    ],
                  ),
                ),
                Positioned.fill(
                  child: TextSelectionTheme(
                    data: const TextSelectionThemeData(
                      selectionColor: Colors.transparent,
                    ),
                    child: TextField(
                      controller: _code,
                      focusNode: _focus,
                      showCursor: false,
                      style: const TextStyle(color: Colors.transparent),
                      // Nothing of its own shows, the theme's borders and fill
                      // included: the boxes are what is seen.
                      decoration: const InputDecoration(
                        isCollapsed: true,
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        hintText: 'Code of the party to join',
                        hintStyle: TextStyle(color: Colors.transparent),
                      ),
                      textCapitalization: TextCapitalization.characters,
                      keyboardType: TextInputType.visiblePassword,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.go,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                          RegExp('[A-Za-z0-9]'),
                        ),
                        // As the code is shown, whatever the keyboard's case.
                        TextInputFormatter.withFunction(
                          (_, typed) =>
                              typed.copyWith(text: typed.text.toUpperCase()),
                        ),
                        LengthLimitingTextInputFormatter(_length),
                      ],
                      onChanged: _changed,
                      onSubmitted: (typed) {
                        if (typed.length == _length) widget.onJoin(typed);
                      },
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// What the host lets all those listening do: three choices, the one
/// chosen said in a few words under them.
class _Modes extends StatelessWidget {
  const _Modes({
    required this.chosen,
    required this.onChosen,
    this.flush = false,
  });

  final PartyMode chosen;
  final void Function(PartyMode mode) onChosen;

  /// As for [_Code.flush].
  final bool flush;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        flush ? Space.sm : _insetOf(context),
        Space.sm,
        Space.sm,
        Space.xs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Everyone can', style: theme.textTheme.titleSmall),
          const SizedBox(height: Space.xs),
          Semantics(
            label: 'What everyone listening can do',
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
              selected: {chosen},
              onSelectionChanged: (picked) => onChosen(picked.first),
            ),
          ),
          const SizedBox(height: Space.xs),
          Text(
            chosen.meaning,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Someone in the party, on one line: their picture, their name, and
/// whether they are away.
class _Person extends StatelessWidget {
  const _Person({
    required this.name,
    this.account,
    this.away = false,
    this.icon,
    this.note,
    this.upright = false,
  });

  /// The same, as a picture with the name under it, to stand side by side
  /// with others where they are set large.
  _Person stacked() => _Person(
    name: name,
    account: account,
    away: away,
    icon: icon,
    note: note,
    upright: true,
  );

  /// Whether the name is under the picture, not beside it.
  final bool upright;

  final String name;

  /// Their account's id, which their picture is drawn from.
  final String? account;

  final bool away;

  /// In place of a picture, for those who are not one person.
  final IconData? icon;

  /// A word after the name, as for the host.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final icon = this.icon;
    final note = this.note;
    final quiet = theme.textTheme.bodySmall?.copyWith(color: colors.textMuted);
    // Larger where the names are, and larger again standing on its own.
    final across = 26.0 * SetLarge.of(context) * (upright ? 1.3 : 1);
    final face = icon != null
        ? CircleAvatar(
            radius: across / 2,
            backgroundColor: colors.selected,
            foregroundColor: colors.textSecondary,
            child: Icon(icon, size: across * 0.6),
          )
        : Opacity(
            // Faded while away, as their name is.
            opacity: away ? 0.35 : 1,
            child: AccountPicture(account ?? name, size: across),
          );
    if (upright) {
      return Semantics(
        label: [name, ?note, if (away) 'away'].join(', '),
        excludeSemantics: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            face,
            const SizedBox(height: Space.xs),
            Text(
              name,
              style: theme.textTheme.bodySmall?.copyWith(
                color: away ? colors.textMuted : colors.textSecondary,
              ),
            ),
            if (note != null || away)
              Text([?note, if (away) 'away'].join(', '), style: quiet),
          ],
        ),
      );
    }
    return Semantics(
      label: [name, ?note, if (away) 'away'].join(', '),
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm),
          child: Row(
            children: [
              SizedBox(
                width: 24 * SetLarge.of(context),
                child: Center(child: face),
              ),
              const SizedBox(width: Space.md),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: name,
                        style: TextStyle(
                          color: away ? colors.textSecondary : null,
                        ),
                      ),
                      if (note != null) TextSpan(text: '  $note', style: quiet),
                      if (away) TextSpan(text: '  away', style: quiet),
                    ],
                  ),
                  style: theme.textTheme.bodyMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How far in what is under a row starts: under its name, past its icon,
/// which is larger where things are set large.
double _insetOf(BuildContext context) =>
    Space.sm + 24 * SetLarge.of(context) + Space.md;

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
    this.named = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;

  /// Whether a heading over the list has said [title] already: the line
  /// is then what is under it, and what is done.
  final bool named;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ModuloColors.of(context);
    final quiet = colors.textSecondary;
    final subtitle = this.subtitle;
    final trailing = this.trailing;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 4),
        child: Row(
          children: [
            if (!named) ...[
              Icon(icon, color: quiet, size: 24 * SetLarge.of(context)),
              const SizedBox(width: Space.md),
            ],
            Expanded(
              child: MergeSemantics(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!named)
                      Text(
                        title,
                        style: theme.textTheme.titleSmall,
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
