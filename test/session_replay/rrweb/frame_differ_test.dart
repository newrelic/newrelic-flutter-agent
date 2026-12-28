/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/frame_differ.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/node_id_allocator.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/rnode.dart';

const _differ = FrameDiffer();

/// A node whose text child, if any, has id `id + 1000`.
RNode node(int id, int parentId, {Map<String, String>? style, String? text, String kind = 'box'}) => RNode(
      id: id,
      parentId: parentId,
      kind: kind,
      tag: 'div',
      style: style ?? <String, String>{'left': '0px'},
      text: text,
      textId: text == null ? null : id + 1000,
    );

/// [nodes] in pre-order; the first is the root.
RTree treeOf(List<RNode> nodes) {
  final map = <int, RNode>{};
  for (final n in nodes) {
    map[n.id] = n;
    map[n.parentId]?.childIds.add(n.id);
  }
  return RTree(rootId: nodes.first.id, nodes: map, size: const Size(100, 100));
}

RNode root() => node(10, NodeIdAllocator.bodyId);

List<Map<String, dynamic>> _list(Map<String, dynamic> diff, String key) =>
    (diff[key] as List).cast<Map<String, dynamic>>();

List<int> _addedIds(Map<String, dynamic> diff) =>
    _list(diff, 'adds').map((add) => (add['node'] as Map<String, dynamic>)['id'] as int).toList();

