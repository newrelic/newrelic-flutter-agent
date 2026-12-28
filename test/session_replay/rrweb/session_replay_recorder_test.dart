/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/node_id_allocator.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/session_replay_recorder.dart';

import 'rrweb_test_utils.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this._callback);

  final void Function(Timer timer) _callback;
  bool cancelled = false;

  void fire() => _callback(this);

  @override
  void cancel() => cancelled = true;

  @override
  bool get isActive => !cancelled;

  @override
  int get tick => 0;
}

void main() {
  late NodeIdAllocator ids;
  late List<List<Map<String, dynamic>>> batches;
  late _FakeTimer? timer;
  late Duration? timerInterval;
  late int now;
  late SessionReplayRecorder recorder;
  late RenderObjectPair objects;

  setUp(() {
    ids = NodeIdAllocator();
    batches = <List<Map<String, dynamic>>>[];
    timer = null;
    timerInterval = null;
    now = 1000;
    objects = RenderObjectPair();
    recorder = SessionReplayRecorder(
      onEvents: batches.add,
      clock: () => now,
      ids: ids,
      attachPointerRoute: false,
      timerFactory: (interval, callback) {
        timerInterval = interval;
        return timer = _FakeTimer(callback);
      },
    )..start();
  });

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

  test('the periodic timer runs every 60 seconds and forces a snapshot even if nothing changed', () {
    expect(timerInterval, const Duration(seconds: 60));
    recorder.onFrame(frame());
    timer!.fire();
    recorder.onFrame(frame(ts: 61000));
    recorder.onFrame(frame(ts: 62000));
    expect(batches, hasLength(2));
    expect(types(batches[1]), [4, 2]);
    timer!.fire();
    recorder.onFrame(frame(ts: 121000));
    expect(batches, hasLength(3));
  });

  test('a route snapshot does not postpone the next periodic one', () {
    recorder.onFrame(frame());
    recorder.requestFullSnapshot();
    recorder.onFrame(frame(ts: 30000));
    timer!.fire();
    recorder.onFrame(frame(ts: 60000));
    expect(batches, hasLength(3));
    expect(types(batches[2]), [4, 2]);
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

  test('a stopped recorder emits nothing and cancels its timer; a restart begins with a snapshot', () {
    recorder.onFrame(frame());
    final firstTimer = timer!;
    recorder.stop();
    expect(firstTimer.cancelled, isTrue);
    recorder.onFrame(frame(ts: 2000));
    expect(batches, hasLength(1));
    recorder.start();
    recorder.onFrame(frame(ts: 3000));
    expect(types(batches[1]), [4, 2]);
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
