import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

/// One node of a semantics update, as the framework sent it to the engine.
class SentNode {
  const SentNode({
    required this.id,
    required this.children,
    required this.description,
  });

  final int id;

  /// In traversal order, which is the order the desktop engines build their
  /// tree from.
  final List<int> children;

  /// Its label or tooltip, to tell nodes apart in a failure message.
  final String description;
}

/// The accessibility tree as the Windows, macOS and Linux engines hold it,
/// kept only as far as needed to tell whether they would accept an update.
///
/// Those engines keep a copy of the semantics tree and refuse an update that
/// does not fit it. A refused update is not retried: the copy stays out of
/// step, every later update is refused as well, each with a line in the
/// terminal ("Failed to update ui::AXTree"), and assistive technology is left
/// with a stale tree. The framework sends such updates in a few situations
/// to do with tooltips and other overlays, so the tests check for them.
///
/// The rules mirrored here are those of `AccessibilityBridge::CommitUpdates`
/// and `ui::AXTree::Unserialize` in the engine:
///
/// - a node that a new parent claims is first taken out from under its old
///   parent, along with everything below it;
/// - a node that its parent no longer lists is destroyed, along with
///   everything below it;
/// - every node an update lists as a child must already be in the tree or
///   be sent in the same update ("Nodes left pending by the update");
/// - every node sent must be in the tree, be claimed by a parent sent in the
///   same update, or be the root ("will not be in the tree and is not the
///   new root").
class AccessibilityTreeModel {
  final Map<int, List<int>> _children = {};
  final Map<int, int> _parents = {};
  final Map<int, String> _descriptions = {};

  /// What the engine would have complained about, oldest first.
  final List<String> violations = [];

  /// The labels and tooltips of the nodes in the tree.
  Iterable<String> get descriptions =>
      [for (final id in _children.keys) _descriptions[id] ?? '']
          .where((description) => description.isNotEmpty);

  void reset() {
    _children.clear();
    _parents.clear();
    _descriptions.clear();
    violations.clear();
  }

  void apply(List<SentNode> update) {
    final sent = {for (final node in update) node.id: node};
    for (final node in update) {
      _descriptions[node.id] = node.description;
    }

    // Moves happen in two steps, the removal first.
    for (final node in update) {
      for (final child in node.children) {
        final oldParent = _parents[child];
        if (_children.containsKey(child) &&
            oldParent != null &&
            oldParent != node.id) {
          _children[oldParent]?.remove(child);
          _destroy(child);
        }
      }
    }

    final claimedBy = {
      for (final node in update)
        for (final child in node.children) child: node.id,
    };
    final pending = <int>{};
    final visited = <int>{};

    void visit(SentNode node) {
      if (!visited.add(node.id)) return;
      // The engine applies parents before their children.
      final claimer = sent[claimedBy[node.id]];
      if (claimer != null) visit(claimer);

      final isNewRoot = node.id == 0 && _children.isEmpty;
      if (!_children.containsKey(node.id) && !isNewRoot) {
        violations.add(
          '${_describe(node.id)} will not be in the tree and is not the new '
          'root',
        );
      }
      pending.remove(node.id);
      for (final child in _children[node.id] ?? const <int>[]) {
        if (!node.children.contains(child)) _destroy(child);
      }
      for (final child in node.children) {
        if (!_children.containsKey(child)) {
          _children[child] = [];
          pending.add(child);
        }
        _parents[child] = node.id;
      }
      _children[node.id] = List.of(node.children);
    }

    update.forEach(visit);

    if (pending.isNotEmpty) {
      violations.add(
        'Nodes left pending by the update: '
        '${pending.map((id) => '$id, a child of ${_describe(_parents[id]!)}').join('; ')}',
      );
    }
  }

  void _destroy(int id) {
    final children = _children.remove(id);
    _parents.remove(id);
    children?.forEach(_destroy);
  }

  String _describe(int id) {
    final description = _descriptions[id] ?? '';
    return description.isEmpty ? 'node $id' : 'node $id ("$description")';
  }
}

/// A test binding that checks every semantics update the framework sends
/// against an [AccessibilityTreeModel].
///
/// Call [ensureInitialized] first thing in a test file's `main`, [reset] in
/// its `setUp`, and look at [tree] for violations.
class SemanticsContractBinding extends AutomatedTestWidgetsFlutterBinding {
  static SemanticsContractBinding ensureInitialized() =>
      _instance ??= SemanticsContractBinding();

  static SemanticsContractBinding? _instance;

  final tree = AccessibilityTreeModel();

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() =>
      _CheckingBuilder(tree);
}

/// Passes everything on to the real builder, keeping note of the nodes.
class _CheckingBuilder implements ui.SemanticsUpdateBuilder {
  _CheckingBuilder(this._tree);

  final AccessibilityTreeModel _tree;
  final ui.SemanticsUpdateBuilder _real = ui.SemanticsUpdateBuilder();
  final List<SentNode> _nodes = [];

  @override
  ui.SemanticsUpdate build() {
    _tree.apply(_nodes);
    return _real.build();
  }

  // The methods that add to an update take dozens of named arguments, which
  // change from one Flutter release to the next. Handling them here, by
  // name, keeps this class from having to list them.
  @override
  dynamic noSuchMethod(Invocation invocation) {
    final arguments = invocation.namedArguments;
    if (invocation.memberName == #updateNode) {
      final label = arguments[#label] as String? ?? '';
      final tooltip = arguments[#tooltip] as String? ?? '';
      _nodes.add(
        SentNode(
          id: arguments[#id] as int,
          children: List.of(arguments[#childrenInTraversalOrder] as Int32List),
          description: label.isNotEmpty ? label : tooltip,
        ),
      );
      return Function.apply(_real.updateNode, const [], arguments);
    }
    if (invocation.memberName == #updateCustomAction) {
      return Function.apply(_real.updateCustomAction, const [], arguments);
    }
    return super.noSuchMethod(invocation);
  }
}
