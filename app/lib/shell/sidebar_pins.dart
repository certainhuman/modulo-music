import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/list_actions.dart' show sayRefusal;
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/server/models.dart' show Json;
import 'package:modulo/server/server_api.dart';
import 'package:modulo/widgets/actions_menu.dart';
import 'package:modulo/widgets/bits.dart';

/// What can be pinned to the sidebar.
enum PinKind { favorites, album, playlist, artist, collection }

/// One thing pinned to the sidebar: the favorite songs, or an album, a
/// playlist, an artist or a collection by its ID in the catalog.
@immutable
class Pin {
  const Pin(this.kind, this.id);

  const Pin.favorites() : kind = PinKind.favorites, id = null;

  /// `null` for one this app does not know, from a newer server.
  static Pin? fromJson(Json json) {
    final kind = PinKind.values.asNameMap()[json['kind']];
    return kind == null ? null : Pin(kind, json['id'] as String?);
  }

  final PinKind kind;

  /// `null` for the favorite songs.
  final String? id;

  Json toJson() => {'kind': kind.name, 'id': ?id};

  @override
  bool operator ==(Object other) =>
      other is Pin && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => 'Pin(${kind.name}, $id)';
}

/// What is pinned to the sidebar, in its order: kept on the server for the
/// signed-in person, so it is the same wherever they sign in, and the copy
/// last seen while it cannot be reached. Their favorite songs until they
/// choose.
class SidebarPins extends AsyncNotifier<List<Pin>> {
  @override
  Future<List<Pin>> build() async {
    try {
      final document = await ref
          .watch(libraryRepositoryProvider)
          .pins(shownBy: ref);
      return [
        for (final item in document['items'] as List<dynamic>)
          ?Pin.fromJson(item as Json),
      ];
    } on ServerException {
      // A server from before pins, or none seen yet.
      return const [Pin.favorites()];
    }
  }

  List<Pin> get _pins => state.value ?? const [Pin.favorites()];

  /// Pins [pins], in their order, in place of what was pinned. Shown at
  /// once, and as it was again if the server refuses, which this throws.
  Future<void> change(List<Pin> pins) async {
    final before = _pins;
    state = AsyncData(pins);
    try {
      await ref.read(libraryRepositoryProvider).setPins([
        for (final pin in pins) pin.toJson(),
      ]);
    } on Object {
      state = AsyncData(before);
      rethrow;
    }
  }

  /// Pins [pin] last.
  Future<void> pin(Pin pin) async {
    if (_pins.contains(pin)) return;
    await change([..._pins, pin]);
  }

  Future<void> unpin(Pin pin) => change([
    for (final pinned in _pins)
      if (pinned != pin) pinned,
  ]);
}

final sidebarPinsProvider = AsyncNotifierProvider<SidebarPins, List<Pin>>(
  SidebarPins.new,
);

/// "Pin to sidebar", or "Unpin from sidebar" where [pin] is pinned: for the
/// menus of what the sidebar can list, where there is a sidebar. Pins are
/// kept on the server, so changed only while it can be reached.
List<MenuEntry> pinEntries(BuildContext context, WidgetRef ref, Pin pin) {
  if (isPhone(context)) return const [];
  final pins = ref.read(sidebarPinsProvider.notifier);
  final pinned =
      ref.read(sidebarPinsProvider).value?.contains(pin) ??
      pin == const Pin.favorites();
  final messenger = ScaffoldMessenger.of(context);
  return [
    MenuAction(
      pinned ? 'Unpin from sidebar' : 'Pin to sidebar',
      () async {
        try {
          await (pinned ? pins.unpin(pin) : pins.pin(pin));
        } on ServerException catch (error) {
          sayRefusal(messenger, error);
        }
      },
      icon: pinned ? Icons.push_pin : Icons.push_pin_outlined,
      enabled: ref.read(onlineProvider),
    ),
  ];
}
