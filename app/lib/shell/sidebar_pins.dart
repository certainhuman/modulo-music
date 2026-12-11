import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/features/library/list_actions.dart' show sayRefusal;
import 'package:modulo/offline/connection.dart';
import 'package:modulo/offline/library_repository.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/offline/outbox.dart';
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
/// choose. A change made without the server shows at once, and is sent
/// once it is back: see [PinsChange].
class SidebarPins extends AsyncNotifier<List<Pin>> {
  @override
  Future<List<Pin>> build() async {
    // Built again as one waiting to be sent comes and goes, which also asks
    // the server again once it is sent.
    ref.watch(
      outboxProvider.select(
        (waiting) => editsKey(waiting.value, (edit) => edit is PinsChange),
      ),
    );
    final Json document;
    try {
      document = await ref.watch(libraryRepositoryProvider).pins(shownBy: ref);
    } on ServerException {
      // A server from before pins, or none seen yet.
      return _waiting() ?? const [Pin.favorites()];
    }
    return _waiting() ??
        [
          for (final item in document['items'] as List<dynamic>)
            ?Pin.fromJson(item as Json),
        ];
  }

  /// The pins waiting to be sent, if any are.
  List<Pin>? _waiting() {
    final change = ref
        .read(outboxProvider)
        .value
        ?.whereType<PinsChange>()
        .lastOrNull;
    if (change == null) return null;
    return [for (final item in change.items) ?Pin.fromJson(item)];
  }

  List<Pin> get _pins => state.value ?? const [Pin.favorites()];

  /// Pins [pins], in their order, in place of what was pinned. Shown at
  /// once, and as it was again if the server refuses, which this throws.
  /// Without the server, it is sent once the server is back.
  Future<void> change(List<Pin> pins) async {
    final before = _pins;
    state = AsyncData(pins);
    final items = [for (final pin in pins) pin.toJson()];
    final outbox = ref.read(outboxProvider.notifier);
    if (ref.read(onlineProvider)) {
      try {
        await ref.read(libraryRepositoryProvider).setPins(items);
        // Whatever waited is out of date now.
        await outbox.forgetPins();
        return;
      } on ServerUnreachableException {
        // Kept to be sent, as offline. The whole list goes, so sending it
        // twice is as once.
      } on Object {
        state = AsyncData(before);
        rethrow;
      }
    }
    await outbox.add(PinsChange(items));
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

/// Whether a change to the pins waits to be sent.
final pinsWaitProvider = Provider<bool>(
  (ref) => ref
      .watch(
        outboxProvider.select(
          (waiting) => editsKey(waiting.value, (edit) => edit is PinsChange),
        ),
      )
      .isNotEmpty,
);

/// What a pin is called, and what it is, as the sidebar last showed it:
/// kept for showing it while the list it is from is not saved.
typedef PinLabel = ({String title, String detail});

/// The document [PinLabel]s are kept in.
const _labelsDocument = 'pin-labels';

String _keyOf(Pin pin) => '${pin.kind.name}/${pin.id ?? ''}';

/// The [PinLabel]s last kept, by pin.
class PinLabels extends AsyncNotifier<Map<String, PinLabel>> {
  @override
  Future<Map<String, PinLabel>> build() async {
    final saved = await ref
        .watch(offlineStoreProvider)
        .readDocument(_labelsDocument);
    return {
      for (final MapEntry(:key, :value) in (saved ?? const {}).entries)
        if (value case {
          'title': final String title,
          'detail': final String detail,
        })
          key: (title: title, detail: detail),
    };
  }

  PinLabel? of(Pin pin) => state.value?[_keyOf(pin)];

  /// Keeps [labels], of what is [pinned], with those kept of the rest of
  /// what is pinned, if that differs from what is kept.
  Future<void> keep(
    Map<Pin, PinLabel> labels, {
    required List<Pin> pinned,
  }) async {
    final before = state.value;
    if (before == null) return;
    final now = {
      for (final pin in pinned)
        _keyOf(pin): ?(labels[pin] ?? before[_keyOf(pin)]),
    };
    if (before.length == now.length &&
        now.entries.every((entry) => before[entry.key] == entry.value)) {
      return;
    }
    state = AsyncData(now);
    await ref.read(offlineStoreProvider).writeDocument(_labelsDocument, {
      for (final MapEntry(:key, :value) in now.entries)
        key: {'title': value.title, 'detail': value.detail},
    });
  }
}

final pinLabelsProvider =
    AsyncNotifierProvider<PinLabels, Map<String, PinLabel>>(PinLabels.new);

/// "Pin to sidebar", or "Unpin from sidebar" where [pin] is pinned: for the
/// menus of what the sidebar can list, where there is a sidebar. Pins are
/// kept on the server, so changed without it once it is back.
List<MenuEntry> pinEntries(BuildContext context, WidgetRef ref, Pin pin) {
  if (isPhone(context)) return const [];
  final pins = ref.read(sidebarPinsProvider.notifier);
  final pinned =
      ref.read(sidebarPinsProvider).value?.contains(pin) ??
      pin == const Pin.favorites();
  final messenger = ScaffoldMessenger.of(context);
  return [
    MenuAction(pinned ? 'Unpin from sidebar' : 'Pin to sidebar', () async {
      try {
        await (pinned ? pins.unpin(pin) : pins.pin(pin));
      } on ServerException catch (error) {
        sayRefusal(messenger, error);
      }
    }, icon: pinned ? Icons.push_pin : Icons.push_pin_outlined),
  ];
}
