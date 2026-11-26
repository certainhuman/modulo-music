// What Administration shows, asked for afresh each time it is opened. Only
// administrators may ask. None of it is tried again by itself when it
// fails: the page asks again every so often as it is, and someone who is no
// longer an administrator would only be refused again.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/admin_models.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

Duration? _once(int retryCount, Object error) => null;

final adminStatusProvider = FutureProvider.autoDispose<ServerStatus>(
  (ref) => ref.watch(serverApiProvider).adminStatus(),
  retry: _once,
);

final adminToolsProvider = FutureProvider.autoDispose<ServerTools>(
  (ref) => ref.watch(serverApiProvider).adminTools(),
  retry: _once,
);

final adminStorageProvider = FutureProvider.autoDispose<ServerStorage>(
  (ref) => ref.watch(serverApiProvider).adminStorage(),
  retry: _once,
);

final adminFailuresProvider = FutureProvider.autoDispose<List<FetchFailure>>(
  (ref) => ref.watch(serverApiProvider).adminFailures(),
  retry: _once,
);

/// Who outside services are told to contact about the server.
final adminContactProvider = FutureProvider.autoDispose<ServerContact>(
  (ref) => ref.watch(serverApiProvider).contact(),
  retry: _once,
);

/// The address share links are made with.
final adminPublicAddressProvider = FutureProvider.autoDispose<PublicAddress>(
  (ref) => ref.watch(serverApiProvider).publicAddress(),
  retry: _once,
);

/// How much room what the server caches may take, and for how long.
final adminLimitsProvider = FutureProvider.autoDispose<ServerLimits>(
  (ref) => ref.watch(serverApiProvider).limits(),
  retry: _once,
);

/// Every account on the server.
final adminAccountsProvider = FutureProvider.autoDispose<List<ManagedAccount>>(
  (ref) => ref.watch(serverApiProvider).accounts(),
  retry: _once,
);

/// Where the server asks for metadata, pictures and lyrics, as the
/// administrator has set it up.
final metadataServicesProvider =
    FutureProvider.autoDispose<List<MetadataService>>(
      (ref) => ref.watch(serverApiProvider).metadataServices(),
      retry: _once,
    );

/// Every source of audio the server knows, as the administrator has set
/// them up.
final sourcesProvider = FutureProvider.autoDispose<List<SourceInfo>>(
  (ref) => ref.watch(serverApiProvider).sources(),
  retry: _once,
);
