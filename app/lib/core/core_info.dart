import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:modulo/src/rust/api/library.dart' as rust;

/// Version of the Rust core linked into the app.
///
/// Read through a provider so widget tests can override it without loading
/// the native library.
final coreVersionProvider = Provider<String>((ref) => rust.coreVersion());
