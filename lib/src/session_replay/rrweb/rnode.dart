/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:ui';

/// One element of the replayed document: a captured render box. [style] is the node's full
/// CSS as ordered property/value pairs; [text] is the content of its text child, if it has one.
class RNode {
  RNode({
    required this.id,
    required this.parentId,
    required this.kind,
    required this.tag,
    required this.style,
    this.text,
    this.textId,
    List<int>? childIds,
  }) : childIds = childIds ?? <int>[];

  final int id;

  /// The id of the parent element. The root's parent is the body scaffold node.
  final int parentId;

  /// The capture kind's name, used in [selector].
  final String kind;
  final String tag;
  final Map<String, String> style;
  final String? text;
  final int? textId;

  /// Element children only, in paint order.
  final List<int> childIds;

  String get selector => '$kind-$id';
}

/// A frame as rrweb nodes. [nodes] iterates in pre-order: a parent before its children.
class RTree {
  RTree({required this.rootId, required this.nodes, required this.size}) {
    assert(() {
      final seen = <int>{};
      for (final node in nodes.values) {
        if (nodes.containsKey(node.parentId) && !seen.contains(node.parentId)) {
          throw AssertionError(
              'RTree nodes must be in pre-order: node ${node.id} comes before its parent ${node.parentId}');
        }
        seen.add(node.id);
      }
      return true;
    }());
  }

  final int rootId;
  final Map<int, RNode> nodes;
  final Size size;

  RNode get root => nodes[rootId]!;
}
