import 'package:flutter/widgets.dart';

import '../capture/node_id_registry.dart';
import '../ir/ir_node.dart';
import 'emitted_tree.dart';
import 'event.dart';
import 'serialized_node.dart';

class FullSnapshotBuilder {
  // Fixed ids for the synthetic wrapper, which is the same 7 nodes every
  // frame. Reserved below NodeIdRegistry.contentIdBase (100) so they can
  // never collide with RenderObject-backed content ids. Constant ids keep
  // the wrapper trivially stable across snapshots for diffing.
  static const int _idDocument = 1;
  static const int _idDoctype = 2;
  static const int _idHtml = 3;
  static const int _idHead = 4;
  static const int _idStyle = 5;
  static const int _idStyleText = 6;
  static const int idBody = 7;

  /// Builds the EMITTED (post-flatten) structure for one frame. This is the
  /// single source of truth: [build] materializes the FullSnapshot from it,
  /// and the incremental diff consumes it directly — so the snapshot and the
  /// diff can never drift.
  ///
  /// A node's emitted parent is its nearest bounded ancestor: passthrough
  /// nodes (bounds == null) emit nothing and forward their incoming parent id
  /// unchanged, so their bounded descendants promote up. Coordinates are
  /// parent-local. A paragraph/icon emits a div with its text child first.
  EmittedTree buildEmitted(IRNode irRoot) {
    final tree = EmittedTree(byId: {}, parentOf: {}, rootChildIds: []);
    _emit(irRoot, null, idBody, tree.rootChildIds, tree);
    return tree;
  }

  void _emit(
    IRNode ir,
    IRRect? parentBounds,
    int parentEmittedId,
    List<int> parentChildIds,
    EmittedTree tree,
  ) {
    if (ir.bounds == null) {
      // Passthrough: emit nothing, promote children to the same parent.
      for (final child in ir.children) {
        _emit(child, parentBounds, parentEmittedId, parentChildIds, tree);
      }
      return;
    }

    // Content nodes must be stamped by the walker/registry (>= contentIdBase).
    // An unstamped node (id == 0) would clobber byId and emit a duplicate-id,
    // structurally invalid snapshot — fail loud in debug.
    assert(ir.id >= NodeIdRegistry.contentIdBase,
        'unstamped content node (${ir.renderType}) reached encoder, id=${ir.id}');

    final localBounds = parentBounds == null
        ? ir.bounds!
        : IRRect(
            ir.bounds!.x - parentBounds.x,
            ir.bounds!.y - parentBounds.y,
            ir.bounds!.width,
            ir.bounds!.height,
          );

    // Blocked: an opaque childless leaf (black box). A distinct 'nr-block'
    // class means a block<->unblock flip changes the class, driving a
    // forceReplace in the diff rather than an invalid attributes-only patch
    // over a changed child set. No text child, no descendants (the walker
    // already pruned them).
    if (ir.blocked) {
      tree.byId[ir.id] = EmittedNode.element(
        id: ir.id,
        tagName: 'div',
        attributes: <String, String>{
          'style': _positionStyle(localBounds) + 'background-color:#000000;',
          'data-render': ir.renderType,
          'class': 'nr-block',
          'data-nr-masked': 'block',
        },
        childIds: <int>[],
      );
      tree.parentOf[ir.id] = parentEmittedId;
      parentChildIds.add(ir.id);
      return;
    }

    final attrs = <String, String>{
      'style': _positionStyle(localBounds) + ir.style.toCss(),
      'data-render': ir.renderType,
    };
    if (ir.type == 'paragraph' || ir.type == 'editable') {
      attrs['class'] = 'nr-text';
    }
    if (ir.type == 'icon') attrs['class'] = 'nr-icon';
    if (ir.type == 'image') {
      // Masked images paint a grey box (no pixels are carried today anyway).
      // The attribute is emitted even when unmasked (empty value) so a
      // mask<->unmask flip is a deterministic value change, not an attribute
      // removal a merge-only player might ignore.
      if (ir.masked) {
        attrs['style'] = attrs['style']! + 'background:#CCCCCC;';
        attrs['data-nr-masked'] = 'image';
      } else {
        attrs['data-nr-masked'] = '';
      }
    }

    final childIds = <int>[];
    tree.byId[ir.id] = EmittedNode.element(
      id: ir.id,
      tagName: ir.type == 'image' ? 'img' : 'div',
      attributes: attrs,
      childIds: childIds,
    );
    tree.parentOf[ir.id] = parentEmittedId;
    parentChildIds.add(ir.id);

    final hasText = (ir.type == 'paragraph' ||
            ir.type == 'icon' ||
            ir.type == 'editable') &&
        ir.text != null &&
        ir.text!.isNotEmpty;
    if (hasText) {
      // A text-bearing node must carry a distinct textId (stamped by the
      // walker from a second Expando). Loud in debug; in release we simply
      // omit the text child rather than risk a byId key clobber.
      assert(ir.textId != null,
          'text-bearing node (${ir.renderType}) reached encoder without a textId');
      final tid = ir.textId;
      if (tid != null) {
        // Redact when masked, preserving visual length (rune count, not code
        // units). The div keeps its real font/color CSS; no data-nr-masked on
        // the text node itself.
        final content = ir.masked ? ('*' * ir.text!.runes.length) : ir.text!;
        tree.byId[tid] = EmittedNode.text(id: tid, textContent: content);
        tree.parentOf[tid] = ir.id;
        childIds.add(tid); // text child first
      }
    }

    for (final child in ir.children) {
      _emit(child, ir.bounds, ir.id, childIds, tree);
    }
  }

