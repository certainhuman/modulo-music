import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/art/art.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/features/library/list_actions.dart';
import 'package:modulo/offline/connection.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/destination.dart';
import 'package:modulo/shell/page_stack.dart';
import 'package:modulo/widgets/toasts.dart';
import 'package:modulo/widgets/actions_menu.dart';

/// The signed-in person's share links that work, newest first; with
/// `true`, everyone's, for an administrator.
final shareLinksProvider = FutureProvider.autoDispose
    .family<List<ShareLink>, bool>(
      (ref, everyone) =>
          ref.watch(serverApiProvider).shareLinks(everyone: everyone),
    );

/// Which link is unfolded on the Shared links page: one at a time.
class UnfoldedShareLink extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(sessionProvider.select((session) => session.value?.identity));
    return null;
  }

  void toggle(String id) => state = state == id ? null : id;

  void show(String id) => state = id;
}

final unfoldedShareLinkProvider = NotifierProvider<UnfoldedShareLink, String?>(
  UnfoldedShareLink.new,
);

/// Opens the Shared links page over the section on screen; with [linkId],
/// that link unfolded.
void openSharedLinks(WidgetRef ref, {String? linkId}) {
  if (linkId != null) ref.read(unfoldedShareLinkProvider.notifier).show(linkId);
  openPlace(ref, const SharedLinksPlace());
}

/// [openSharedLinks], from where only the container is at hand, as a
/// toast's button is once its page has gone.
void openSharedLinksIn(ProviderContainer container, {String? linkId}) {
  if (linkId != null) {
    container.read(unfoldedShareLinkProvider.notifier).show(linkId);
  }
  final section = container.read(selectedDestinationProvider);
  container
      .read(pageStacksProvider.notifier)
      .push(section, const SharedLinksPlace());
}

/// The picture beside a link: its album's, or its song's album's.
extension ShareLinkArt on ShareLink {
  ArtSource? get art => switch ((albumId, releaseGroupId)) {
    (final album?, _) => ArtSource.album(album),
    (null, final group?) => ArtSource.releaseGroup(group),
    _ => null,
  };
}

/// How long a link has left, in a word or two: "6 days left", "No end".
String timeLeft(ShareLink link, DateTime now) {
  final expiresAt = link.expiresAt;
  if (expiresAt == null) return 'No end';
  final left = expiresAt.difference(now);
  if (left.inDays >= 1) {
    final days = (left.inHours / 24).round();
    return days == 1 ? '1 day left' : '$days days left';
  }
  if (left.inHours >= 1) return '${left.inHours} h left';
  return left.inMinutes > 0 ? '${left.inMinutes} min left' : 'Ending';
}

/// How far ahead of this device's clock the server's may be. The server
/// sets a link's end by its own clock, so a link just made to last a week
/// can have a moment more than a week left here.
const _clockSlack = Duration(hours: 1);

/// What [link] was last made to last, as near as its time left tells.
ShareLength lengthOf(ShareLink link, DateTime now) {
  final expiresAt = link.expiresAt;
  if (expiresAt == null) return ShareLength.forever;
  final left = expiresAt.difference(now) - _clockSlack;
  if (left <= const Duration(days: 1)) return ShareLength.day;
  if (left <= const Duration(days: 7)) return ShareLength.week;
  return ShareLength.month;
}

/// How long a link may be made to last: without end only by an
/// administrator.
List<ShareLength> shareLengths({required bool isAdmin}) => [
  ShareLength.day,
  ShareLength.week,
  ShareLength.month,
  if (isAdmin) ShareLength.forever,
];

/// The menu entry that makes a share link to [kind] [id] and copies it. On
/// a desktop it opens how long it is to last beside the menu; on a phone
/// it makes one lasting a week, which the Shared links page changes.
MenuEntry shareLinkMenuItem(
  BuildContext context,
  WidgetRef ref,
  ShareKind kind,
  String id,
) {
  final acting = actingOf(context);
  final isAdmin = ref.read(sessionProvider).value?.user.isAdmin ?? false;
  return MenuChooser(
    'Share link',
    icon: Icons.link,
    // Links are the server's doing.
    enabled: ref.read(onlineProvider),
    // A phone asks how long it lasts in a sheet of its own, as its row's
    // arrow says it will.
    run: () => showPhoneMenu(
      context,
      (context) => [
        for (final length in shareLengths(isAdmin: isAdmin))
          MenuAction(
            length.label,
            () => makeShareLink(acting, kind, id, length: length),
          ),
      ],
      subject: const MenuSubject(
        title: 'Share link',
        detail: Text('How long it lasts'),
      ),
    ),
    flush: true,
    chooser: (context, close) => ShareLengthChooser(
      lengths: shareLengths(isAdmin: isAdmin),
      onChosen: (length) {
        close();
        unawaited(makeShareLink(acting, kind, id, length: length));
      },
    ),
  );
}

/// How long a link lasts, as rows beside a desktop's menu, the one it
/// lasts now ticked.
class ShareLengthChooser extends StatelessWidget {
  const ShareLengthChooser({
    super.key,
    required this.lengths,
    required this.onChosen,
    this.current,
  });

  final List<ShareLength> lengths;
  final ShareLength? current;
  final ValueChanged<ShareLength> onChosen;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (index, length) in lengths.indexed)
        Semantics(
          selected: length == current,
          child: DesktopMenuItem(
            // To the edges of what it is in: see [MenuChooser.flush].
            reach: DesktopMenu.reachOf(index, lengths.length),
            // Room for the tick only where one is ticked.
            leadingIcon: current == null
                ? null
                : SizedBox.square(
                    dimension: DesktopMenu.iconSize,
                    child: length == current ? const Icon(Icons.check) : null,
                  ),
            onPressed: () => onChosen(length),
            child: Text(length.label),
          ),
        ),
    ],
  );
}

/// Makes a link to [kind] [id], lasting [length], copies it, and says so,
/// with the way to the link on the Shared links page. Where the browser
/// will not let the link be copied without a press, the toast's button
/// copies it.
Future<void> makeShareLink(
  Acting acting,
  ShareKind kind,
  String id, {
  ShareLength length = ShareLength.week,
}) async {
  final (:container, :messenger) = acting;
  final ShareLink link;
  try {
    link = await container
        .read(serverApiProvider)
        .createShareLink(kind, id, length: length);
  } on ServerException catch (error) {
    sayRefusal(messenger, error);
    return;
  }
  container.invalidate(shareLinksProvider);
  final url = link.url;
  if (url == null) return;
  var copied = true;
  try {
    await Clipboard.setData(ClipboardData(text: url));
  } on Object {
    copied = false;
  }
  final lasts = timeLeft(link, link.createdAt).replaceAll(' left', '');
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      copied
          ? actionToast(
              'Link copied · $lasts',
              label: 'Links',
              onPressed: () => openSharedLinksIn(container, linkId: link.id),
            )
          : actionToast(
              'Link created · $lasts',
              label: 'Copy',
              onPressed: () => Clipboard.setData(ClipboardData(text: url)),
            ),
    );
}
