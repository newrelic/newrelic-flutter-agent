/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/gestures.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/node_id_allocator.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/replay_route_signals.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/session_replay_recorder.dart';

import 'rrweb_test_utils.dart';

void main() {
  late NodeIdAllocator ids;
  late List<List<Map<String, dynamic>>> batches;
  late int now;
  late SessionReplayRecorder recorder;
  late int failOnCall;
  late RenderObjectPair objects;

  setUp(() {
    ids = NodeIdAllocator();
    batches = <List<Map<String, dynamic>>>[];
    now = 1000;
    objects = RenderObjectPair();
    recorder = SessionReplayRecorder(
      onEvents: batches.add,
      clock: () => now,
      ids: ids,
      attachPointerRoute: false,
    )..start();
  });

  // The route signals are static, so a recorder left running would keep listening.
  tearDown(() => recorder.stop());

  CaptureFrame frame({
    int ts = 1000,
    Size size = const Size(100, 200),
    Rect childRect = const Rect.fromLTWH(0, 0, 10, 10),
    bool childTouchMasked = false,
  }) {
    return fakeFrame(
      fakeNode(
        renderObject: objects.root,
        rect: Offset.zero & size,
        children: [
          fakeNode(renderObject: objects.child, rect: childRect, touchMasked: childTouchMasked),
        ],
      ),
      timestampMs: ts,
      size: size,
    );
  }

  List<int> types(List<Map<String, dynamic>> events) => events.map((e) => e['type'] as int).toList();
  List<Map<String, dynamic>> allEvents() => batches.expand((batch) => batch).toList();

  test('the first frame is a meta followed by a full snapshot with the same timestamp', () {
    recorder.onFrame(frame(ts: 1234));
    expect(batches, hasLength(1));
    expect(types(batches.single), [4, 2]);
    expect(batches.single[0]['timestamp'], 1234);
    expect(batches.single[1]['timestamp'], 1234);
    expect((batches.single[0]['data'] as Map)['width'], 100);
  });

  test('an unchanged frame emits nothing', () {
    recorder.onFrame(frame());
    recorder.onFrame(frame(ts: 2000));
    recorder.onFrame(frame(ts: 3000));
    expect(batches, hasLength(1));
  });

  test('a changed frame emits one mutation', () {
    recorder.onFrame(frame());
    recorder.onFrame(frame(ts: 2000, childRect: const Rect.fromLTWH(5, 0, 10, 10)));
    expect(batches, hasLength(2));
    expect(types(batches[1]), [3]);
    expect((batches[1].single['data'] as Map)['source'], 0);
    expect(batches[1].single['timestamp'], 2000);
  });

  test('a route change takes a new snapshot on the next frame, once', () {
    recorder.onFrame(frame());
    recorder.requestFullSnapshot();
    recorder.onFrame(frame(ts: 2000));
    recorder.onFrame(frame(ts: 3000));
    expect(batches, hasLength(2));
    expect(types(batches[1]), [4, 2]);
  });

  test('a snapshot is taken at each 60 second boundary after the first frame, even if nothing changed', () {
    recorder.onFrame(frame());
    expect(batches, hasLength(1));
    recorder.onFrame(frame(ts: 30000));
    recorder.onFrame(frame(ts: 60999));
    expect(batches, hasLength(1));
    recorder.onFrame(frame(ts: 61000));
    expect(batches, hasLength(2));
    expect(types(batches[1]), [4, 2]);
    expect(batches[1][0]['timestamp'], 61000);
    expect(batches[1][1]['timestamp'], 61000);
    recorder.onFrame(frame(ts: 62000));
    expect(batches, hasLength(2));
    recorder.onFrame(frame(ts: 121000));
    expect(batches, hasLength(3));
    expect(types(batches[2]), [4, 2]);
    expect(batches[2][0]['timestamp'], batches[2][1]['timestamp']);
  });

  test('a route snapshot does not move the periodic cadence', () {
    recorder.onFrame(frame());
    recorder.requestFullSnapshot();
    recorder.onFrame(frame(ts: 30000));
    expect(batches, hasLength(2));
    recorder.onFrame(frame(ts: 61000));
    expect(batches, hasLength(3), reason: '61000 is the anchored boundary, not 90000');
    expect(types(batches[2]), [4, 2]);
  });

  test('a long gap between frames catches up with one snapshot, not a burst', () {
    recorder.onFrame(frame());
    recorder.onFrame(frame(ts: 200000));
    expect(batches, hasLength(2));
    expect(types(batches[1]), [4, 2]);
    recorder.onFrame(frame(ts: 201000));
    expect(batches, hasLength(2));
  });

  test('the snapshot interval is configurable', () {
    final fast = SessionReplayRecorder(
      onEvents: batches.add,
      clock: () => now,
      ids: ids,
      attachPointerRoute: false,
      snapshotInterval: const Duration(seconds: 10),
    )..start();
    fast.onFrame(frame());
    fast.onFrame(frame(ts: 10999));
    expect(batches, hasLength(1));
    fast.onFrame(frame(ts: 11000));
    expect(batches, hasLength(2));
    expect(types(batches[1]), [4, 2]);
  });

  test('a snapshot interval that is not positive is rejected', () {
    expect(() => SessionReplayRecorder(onEvents: (_) {}, snapshotInterval: Duration.zero), throwsAssertionError);
  });

  test('a new size takes a snapshot only once it has held for a second frame', () {
    recorder.onFrame(frame());
    const rotated = Size(200, 100);
    recorder.onFrame(frame(ts: 2000, size: rotated));
    expect(types(batches[1]), [3], reason: 'the first frame at the new size is only diffed');
    recorder.onFrame(frame(ts: 3000, size: rotated));
    expect(types(batches[2]), [4, 2]);
    expect((batches[2][0]['data'] as Map)['width'], 200);
    recorder.onFrame(frame(ts: 4000, size: rotated));
    expect(batches, hasLength(3));
  });

  test('a size that flickers and goes back takes no snapshot', () {
    recorder.onFrame(frame());
    recorder.onFrame(frame(ts: 2000, size: const Size(200, 100)));
    recorder.onFrame(frame(ts: 3000));
    expect(allEvents().where((e) => e['type'] == 2), hasLength(1));
  });

  test('event timestamps never go backwards', () {
    recorder.onFrame(frame(ts: 5000));
    recorder.onFrame(frame(ts: 4000, childRect: const Rect.fromLTWH(5, 0, 10, 10)));
    expect(batches[1].single['timestamp'], 5000);
  });

  test('a stopped recorder emits nothing; a restart begins with a snapshot', () {
    recorder.onFrame(frame());
    recorder.stop();
    recorder.onFrame(frame(ts: 2000));
    expect(batches, hasLength(1));
    recorder.start();
    recorder.onFrame(frame(ts: 3000));
    expect(types(batches[1]), [4, 2]);
  });

  test('a restart anchors the periodic cadence to its first frame', () {
    recorder.onFrame(frame());
    recorder.stop();
    recorder.start();
    recorder.onFrame(frame(ts: 50000));
    expect(batches, hasLength(2));
    recorder.onFrame(frame(ts: 61000));
    expect(batches, hasLength(2), reason: 'the old anchor of 61000 was forgotten');
    recorder.onFrame(frame(ts: 110000));
    expect(batches, hasLength(3));
  });

  test('start and stop are idempotent', () {
    recorder.start();
    recorder.onFrame(frame());
    expect(batches, hasLength(1));
    recorder.stop();
    recorder.stop();
    expect(recorder.isRunning, isFalse);
    recorder.onFrame(frame(ts: 2000));
    expect(batches, hasLength(1));
    recorder.start();
    recorder.start();
    expect(recorder.isRunning, isTrue);
    recorder.onFrame(frame(ts: 3000));
    expect(types(batches[1]), [4, 2]);
  });

  group('route signals', () {
    test('start() attaches: a transition holds the frames and the settle takes a snapshot', () {
      recorder.onFrame(frame());
      ReplayRouteSignals.transitionStart();
      recorder.onFrame(frame(ts: 1100, childRect: const Rect.fromLTWH(5, 0, 10, 10)));
      expect(batches, hasLength(1), reason: 'held');
      ReplayRouteSignals.routeSettled();
      recorder.onFrame(frame(ts: 1200));
      expect(batches, hasLength(2));
      expect(types(batches[1]), [4, 2]);
    });

    test('stop() detaches: a signal after it is ignored, and a hold from before it is not carried over', () {
      recorder.onFrame(frame());
      ReplayRouteSignals.transitionStart();
      recorder.stop();
      ReplayRouteSignals.routeSettled();
      recorder.start();
      recorder.onFrame(frame(ts: 1100));
      recorder.onFrame(frame(ts: 1200, childRect: const Rect.fromLTWH(5, 0, 10, 10)));
      expect(batches.length, 3, reason: 'snapshot, then a mutation: nothing is held');
    });

    test('stop() does not detach a recorder that attached later', () {
      final later = SessionReplayRecorder(
        onEvents: batches.add,
        clock: () => now,
        attachPointerRoute: false,
      )..start();
      addTearDown(later.stop);
      recorder.stop();
      later.onFrame(frame());
      ReplayRouteSignals.transitionStart();
      later.onFrame(frame(ts: 1100, childRect: const Rect.fromLTWH(5, 0, 10, 10)));
      expect(batches, hasLength(1), reason: 'the later recorder is still attached and holds');
    });
  });

  group('holding for a route transition', () {
    const moved = Rect.fromLTWH(5, 0, 10, 10);

    test('a held frame emits nothing, and the snapshot after the settle is a meta and a full snapshot', () {
      recorder.onFrame(frame());
      recorder.holdForTransition();
      recorder.onFrame(frame(ts: 1100, childRect: moved));
      recorder.onFrame(frame(ts: 1200, childRect: const Rect.fromLTWH(9, 0, 10, 10)));
      expect(batches, hasLength(1), reason: 'no diff and no snapshot while the transition runs');
      recorder.transitionSettled();
      recorder.onFrame(frame(ts: 1300, childRect: moved));
      expect(batches, hasLength(2));
      expect(types(batches[1]), [4, 2]);
      expect(batches[1][0]['timestamp'], 1300);
      expect(batches[1][1]['timestamp'], 1300);
      recorder.onFrame(frame(ts: 1400, childRect: moved));
      expect(batches, hasLength(2), reason: 'the hold is over and the screen is unchanged');
    });

    test('an unchanged frame after the settle still takes the snapshot', () {
      recorder.onFrame(frame());
      recorder.holdForTransition();
      recorder.onFrame(frame(ts: 1100));
      recorder.transitionSettled();
      recorder.onFrame(frame(ts: 1200));
      expect(types(batches[1]), [4, 2]);
    });

    test('without a settle, frames inside the hold window emit nothing and the first one past it snapshots', () {
      final held = SessionReplayRecorder(
        onEvents: batches.add,
        clock: () => now,
        ids: ids,
        attachPointerRoute: false,
        maxTransitionHold: const Duration(seconds: 2),
      )..start();
      held.onFrame(frame());
      held.holdForTransition();
      held.onFrame(frame(ts: 2000, childRect: moved));
      held.onFrame(frame(ts: 3000, childRect: moved));
      held.onFrame(frame(ts: 3999, childRect: moved));
      expect(batches, hasLength(1), reason: 'the window runs from the first held frame, at 2000');
      held.onFrame(frame(ts: 4000, childRect: moved));
      expect(batches, hasLength(2));
      expect(types(batches[1]), [4, 2]);
      expect(batches[1][0]['timestamp'], 4000);
      expect(batches[1][1]['timestamp'], 4000);
      held.onFrame(frame(ts: 5000, childRect: moved));
      expect(batches, hasLength(2), reason: 'one snapshot ends the hold');
    });

    test('a hold before start or after stop has no effect', () {
      final idle = SessionReplayRecorder(onEvents: batches.add, clock: () => now, attachPointerRoute: false);
      idle.holdForTransition();
      idle.start();
      idle.onFrame(frame());
      expect(batches, hasLength(1), reason: 'the first frame is not held');

      recorder.stop();
      recorder.holdForTransition();
      recorder.start();
      final before = batches.length;
      recorder.onFrame(frame(ts: 2000));
      expect(batches, hasLength(before + 1));
      expect(types(batches.last), [4, 2]);
    });

    test('stop clears a hold, and the restart begins with a snapshot', () {
      recorder.onFrame(frame());
      recorder.holdForTransition();
      recorder.onFrame(frame(ts: 1100));
      recorder.stop();
      recorder.start();
      recorder.onFrame(frame(ts: 2000));
      expect(batches, hasLength(2));
      expect(types(batches[1]), [4, 2]);
      recorder.onFrame(frame(ts: 2100, childRect: moved));
      expect(types(batches[2]), [3], reason: 'no leftover hold swallows the frame');
    });

    test('a held frame does not move the periodic cadence', () {
      recorder.onFrame(frame());
      recorder.holdForTransition();
      recorder.onFrame(frame(ts: 30000));
      recorder.transitionSettled();
      recorder.onFrame(frame(ts: 31000));
      expect(batches, hasLength(2));
      recorder.onFrame(frame(ts: 60999));
      expect(batches, hasLength(2));
      recorder.onFrame(frame(ts: 61000));
      expect(batches, hasLength(3), reason: '61000 is still the anchored boundary');
      expect(types(batches[2]), [4, 2]);
    });

    test('a boundary frame that is held is caught up by the next frame', () {
      recorder.onFrame(frame());
      recorder.holdForTransition();
      recorder.onFrame(frame(ts: 61000));
      expect(batches, hasLength(1));
      recorder.transitionSettled();
      recorder.onFrame(frame(ts: 61500));
      expect(batches, hasLength(2));
      recorder.onFrame(frame(ts: 62000));
      expect(batches, hasLength(2), reason: 'the missed boundary produced no second snapshot');
    });

    test('overlapping transitions hold until the last one settles', () {
      recorder.onFrame(frame());
      recorder.holdForTransition();
      recorder.holdForTransition();
      recorder.transitionSettled();
      recorder.onFrame(frame(ts: 1100, childRect: moved));
      expect(batches, hasLength(1), reason: 'the second transition is still running');
      recorder.transitionSettled();
      recorder.onFrame(frame(ts: 1200, childRect: moved));
      expect(batches, hasLength(2));
      expect(types(batches[1]), [4, 2]);
      recorder.onFrame(frame(ts: 1300, childRect: moved));
      expect(batches, hasLength(2));
    });

    test('a snapshot request during a hold waits for the hold to end', () {
      recorder.onFrame(frame());
      recorder.holdForTransition();
      recorder.requestFullSnapshot();
      recorder.onFrame(frame(ts: 1100, childRect: moved));
      expect(batches, hasLength(1), reason: 'a removed route does not end the transition that is running');
      recorder.transitionSettled();
      recorder.onFrame(frame(ts: 1200, childRect: moved));
      expect(batches, hasLength(2));
      expect(types(batches[1]), [4, 2]);
      recorder.onFrame(frame(ts: 1300, childRect: moved));
      expect(batches, hasLength(2), reason: 'one snapshot covers both requests');
    });

    test('a settle with no hold takes a snapshot and does not stop the next hold from holding', () {
      recorder.onFrame(frame());
      recorder.transitionSettled();
      recorder.onFrame(frame(ts: 1100));
      expect(types(batches[1]), [4, 2]);
      recorder.holdForTransition();
      recorder.onFrame(frame(ts: 1200, childRect: moved));
      expect(batches, hasLength(2), reason: 'an earlier stray settle must not have left a negative count');
    });

    test('the hold limit clears every pending transition', () {
      recorder.onFrame(frame());
      recorder.holdForTransition();
      recorder.holdForTransition();
      recorder.onFrame(frame(ts: 2000, childRect: moved));
      recorder.onFrame(frame(ts: 4000, childRect: moved));
      expect(batches, hasLength(2));
      expect(types(batches[1]), [4, 2]);
      recorder.holdForTransition();
      recorder.onFrame(frame(ts: 4100, childRect: const Rect.fromLTWH(9, 0, 10, 10)));
      expect(batches, hasLength(2));
      recorder.transitionSettled();
      recorder.onFrame(frame(ts: 4200, childRect: const Rect.fromLTWH(9, 0, 10, 10)));
      expect(batches, hasLength(3), reason: 'one settle ends the one hold taken after the limit');
    });

    test('stop clears every pending transition', () {
      recorder.onFrame(frame());
      recorder.holdForTransition();
      recorder.holdForTransition();
      recorder.stop();
      recorder.start();
      recorder.onFrame(frame(ts: 2000));
      recorder.onFrame(frame(ts: 2100, childRect: moved));
      expect(batches, hasLength(3));
      expect(types(batches[2]), [3]);
    });

    test('a hold time that is not positive is rejected', () {
      expect(() => SessionReplayRecorder(onEvents: (_) {}, maxTransitionHold: Duration.zero), throwsAssertionError);
    });
  });

  group('when the sink throws', () {
    late List<List<Map<String, dynamic>>> received;
    late int calls;
    late SessionReplayRecorder flaky;

    setUp(() {
      received = <List<Map<String, dynamic>>>[];
      calls = 0;
      flaky = SessionReplayRecorder(
        onEvents: (events) {
          calls++;
          if (calls == failOnCall) throw StateError('sink failed');
          received.add(events);
        },
        clock: () => now,
        ids: ids,
        attachPointerRoute: false,
      )..start();
    });

    test('a failed first frame is followed by a full snapshot even if nothing changed', () {
      failOnCall = 1;
      flaky.onFrame(frame());
      expect(received, isEmpty);
      flaky.onFrame(frame(ts: 2000));
      expect(received, hasLength(1));
      expect(types(received.single), [4, 2]);
      expect(received.single[0]['timestamp'], received.single[1]['timestamp']);
    });

    test('a failed diff is followed by a full snapshot, not another diff', () {
      failOnCall = 2;
      flaky.onFrame(frame());
      flaky.onFrame(frame(ts: 2000, childRect: const Rect.fromLTWH(5, 0, 10, 10)));
      flaky.onFrame(frame(ts: 3000, childRect: const Rect.fromLTWH(5, 0, 10, 10)));
      expect(received, hasLength(2));
      expect(types(received[0]), [4, 2]);
      expect(types(received[1]), [4, 2]);
    });
  });

  group('touches after a failed frame', () {
    test('hit-test against the last frame the sink accepted', () {
      final received = <List<Map<String, dynamic>>>[];
      var calls = 0;
      final flaky = SessionReplayRecorder(
        onEvents: (events) {
          calls++;
          if (calls == 2) throw StateError('sink failed');
          received.add(events);
        },
        clock: () => now,
        ids: ids,
        attachPointerRoute: false,
      )..start();
      addTearDown(flaky.stop);

      flaky.onFrame(frame());
      // The player never got this frame, where the touched node is touch-masked.
      flaky.onFrame(frame(ts: 2000, childRect: const Rect.fromLTWH(1, 0, 10, 10), childTouchMasked: true));
      flaky.handlePointer(PointerDownEvent(pointer: 1, position: const Offset(5, 5)));
      flaky.handlePointer(PointerUpEvent(pointer: 1, position: const Offset(5, 5)));

      final touches = received.expand((batch) => batch).where((e) => (e['data'] as Map)['source'] == 2).toList();
      expect(touches, hasLength(2));
      expect((touches.first['data'] as Map)['id'], ids.idFor(objects.child));
    });
  });

  test('a node that is added again resets properties the snapshot style sheet set on it', () {
    final first = newRenderObject();
    final second = newRenderObject();
    CaptureFrame swapFrame(int ts, {required bool firstIsDimmed, required bool swapped}) {
      final dimmed = fakeNode(
        renderObject: first,
        style: firstIsDimmed ? const CaptureStyle(opacity: 0.5) : CaptureStyle.none,
      );
      final plain = fakeNode(renderObject: second);
      return fakeFrame(
        fakeNode(renderObject: objects.root, rect: const Rect.fromLTWH(0, 0, 100, 200), children: [
          if (swapped) ...[plain, dimmed] else ...[dimmed, plain],
        ]),
        timestampMs: ts,
      );
    }

    recorder.onFrame(swapFrame(1000, firstIsDimmed: true, swapped: false));
    recorder.onFrame(swapFrame(2000, firstIsDimmed: false, swapped: true));
    final mutation = batches[1].single['data'] as Map<String, dynamic>;
    final adds = (mutation['adds'] as List).cast<Map<String, dynamic>>();
    expect(adds, hasLength(1));
    expect((adds.single['node'] as Map)['id'], ids.idFor(first));
    final style = ((adds.single['node'] as Map)['attributes'] as Map)['style'] as String;
    expect(style, contains('opacity: initial;'));
  });

  test('touches are recorded against the last frame, with the node id of what was touched', () {
    recorder.handlePointer(PointerDownEvent(pointer: 1, position: const Offset(5, 5)));
    expect(batches, isEmpty, reason: 'no frame yet, so the touch is dropped');
    recorder.onFrame(frame());
    recorder.handlePointer(PointerDownEvent(pointer: 2, position: const Offset(5, 5)));
    recorder.handlePointer(PointerUpEvent(pointer: 2, position: const Offset(5, 5)));
    final touches = allEvents().where((e) => (e['data'] as Map)['source'] == 2).toList();
    expect(touches, hasLength(2));
    expect((touches[0]['data'] as Map)['id'], ids.idFor(objects.child));
    expect((touches[0]['data'] as Map)['type'], 7);
    expect((touches[1]['data'] as Map)['type'], 9);
  });

  test('touch-masked regions are dropped', () {
    recorder.onFrame(frame(childTouchMasked: true));
    recorder.handlePointer(PointerDownEvent(pointer: 1, position: const Offset(5, 5)));
    recorder.handlePointer(PointerUpEvent(pointer: 1, position: const Offset(5, 5)));
    expect(allEvents().where((e) => (e['data'] as Map)['source'] == 2), isEmpty);
  });

  test('buffered moves go out ahead of the next frame so play order holds', () {
    recorder.onFrame(frame());
    recorder.handlePointer(PointerDownEvent(pointer: 1, position: const Offset(5, 5)));
    now = 1100;
    recorder.handlePointer(PointerMoveEvent(pointer: 1, position: const Offset(6, 6)));
    now = 1200;
    recorder.onFrame(frame(ts: 1200, childRect: const Rect.fromLTWH(5, 0, 10, 10)));
    final timestamps = allEvents().map((e) => e['timestamp'] as int).toList();
    final sorted = List<int>.from(timestamps)..sort();
    expect(timestamps, sorted);
    final lastBatch = batches.last;
    expect((lastBatch.first['data'] as Map)['source'], 6);
    expect((lastBatch.last['data'] as Map)['source'], 0);
  });
}

/// The two render objects every frame in these tests is made of.
class RenderObjectPair {
  final root = newRenderObject();
  final child = newRenderObject();
}
