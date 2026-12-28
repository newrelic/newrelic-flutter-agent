/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/node_id_allocator.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/rnode.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/rnode_builder.dart';

import 'rrweb_test_utils.dart';

void main() {
  late NodeIdAllocator ids;
  late RNodeBuilder builder;

  setUp(() {
    ids = NodeIdAllocator();
    builder = RNodeBuilder(ids);
  });

  test('keeps every box, layout-only ones included, and links parents to children', () {
    final root = newRenderObject();
    final layoutOnly = newRenderObject();
    final leaf = newRenderObject();
    final tree = builder.build(fakeFrame(
      fakeNode(
        renderObject: root,
        rect: const Rect.fromLTWH(0, 0, 100, 200),
        children: [
          fakeNode(renderObject: layoutOnly, children: [fakeNode(renderObject: leaf)]),
        ],
      ),
    ));
    final rootId = ids.idFor(root);
    final layoutId = ids.idFor(layoutOnly);
    final leafId = ids.idFor(leaf);
    expect(tree.rootId, rootId);
    expect(tree.nodes.keys.toList(), [rootId, layoutId, leafId]);
    expect(tree.nodes[rootId]!.parentId, NodeIdAllocator.bodyId);
    expect(tree.nodes[layoutId]!.parentId, rootId);
    expect(tree.nodes[layoutId]!.childIds, [leafId]);
    expect(tree.nodes[rootId]!.childIds, [layoutId]);
    expect(tree.size, const Size(100, 200));
  });

  test('a render object keeps its node id across frames', () {
    final root = newRenderObject();
    final child = newRenderObject();
    RTree build() => builder.build(fakeFrame(fakeNode(renderObject: root, children: [fakeNode(renderObject: child)])));
    final first = build();
    final second = build();
    expect(second.nodes.keys.toList(), first.nodes.keys.toList());
  });

  test('every node is a div named after its kind', () {
    final root = newRenderObject();
    final tree = builder.build(fakeFrame(fakeNode(renderObject: root, kind: CaptureKind.shape)));
    expect(tree.root.tag, 'div');
    expect(tree.root.kind, 'shape');
    expect(tree.root.selector, 'shape-${tree.rootId}');
  });

  test('text, editable and icon nodes get a text child with its own id', () {
    final text = newRenderObject();
    final editable = newRenderObject();
    final icon = newRenderObject();
    final tree = builder.build(fakeFrame(
      fakeNode(children: [
        fakeNode(
          renderObject: text,
          kind: CaptureKind.text,
          text: const CaptureText(text: 'Hello', textAlign: TextAlign.start, style: CaptureTextStyle(fontSize: 14)),
        ),
        fakeNode(
          renderObject: editable,
          kind: CaptureKind.editable,
          editable: const CaptureEditable(
            text: '•••',
            obscureText: true,
            textAlign: TextAlign.start,
            style: CaptureTextStyle(fontSize: 14),
          ),
        ),
        fakeNode(renderObject: icon, kind: CaptureKind.icon, icon: const CaptureIcon(codePoint: 0xe318, size: 24)),
      ]),
    ));
    final textNode = tree.nodes[ids.idFor(text)]!;
    expect(textNode.text, 'Hello');
    expect(textNode.textId, ids.textIdFor(text));
    expect(textNode.textId, isNot(textNode.id));
    expect(tree.nodes[ids.idFor(editable)]!.text, '•••');
    expect(tree.nodes[ids.idFor(icon)]!.text, String.fromCharCode(0xe318));
  });

  test('a masked icon, a blocked text node and a plain box have no text child', () {
    final maskedIcon = newRenderObject();
    final blocked = newRenderObject();
    final box = newRenderObject();
    final tree = builder.build(fakeFrame(
      fakeNode(children: [
        fakeNode(renderObject: maskedIcon, kind: CaptureKind.icon, icon: const CaptureIcon(codePoint: null, size: 24)),
        fakeNode(renderObject: blocked, kind: CaptureKind.text, blocked: true),
        fakeNode(renderObject: box),
      ]),
    ));
    for (final renderObject in [maskedIcon, blocked, box]) {
      final node = tree.nodes[ids.idFor(renderObject)]!;
      expect(node.text, isNull);
      expect(node.textId, isNull);
    }
  });

  test('carries the node css', () {
    final root = newRenderObject();
    final tree = builder.build(fakeFrame(fakeNode(
      renderObject: root,
      rect: const Rect.fromLTWH(0, 0, 100, 200),
      style: const CaptureStyle(opacity: 0),
    )));
    expect(tree.root.style['opacity'], '0');
    expect(tree.root.style['width'], '100px');
  });
}