void main() {
  test('an RTree whose child precedes its parent fails its pre-order assertion', () {
    final child = node(11, 10);
    final parent = root();
    expect(
      () => RTree(
        rootId: 10,
        nodes: <int, RNode>{11: child, 10: parent},
        size: const Size(100, 100),
      ),
      throwsA(isA<AssertionError>()),
    );
    expect(treeOf([root(), node(11, 10)]).nodes.keys, [10, 11]);
  });

  test('an unchanged frame produces no diff', () {
    expect(_differ.diff(treeOf([root(), node(11, 10)]), treeOf([root(), node(11, 10)])), isNull);
  });

  test('a changed style produces only the changed properties', () {
    final prev = treeOf([
      root(),
      node(11, 10, style: {'left': '0px', 'top': '0px'})
    ]);
    final next = treeOf([
      root(),
      node(11, 10, style: {'left': '5px', 'top': '0px'})
    ]);
    final diff = _differ.diff(prev, next)!;
    expect(diff['source'], 0);
    expect(diff['adds'], isEmpty);
    expect(diff['removes'], isEmpty);
    expect(diff['texts'], isEmpty);
    expect(diff['attributes'], [
      {
        'id': 11,
        'attributes': {
          'id': 'box-11',
          'style': {'left': '5px'},
        },
      },
    ]);
  });

  test('a dropped style property is reset to initial', () {
    final prev = treeOf([
      root(),
      node(11, 10, style: {'left': '0px', 'opacity': '0.5'})
    ]);
    final next = treeOf([
      root(),
      node(11, 10, style: {'left': '0px'})
    ]);
    final diff = _differ.diff(prev, next)!;
    expect(_list(diff, 'attributes').single['attributes'], {
      'id': 'box-11',
      'style': {'opacity': 'initial'},
    });
  });

  test('changed text produces a text record for the text node', () {
    final diff = _differ.diff(
      treeOf([root(), node(11, 10, text: 'a')]),
      treeOf([root(), node(11, 10, text: 'b')]),
    )!;
    expect(diff['texts'], [
      {'id': 1011, 'value': 'b'},
    ]);
    expect(diff['attributes'], isEmpty);
  });

  test('a new node is added to its parent with inline style and no next sibling', () {
    final diff = _differ.diff(treeOf([root()]), treeOf([root(), node(11, 10)]))!;
    expect(diff['adds'], [
      {
        'parentId': 10,
        'nextId': null,
        'node': {
          'type': 2,
          'tagName': 'div',
          'attributes': {'id': 'box-11', 'style': 'left: 0px;'},
          'childNodes': <Object>[],
          'id': 11,
        },
      },
    ]);
    expect(diff['removes'], isEmpty);
  });

  test('a new node with text adds its text child right after it', () {
    final diff = _differ.diff(treeOf([root()]), treeOf([root(), node(11, 10, text: 'hi')]))!;
    final adds = _list(diff, 'adds');
    expect(adds, hasLength(2));
    expect(adds[1], {
      'parentId': 11,
      'nextId': null,
      'node': {'type': 3, 'textContent': 'hi', 'isStyle': false, 'id': 1011},
    });
  });

  test('a new subtree is added parent first', () {
    final diff = _differ.diff(treeOf([root()]), treeOf([root(), node(11, 10), node(12, 11)]))!;
    expect(_addedIds(diff), [11, 12]);
    expect(_list(diff, 'adds')[1]['parentId'], 11);
  });

  test('nodes inserted among siblings are added right to left with the next sibling as nextId', () {
    final prev = treeOf([root(), node(11, 10), node(13, 10)]);
    final next = treeOf([root(), node(11, 10), node(12, 10), node(14, 10), node(13, 10)]);
    final diff = _differ.diff(prev, next)!;
    expect(_addedIds(diff), [14, 12]);
    expect(_list(diff, 'adds').map((add) => add['nextId']).toList(), [13, 14]);
    expect(diff['removes'], isEmpty);
  });

  test('a removed subtree is one remove record for its top node', () {
    final diff = _differ.diff(treeOf([root(), node(11, 10), node(12, 11)]), treeOf([root()]))!;
    expect(diff['removes'], [
      {'parentId': 10, 'id': 11},
    ]);
    expect(diff['adds'], isEmpty);
  });

  test('a node that changes parent is removed from the old one and added to the new one', () {
    final prev = treeOf([root(), node(11, 10), node(12, 11), node(13, 10)]);
    final next = treeOf([root(), node(11, 10), node(13, 10), node(12, 13)]);
    final diff = _differ.diff(prev, next)!;
    expect(diff['removes'], [
      {'parentId': 11, 'id': 12},
    ]);
    expect(_list(diff, 'adds').single['parentId'], 13);
    expect(_addedIds(diff), [12]);
  });

  test('a moved sibling is reseated: removed and added before the sibling that now follows it', () {
    final prev = treeOf([root(), node(11, 10), node(12, 10), node(13, 10)]);
    final next = treeOf([root(), node(13, 10), node(11, 10), node(12, 10)]);
    final diff = _differ.diff(prev, next)!;
    expect(diff['removes'], [
      {'parentId': 10, 'id': 13},
    ]);
    expect(_addedIds(diff), [13]);
    expect(_list(diff, 'adds').single['nextId'], 11);
  });

  test('swapping two siblings reseats one of them', () {
    final prev = treeOf([root(), node(11, 10), node(12, 10)]);
    final next = treeOf([root(), node(12, 10), node(11, 10)]);
    final diff = _differ.diff(prev, next)!;
    expect(diff['removes'], [
      {'parentId': 10, 'id': 11},
    ]);
    expect(_addedIds(diff), [11]);
    expect(_list(diff, 'adds').single['nextId'], isNull);
  });

  test('a node that gains a text child is replaced', () {
    final diff = _differ.diff(treeOf([root(), node(11, 10)]), treeOf([root(), node(11, 10, text: 'x')]))!;
    expect(diff['removes'], [
      {'parentId': 10, 'id': 11},
    ]);
    expect(_addedIds(diff), [11, 1011]);
  });

  test('replacing a node re-adds everything under it', () {
    final prev = treeOf([root(), node(11, 10), node(12, 11)]);
    final next = treeOf([root(), node(11, 10, text: 'x'), node(12, 11)]);
    final diff = _differ.diff(prev, next)!;
    expect(diff['removes'], [
      {'parentId': 10, 'id': 11},
    ]);
    expect(_addedIds(diff), [11, 1011, 12]);
  });

  test('a node whose kind changes is replaced, because its selector changes', () {
    final diff = _differ.diff(treeOf([root(), node(11, 10)]), treeOf([root(), node(11, 10, kind: 'shape')]))!;
    expect(diff['removes'], [
      {'parentId': 10, 'id': 11},
    ]);
    expect(_addedIds(diff), [11]);
  });

  test('a replaced root is removed from the body and the new one added to it', () {
    final diff =
        _differ.diff(treeOf([root(), node(11, 10)]), treeOf([node(20, NodeIdAllocator.bodyId), node(21, 20)]))!;
    expect(diff['removes'], [
      {'parentId': NodeIdAllocator.bodyId, 'id': 10},
    ]);
    final adds = _list(diff, 'adds');
    expect(_addedIds(diff), [20, 21]);
    expect(adds[0]['parentId'], NodeIdAllocator.bodyId);
    expect(adds[0]['nextId'], isNull);
    expect(adds[1]['parentId'], 20);
  });

  test('a child that leaves a re-added parent for a surviving one is added under it after the parent', () {
    final prev = treeOf([root(), node(11, 10), node(12, 11), node(13, 10)]);
    final next = treeOf([root(), node(13, 10), node(12, 13), node(11, 10, text: 'x')]);
    final diff = _differ.diff(prev, next)!;
    expect(diff['removes'], [
      {'parentId': 10, 'id': 11},
    ]);
    expect(_addedIds(diff), [11, 1011, 12]);
    final adds = _list(diff, 'adds');
    expect(adds[0]['parentId'], 10);
    expect(adds[0]['nextId'], isNull);
    expect(adds[2]['parentId'], 13);
    expect(adds[2]['nextId'], isNull);
  });

  test('a node added before a re-added sibling points at it, and that sibling is added earlier', () {
    final prev = treeOf([root(), node(11, 10), node(12, 10), node(13, 10)]);
    final next = treeOf([root(), node(11, 10, text: 'a'), node(12, 10, text: 'b'), node(13, 10)]);
    final diff = _differ.diff(prev, next)!;
    expect(_addedIds(diff), [12, 1012, 11, 1011]);
    final adds = _list(diff, 'adds');
    expect(adds[0]['nextId'], 13);
    expect(adds[2]['nextId'], 12);
    expect(diff['removes'], [
      {'parentId': 10, 'id': 11},
      {'parentId': 10, 'id': 12},
    ]);
  });

  test('a reordered sibling is added again with its descendants after it', () {
    final prev = treeOf([root(), node(11, 10), node(14, 11), node(12, 10), node(15, 12)]);
    final next = treeOf([root(), node(12, 10), node(15, 12), node(11, 10), node(14, 11)]);
    final diff = _differ.diff(prev, next)!;
    expect(diff['removes'], [
      {'parentId': 10, 'id': 11},
    ]);
    expect(_addedIds(diff), [11, 14]);
    final adds = _list(diff, 'adds');
    expect(adds[0]['parentId'], 10);
    expect(adds[0]['nextId'], isNull);
    expect(adds[1]['parentId'], 11);
  });

  group('sheet styles', () {
    Map<int, Map<String, String>> sheetOf(RTree tree) => {for (final e in tree.nodes.entries) e.key: e.value.style};

    test('a re-added node resets properties its style sheet rule sets and its new style lacks', () {
      final prev = treeOf([
        root(),
        node(11, 10, style: {'left': '0px', 'opacity': '0.5'}),
        node(12, 10),
      ]);
      final next = treeOf([
        root(),
        node(12, 10),
        node(11, 10, style: {'left': '0px'}),
      ]);
      final diff = _differ.diff(prev, next, sheetStyles: sheetOf(prev))!;
      final add = _list(diff, 'adds').single;
      expect(add['node']['id'], 11);
      expect(add['node']['attributes']['style'], 'left: 0px; opacity: initial;');
    });

    test('a node that is new to the previous frame is padded when the sheet still has a rule for it', () {
      final prev = treeOf([root()]);
      final next = treeOf([
        root(),
        node(11, 10, style: {'left': '0px'})
      ]);
      final diff = _differ.diff(
        prev,
        next,
        sheetStyles: {
          11: {'left': '3px', 'opacity': '0.5', 'overflow': 'hidden'},
        },
      )!;
      expect(
        _list(diff, 'adds').single['node']['attributes']['style'],
        'left: 0px; opacity: initial; overflow: initial;',
      );
    });

    test('a node with no rule in the sheet gets no resets', () {
      final prev = treeOf([root()]);
      final next = treeOf([
        root(),
        node(11, 10, style: {'left': '0px'})
      ]);
      final diff = _differ.diff(prev, next, sheetStyles: {
        12: {'left': '0px', 'opacity': '0.5'},
      })!;
      expect(_list(diff, 'adds').single['node']['attributes']['style'], 'left: 0px;');
    });

    test('a property already in the new style is not padded', () {
      final prev = treeOf([root()]);
      final next = treeOf([
        root(),
        node(11, 10, style: {'left': '0px', 'opacity': '0.2'})
      ]);
      final diff = _differ.diff(prev, next, sheetStyles: {
        11: {'left': '3px', 'opacity': '0.5'},
      })!;
      expect(_list(diff, 'adds').single['node']['attributes']['style'], 'left: 0px; opacity: 0.2;');
    });
  });
}
