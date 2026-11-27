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

/// The menu entry that makes a share link to [kind] [id] and copies it.
MenuAction shareLinkMenuItem(
  BuildContext context,
  WidgetRef ref,
  ShareKind kind,
  String id,
) => MenuAction(
  'Share link',
  () => makeShareLink(actingOf(context), kind, id),
  icon: Icons.link,
  // Links are the server's doing.
  enabled: ref.read(onlineProvider),
);

/// Makes a link to [kind] [id], lasting a week, copies it, and says so,
/// with the way to the link on the Shared links page. Where the browser
/// will not let the link be copied without a press, the toast's button
/// copies it.
Future<void> makeShareLink(Acting acting, ShareKind kind, String id) async {
  final (:container, :messenger) = acting;
  final ShareLink link;
  try {
    link = await container.read(serverApiProvider).createShareLink(kind, id);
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
