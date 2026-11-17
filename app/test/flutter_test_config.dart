import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'support/semantics_contract.dart';

/// Runs before every test file in this folder.
///
/// Every test also checks that no semantics update the app sent would have
/// been refused by a desktop engine. See [AccessibilityTreeModel] for what
/// that means and why it matters.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final binding = SemanticsContractBinding.ensureInitialized();
  setUp(binding.tree.reset);
  tearDown(() {
    expect(
      binding.tree.violations,
      isEmpty,
      reason:
          'The app sent a semantics update that the Windows, macOS and Linux '
          'engines refuse. See test/support/semantics_contract.dart.',
    );
  });
  await testMain();
}
