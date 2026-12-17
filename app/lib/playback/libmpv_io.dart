import 'dart:io';

/// The libmpv the app brings with it: on Linux, `lib/libmpv.so.2` beside
/// the app, as the release builds it (see `ci/libmpv-linux.sh`). Null where
/// media_kit is to find one itself: on other systems, which it brings its
/// own for, where `LIBMPV_LIBRARY_PATH` names one, and in a build without
/// one, which uses the system's.
String? bundledLibmpv() {
  if (!Platform.isLinux) return null;
  if (Platform.environment['LIBMPV_LIBRARY_PATH'] != null) return null;
  final folder = File(Platform.resolvedExecutable).parent.path;
  final path = '$folder/lib/libmpv.so.2';
  return File(path).existsSync() ? path : null;
}
