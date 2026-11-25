import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_providers.dart';

/// Everyone else on the server who can sign in, by name: to send things to
/// and invite to a listen party.
final peopleProvider = FutureProvider.autoDispose<List<Person>>(
  (ref) => ref.watch(serverApiProvider).people(),
);
