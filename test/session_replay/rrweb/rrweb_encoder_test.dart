/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:convert';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/node_id_allocator.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/rnode.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/rnode_builder.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/rrweb_encoder.dart';

import 'rrweb_test_utils.dart';

void main() {
  final encoder = RRWebEncoder();

  RTree sampleTree() {
    final ids = NodeIdAllocator();
    return RNodeBuilder(ids).build(fakeFrame(
      fakeNode(
        rect: const Rect.fromLTWH(0, 0, 100, 200),
        children: [
          fakeNode(
            kind: CaptureKind.text,
            rect: const Rect.fromLTWH(10, 20, 50, 20),
            text: const CaptureText(text: 'Hi', textAlign: TextAlign.start, style: CaptureTextStyle(fontSize: 14)),
            children: [fakeNode(rect: const Rect.fromLTWH(10, 20, 5, 5))],
          ),
        ],
      ),
    ));
  }

  test('meta carries the viewport in whole pixels and the timestamp', () {
    expect(encoder.meta(const Size(411.4, 842.6), 1234), {
      'type': 4,
      'data': {'href': 'https://newrelic.com', 'width': 411, 'height': 843},
      'timestamp': 1234,
    });
  });

  test('a full snapshot wraps the tree in document, html, head, style and body', () {
    final snapshot = encoder.fullSnapshot(sampleTree(), 1234);
    expect(snapshot['type'], 2);
    expect(snapshot['timestamp'], 1234);
    final data = snapshot['data'] as Map<String, dynamic>;
    expect(data['initialOffset'], {'top': 0, 'left': 0});
    final document = data['node'] as Map<String, dynamic>;
    expect(document['type'], 0);
    expect(document['id'], NodeIdAllocator.documentId);
    final html = (document['childNodes'] as List).single as Map<String, dynamic>;
    expect(html['tagName'], 'html');
    expect(html['id'], NodeIdAllocator.htmlId);
    final head = (html['childNodes'] as List)[0] as Map<String, dynamic>;
    final body = (html['childNodes'] as List)[1] as Map<String, dynamic>;
    expect(head['tagName'], 'head');
    expect(head['id'], NodeIdAllocator.headId);
    expect(body['tagName'], 'body');
    expect(body['id'], NodeIdAllocator.bodyId);
    final style = (head['childNodes'] as List).single as Map<String, dynamic>;
    expect(style['tagName'], 'style');
    expect(style['id'], NodeIdAllocator.styleId);
    final styleText = (style['childNodes'] as List).single as Map<String, dynamic>;
    expect(styleText['type'], 3);
    expect(styleText['isStyle'], true);
    expect(styleText['id'], NodeIdAllocator.styleTextId);
  });

  test('the style sheet holds one rule per element, in tree order', () {
    final snapshot = encoder.fullSnapshot(sampleTree(), 1);
    final css = _styleSheet(snapshot);
    expect(css, contains('#box-7 { position: fixed; left: 0px; top: 0px; width: 100px; height: 200px; }'));
    expect(css, contains('#text-8 { position: fixed; left: 10px; top: 20px; width: 50px; height: 20px;'));
    expect(css.indexOf('#box-7'), lessThan(css.indexOf('#text-8')));
  });

  test('elements carry only an id selector, and a text child comes before element children', () {
    final snapshot = encoder.fullSnapshot(sampleTree(), 1);
    final body = _body(snapshot);
    final root = (body['childNodes'] as List).single as Map<String, dynamic>;
    expect(root['type'], 2);
    expect(root['tagName'], 'div');
    expect(root['attributes'], {'id': 'box-7'});
    expect(root['id'], 7);
    final textElement = (root['childNodes'] as List).single as Map<String, dynamic>;
    expect(textElement['attributes'], {'id': 'text-8'});
    final textChildren = (textElement['childNodes'] as List).cast<Map<String, dynamic>>();
    expect(textChildren, hasLength(2));
    expect(textChildren[0], {'type': 3, 'textContent': 'Hi', 'isStyle': false, 'id': 9});
    expect(textChildren[1]['type'], 2);
    expect(textChildren[1]['attributes'], {'id': 'box-10'});
  });

  test('wraps a mutation as an incremental snapshot', () {
    expect(encoder.incremental({'source': 0, 'adds': []}, 99), {
      'type': 3,
      'data': {'source': 0, 'adds': []},
      'timestamp': 99,
    });
  });

  test('every event is plain json', () {
    expect(() => jsonEncode(encoder.fullSnapshot(sampleTree(), 1)), returnsNormally);
    expect(() => jsonEncode(encoder.meta(const Size(1, 1), 1)), returnsNormally);
  });
}

Map<String, dynamic> _html(Map<String, dynamic> snapshot) {
  final document = (snapshot['data'] as Map<String, dynamic>)['node'] as Map<String, dynamic>;
  return (document['childNodes'] as List).single as Map<String, dynamic>;
}

Map<String, dynamic> _body(Map<String, dynamic> snapshot) =>
    (_html(snapshot)['childNodes'] as List)[1] as Map<String, dynamic>;

String _styleSheet(Map<String, dynamic> snapshot) {
  final head = (_html(snapshot)['childNodes'] as List)[0] as Map<String, dynamic>;
  final style = (head['childNodes'] as List).single as Map<String, dynamic>;
  final text = (style['childNodes'] as List).single as Map<String, dynamic>;
  return text['textContent'] as String;
}
