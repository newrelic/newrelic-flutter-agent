/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import '../capture/capture_frame.dart';
import 'css_style.dart';
import 'node_id_allocator.dart';
import 'rnode.dart';

/// Flattens a [CaptureFrame] into an [RTree]. Every captured box becomes a node: layout-only
/// boxes are kept too, so the structure doesn't change when a box gains a style.
class RNodeBuilder {
  RNodeBuilder(this._ids);

  final NodeIdAllocator _ids;

  RTree build(CaptureFrame frame) {
    final nodes = <int, RNode>{};
    final rootId = _visit(frame.root, NodeIdAllocator.bodyId, nodes);
    return RTree(rootId: rootId, nodes: nodes, size: frame.viewportSize);
  }

  int _visit(CaptureNode node, int parentId, Map<int, RNode> nodes) {
    final id = _ids.idFor(node.renderObject);
    final text = _textOf(node);
    final rnode = RNode(
      id: id,
      parentId: parentId,
      kind: node.kind.name,
      tag: 'div',
      style: cssStyleOf(node),
      text: text,
      textId: text == null ? null : _ids.textIdFor(node.renderObject),
    );
    nodes[id] = rnode;
    for (final child in node.children) {
      rnode.childIds.add(_visit(child, id, nodes));
    }
    return id;
  }

  String? _textOf(CaptureNode node) {
    switch (node.kind) {
      case CaptureKind.text:
        return node.text?.text;
      case CaptureKind.editable:
        return node.editable?.text;
      case CaptureKind.icon:
        {
          final codePoint = node.icon?.codePoint;
          return codePoint == null ? null : String.fromCharCode(codePoint);
        }
      case CaptureKind.box:
      case CaptureKind.image:
      case CaptureKind.shape:
        return null;
    }
  }
}