  /// Viewport (logical px) for a captured IR tree — the first laid-out node.
  Size viewportOf(IRNode irRoot) => _viewportFromIr(irRoot);

  FullSnapshotEvent build(IRNode irRoot, {required int timestamp}) =>
      assemble(buildEmitted(irRoot), _viewportFromIr(irRoot),
          timestamp: timestamp);

  /// Wraps an already-built [EmittedTree] into a FullSnapshot. Lets a caller
  /// that already has the EmittedTree (e.g. the diff path) emit a snapshot
  /// without re-walking.
  FullSnapshotEvent assemble(EmittedTree emitted, Size viewport,
      {required int timestamp}) {
    // Wrapper ids must stay below the content range so they can never collide
    // with RenderObject-backed content ids.
    assert(idBody < NodeIdRegistry.contentIdBase);

    final root = SerializedNode.documentNode(
      id: _idDocument,
      childNodes: [
        SerializedNode.documentTypeNode(id: _idDoctype, name: 'html'),
        SerializedNode.elementNode(
          id: _idHtml,
          tagName: 'html',
          childNodes: [
            SerializedNode.elementNode(
              id: _idHead,
              tagName: 'head',
              childNodes: [
                SerializedNode.elementNode(
                  id: _idStyle,
                  tagName: 'style',
                  childNodes: [
                    SerializedNode.textNode(
                      id: _idStyleText,
                      textContent: _baseCss(viewport),
                    ),
                  ],
                ),
              ],
            ),
            SerializedNode.elementNode(
              id: idBody,
              tagName: 'body',
              attributes: {'style': 'margin:0;padding:0;'},
              childNodes: emitted.materializeRoots(),
            ),
          ],
        ),
      ],
    );

    return FullSnapshotEvent(timestamp: timestamp, node: root);
  }

  String _positionStyle(IRRect b) =>
      'position:absolute;'
      'left:${b.x.toStringAsFixed(1)}px;'
      'top:${b.y.toStringAsFixed(1)}px;'
      'width:${b.width.toStringAsFixed(1)}px;'
      'height:${b.height.toStringAsFixed(1)}px;';

  String _baseCss(Size viewport) =>
      'html,body{margin:0;padding:0;width:${viewport.width.toInt()}px;height:${viewport.height.toInt()}px;}'
      'body{position:relative;overflow:hidden;background:#fff;}'
      '.nr-text{font-family:-apple-system,BlinkMacSystemFont,sans-serif;color:#000;}'
      '.nr-icon{display:flex;align-items:center;justify-content:center;}';

  Size _viewportFromIr(IRNode root) {
    var node = root;
    while (node.bounds == null && node.children.isNotEmpty) {
      node = node.children.first;
    }
    final b = node.bounds;
    if (b == null) return const Size(0, 0);
    return Size(b.width, b.height);
  }
}
