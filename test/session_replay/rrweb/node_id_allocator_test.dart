/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/node_id_allocator.dart';

import 'rrweb_test_utils.dart';

void main() {
  test('gives a render object the same id every time', () {
    final ids = NodeIdAllocator();
    final box = newRenderObject();
    expect(ids.idFor(box), ids.idFor(box));
  });

  test('gives different render objects different ids', () {
    final ids = NodeIdAllocator();
    expect(ids.idFor(newRenderObject()), isNot(ids.idFor(newRenderObject())));
  });

  test('starts after the reserved scaffold ids', () {
    final ids = NodeIdAllocator();
    expect(ids.idFor(newRenderObject()), 7);
    expect(NodeIdAllocator.bodyId, lessThan(7));
  });

  test('a text id is stable and never equals an element id', () {
    final ids = NodeIdAllocator();
    final box = newRenderObject();
    final id = ids.idFor(box);
    final textId = ids.textIdFor(box);
    expect(textId, isNot(id));
    expect(ids.textIdFor(box), textId);
    expect(ids.idFor(newRenderObject()), isNot(textId));
  });

  test('a new session starts over and shares nothing with another', () {
    final box = newRenderObject();
    final first = NodeIdAllocator();
    first.idFor(newRenderObject());
    first.idFor(newRenderObject());
    final second = NodeIdAllocator();
    expect(second.idFor(box), 7);
    expect(first.idFor(box), isNot(7));
  });
}
