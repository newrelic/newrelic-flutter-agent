/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/gestures.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/node_id_allocator.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/touch_encoder.dart';

import 'rrweb_test_utils.dart';

void main() {
  late NodeIdAllocator ids;
  late int now;
  late TouchEncoder encoder;
  late CaptureFrame frame;
  final rootBox = newRenderObject();
  final button = newRenderObject();
  final secret = newRenderObject();
  final blocked = newRenderObject();

  setUp(() {
    ids = NodeIdAllocator();
    now = 1000;
    encoder = TouchEncoder(ids: ids, clock: () => now);
    frame = fakeFrame(
      fakeNode(
        renderObject: rootBox,
        rect: const Rect.fromLTWH(0, 0, 100, 200),
        children: [
          fakeNode(renderObject: button, rect: const Rect.fromLTWH(10, 10, 50, 50)),
          fakeNode(renderObject: secret, rect: const Rect.fromLTWH(10, 100, 50, 50), touchMasked: true),
          fakeNode(renderObject: blocked, rect: const Rect.fromLTWH(70, 100, 20, 50), blocked: true),
        ],
      ),
    );
    encoder.frame = frame;
  });

  HitNode hitTreeOf(CaptureFrame f) => HitNode.of(f.root, ids);

  PointerEvent down(Offset position, {int pointer = 1}) => PointerDownEvent(pointer: pointer, position: position);
  PointerEvent move(Offset position, {int pointer = 1}) => PointerMoveEvent(pointer: pointer, position: position);
  PointerEvent up(Offset position, {int pointer = 1}) => PointerUpEvent(pointer: pointer, position: position);

  test('hit-testing picks the deepest, last-painted node under the point', () {
    final tree = hitTreeOf(frame);
    expect(tree.hit(const Offset(20, 20))!.nodeId, ids.idFor(button));
    expect(tree.hit(const Offset(5, 5))!.nodeId, ids.idFor(rootBox));
    expect(tree.hit(const Offset(500, 500)), isNull);
  });

  test('the encoder keeps a copy of the frame, not the frame', () {
    final id = ids.idFor(button);
    frame.root.children.clear();
    expect((encoder.handle(down(const Offset(20, 20))).single['data'] as Map)['id'], id);
    expect(encoder.handle(down(const Offset(20, 120), pointer: 2)), isEmpty);
  });

  test('an ignored event returns one shared, unmodifiable empty list', () {
    final hover = PointerHoverEvent(position: const Offset(20, 20));
    final first = encoder.handle(hover);
    final second = encoder.handle(PointerHoverEvent(position: const Offset(30, 30)));
    expect(first, isEmpty);
    expect(identical(first, second), isTrue);
    expect(() => first.add(<String, dynamic>{}), throwsUnsupportedError);
    expect(encoder.handle(down(const Offset(20, 20))), hasLength(1));
    expect(encoder.handle(up(const Offset(20, 20))), hasLength(1));
    expect(encoder.flush(), isNot(same(encoder.flush())));
  });

  test('a tap is a touch start and a touch end on the node under it', () {
    final id = ids.idFor(button);
    expect(encoder.handle(down(const Offset(20, 20))), [
      {
        'type': 3,
        'timestamp': 1000,
        'data': {'source': 2, 'type': 7, 'id': id, 'x': 20.0, 'y': 20.0},
      },
    ]);
    now = 1080;
    expect(encoder.handle(up(const Offset(21, 22))), [
      {
        'type': 3,
        'timestamp': 1080,
        'data': {'source': 2, 'type': 9, 'id': id, 'x': 21.0, 'y': 22.0},
      },
    ]);
  });

  test('moves are batched, with offsets relative to the last move, and flushed before the end', () {
    final id = ids.idFor(button);
    encoder.handle(down(const Offset(20, 20)));
    now = 1100;
    expect(encoder.handle(move(const Offset(25, 25))), isEmpty);
    now = 1150;
    expect(encoder.handle(move(const Offset(30, 30))), isEmpty);
    now = 1200;
    final events = encoder.handle(up(const Offset(30, 30)));
    expect(events, hasLength(2));
    expect(events[0], {
      'type': 3,
      'timestamp': 1150,
      'data': {
        'source': 6,
        'positions': [
          {'id': id, 'x': 25.0, 'y': 25.0, 'timeOffset': -50},
          {'id': id, 'x': 30.0, 'y': 30.0, 'timeOffset': 0},
        ],
      },
    });
    expect((events[1]['data'] as Map)['type'], 9);
  });

  test('buffered moves are flushed once they are older than the flush interval', () {
    encoder.handle(down(const Offset(20, 20)));
    now = 1100;
    expect(encoder.handle(move(const Offset(25, 25))), isEmpty);
    now = 1700;
    final events = encoder.handle(move(const Offset(26, 26)));
    expect(events, hasLength(1));
    expect(((events.single['data'] as Map)['positions'] as List), hasLength(2));
    expect(encoder.flush(), isEmpty);
  });

  test('flush returns moves that are still buffered', () {
    encoder.handle(down(const Offset(20, 20)));
    now = 1100;
    encoder.handle(move(const Offset(25, 25)));
    final events = encoder.flush();
    expect(events, hasLength(1));
    expect((events.single['data'] as Map)['source'], 6);
    expect(encoder.flush(), isEmpty);
  });

  test('a touch that starts in a touch-masked region is dropped, with its moves and end', () {
    expect(encoder.handle(down(const Offset(20, 120))), isEmpty);
    expect(encoder.handle(move(const Offset(25, 125))), isEmpty);
    expect(encoder.handle(up(const Offset(25, 125))), isEmpty);
    expect(encoder.flush(), isEmpty);
  });

  test('a touch that starts in a blocked region is dropped', () {
    expect(encoder.handle(down(const Offset(75, 120))), isEmpty);
    expect(encoder.handle(up(const Offset(75, 120))), isEmpty);
  });

  test('a touch is dropped when there is no frame to check it against', () {
    encoder.frame = null;
    expect(encoder.handle(down(const Offset(20, 20))), isEmpty);
    expect(encoder.handle(up(const Offset(20, 20))), isEmpty);
  });

  test('a cancelled touch ends like a lifted one', () {
    encoder.handle(down(const Offset(20, 20)));
    final events = encoder.handle(PointerCancelEvent(pointer: 1, position: const Offset(22, 22)));
    expect((events.single['data'] as Map)['type'], 9);
  });

  test('two fingers are tracked separately', () {
    encoder.handle(down(const Offset(20, 20), pointer: 1));
    expect(encoder.handle(down(const Offset(20, 120), pointer: 2)), isEmpty);
    final events = encoder.handle(up(const Offset(20, 20), pointer: 1));
    expect((events.single['data'] as Map)['type'], 9);
    expect(encoder.handle(up(const Offset(20, 120), pointer: 2)), isEmpty);
  });

  test('reset forgets touches in progress', () {
    encoder.handle(down(const Offset(20, 20)));
    encoder.reset();
    expect(encoder.handle(up(const Offset(20, 20))), isEmpty);
  });

  group('clipping', () {
    final root = newRenderObject();
    final pad = newRenderObject();
    final viewport = newRenderObject();
    final item = newRenderObject();

    CaptureFrame scrollFrame({required bool clips}) => fakeFrame(
          fakeNode(
            renderObject: root,
            rect: const Rect.fromLTWH(0, 0, 100, 1000),
            children: [
              fakeNode(renderObject: pad, rect: const Rect.fromLTWH(0, 100, 100, 200), touchMasked: true),
              fakeNode(
                renderObject: viewport,
                rect: const Rect.fromLTWH(0, 300, 100, 500),
                style: CaptureStyle(clips: clips),
                children: [fakeNode(renderObject: item, rect: const Rect.fromLTWH(0, 250, 100, 100))],
              ),
            ],
          ),
        );

    test('a child clipped away by its parent is not hit outside the parent', () {
      final frame = scrollFrame(clips: true);
      expect(hitTreeOf(frame).hit(const Offset(50, 270))!.nodeId, ids.idFor(pad));
      expect(hitTreeOf(frame).hit(const Offset(50, 320))!.nodeId, ids.idFor(item));
    });

    test('a touch on a masked region under a clipped-away list item is dropped', () {
      encoder.frame = scrollFrame(clips: true);
      expect(encoder.handle(down(const Offset(50, 270))), isEmpty);
      expect(encoder.handle(up(const Offset(50, 270))), isEmpty);
      expect(encoder.handle(down(const Offset(50, 320), pointer: 2)), hasLength(1));
    });

    test('a parent that does not clip does not hide a child outside its rect', () {
      expect(hitTreeOf(scrollFrame(clips: false)).hit(const Offset(50, 270))!.nodeId, ids.idFor(item));
    });

    test('overlapping siblings: the last painted one wins', () {
      final first = newRenderObject();
      final second = newRenderObject();
      final frame = fakeFrame(
        fakeNode(
          renderObject: root,
          rect: const Rect.fromLTWH(0, 0, 100, 200),
          children: [
            fakeNode(renderObject: first, rect: const Rect.fromLTWH(0, 0, 50, 50)),
            fakeNode(renderObject: second, rect: const Rect.fromLTWH(25, 25, 50, 50)),
          ],
        ),
      );
      expect(hitTreeOf(frame).hit(const Offset(30, 30))!.nodeId, ids.idFor(second));
      expect(hitTreeOf(frame).hit(const Offset(10, 10))!.nodeId, ids.idFor(first));
    });
  });
}
