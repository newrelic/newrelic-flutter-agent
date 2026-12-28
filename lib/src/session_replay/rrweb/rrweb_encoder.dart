/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:ui';

import 'css_style.dart';
import 'node_id_allocator.dart';
import 'rnode.dart';
import 'rrweb_constants.dart';
import 'rrweb_nodes.dart';

/// Writes the rrweb events the native agents emit, as JSON-encodable maps.
class RRWebEncoder {
  static const String metaHref = 'https://newrelic.com';

  Map<String, dynamic> meta(Size size, int timestamp) => <String, dynamic>{
        'type': RRWebEventType.meta,
        'data': <String, dynamic>{'href': metaHref, 'width': size.width.round(), 'height': size.height.round()},
        'timestamp': timestamp,
      };

  /// The whole tree under a document, html, head (holding one style sheet) and body scaffold.
  Map<String, dynamic> fullSnapshot(RTree tree, int timestamp) {
    final css = StringBuffer();
    final root = _subtree(tree, tree.root, css);
    final styleText = textNodeJson(NodeIdAllocator.styleTextId, css.toString(), isStyle: true);
    final style = _scaffold('style', NodeIdAllocator.styleId, [styleText]);
    final head = _scaffold('head', NodeIdAllocator.headId, [style]);
    final body = _scaffold('body', NodeIdAllocator.bodyId, [root]);
    final html = _scaffold('html', NodeIdAllocator.htmlId, [head, body]);
    return <String, dynamic>{
      'type': RRWebEventType.fullSnapshot,
      'data': <String, dynamic>{
        'node': <String, dynamic>{
          'type': RRWebNodeType.document,
          'childNodes': [html],
          'id': NodeIdAllocator.documentId,
        },
        'initialOffset': <String, dynamic>{'top': 0, 'left': 0},
      },
      'timestamp': timestamp,
    };
  }

  /// [data] is a mutation or a touch interaction.
  Map<String, dynamic> incremental(Map<String, dynamic> data, int timestamp) => <String, dynamic>{
        'type': RRWebEventType.incrementalSnapshot,
        'data': data,
        'timestamp': timestamp,
      };

  /// Like the native agents, scaffold elements have no attributes.
  Map<String, dynamic> _scaffold(String tag, int id, List<Map<String, dynamic>> childNodes) => <String, dynamic>{
        'type': RRWebNodeType.element,
        'tagName': tag,
        'childNodes': childNodes,
        'id': id,
      };

  Map<String, dynamic> _subtree(RTree tree, RNode node, StringBuffer css) {
    css.write(' #${node.selector} { ${cssText(node.style)} }');
    final children = <Map<String, dynamic>>[];
    final text = node.text;
    if (text != null) children.add(textNodeJson(node.textId!, text));
    for (final childId in node.childIds) {
      children.add(_subtree(tree, tree.nodes[childId]!, css));
    }
    return elementNodeJson(node, childNodes: children);
  }
}
