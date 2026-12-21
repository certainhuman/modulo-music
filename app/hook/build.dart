import 'package:flutter_rust_bridge_hooks/flutter_rust_bridge_hooks.dart';

/// Builds the Rust bridge in `rust/` for whatever the app is being built
/// for, and hands it to Flutter to put in the app. `flutter test` runs this
/// too, for the computer it runs on.
void main(List<String> args) async {
  await build(args, (input, output) async {
    await FlutterRustBridgeNativeAssetsBuilder(
      cratePath: 'rust',
      extraCargoEnvironmentVariables: {
        // One folder for every kind of build, tests included, so that each
        // finds what Cargo made for the others. `flutter clean` deletes it,
        // and tool/clean_build_cache.py what is old in it.
        'CARGO_TARGET_DIR': input.packageRoot
            .resolve('.dart_tool/bridge')
            .toFilePath(),
      },
    ).run(input: input, output: output);
  });
}
