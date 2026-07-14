/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/session_replay.dart';

// rrweb event shapes as plain maps (matching RrwebEvent.toJson()): the buffer
// only reads top-level 'type' and 'timestamp'.
Map<String, dynamic> _meta(int ts) =>
    {'type': 4, 'timestamp': ts, 'data': <String, dynamic>{}};
Map<String, dynamic> _full(int ts) =>
    {'type': 2, 'timestamp': ts, 'data': <String, dynamic>{}};
Map<String, dynamic> _inc(int ts) =>
    {'type': 3, 'timestamp': ts, 'data': <String, dynamic>{'source': 0}};
Map<String, dynamic> _touch(int ts) =>
    {'type': 3, 'timestamp': ts, 'data': <String, dynamic>{'source': 2}};

List<int> _types(List<Map<String, dynamic>> events) =>
    events.map((e) => e['type'] as int).toList();
List<int> _timestamps(List<Map<String, dynamic>> events) =>
    events.map((e) => e['timestamp'] as int).toList();

void main() {
  test('empty buffer: isEmpty, length 0, drain returns [], prune is a no-op', () {
    final buf = SessionReplayErrorBuffer(windowMs: 15000);
    expect(buf.isEmpty, isTrue);
    expect(buf.length, 0);
    buf.prune(1000);
    expect(buf.drain(), isEmpty);
  });

  test('a single FullSnapshot is retained (it is the only base)', () {
    final buf = SessionReplayErrorBuffer(windowMs: 15000);
    buf.add(_full(0));
    buf.prune(20000); // cutoff 5000; full@0 has aged in, keep it
    final out = buf.drain();
    expect(_types(out), [2]);
    expect(_timestamps(out), [0]);
  });

  test('prune drops events before the newest aged-out FullSnapshot', () {
    final buf = SessionReplayErrorBuffer(windowMs: 15000);
    buf.add(_full(0));
    buf.add(_inc(1000));
    buf.add(_full(10000));
    buf.add(_inc(11000));

    // cutoff 5000: newest full <= 5000 is full@0 -> nothing dropped.
    buf.prune(20000);
    expect(buf.length, 4);

    // cutoff 11000: newest full <= 11000 is full@10000 -> drop full@0 + inc@1000.
    buf.prune(26000);
    final out = buf.drain();
    expect(_types(out), [2, 3]);
    expect(_timestamps(out), [10000, 11000]);
  });

  test('the base FullSnapshot is never dropped while still within the window', () {
    final buf = SessionReplayErrorBuffer(windowMs: 15000);
    buf.add(_full(0));
    buf.add(_inc(1000));
    buf.add(_inc(2000));
    // cutoff -5000: no full has aged past the cutoff -> keep from the first full.
    buf.prune(10000);
    final out = buf.drain();
    expect(_types(out), [2, 3, 3]);
  });

  test('leading orphan incrementals (before any base) are dropped', () {
    final buf = SessionReplayErrorBuffer(windowMs: 15000);
    buf.add(_inc(0));
    buf.add(_inc(100));
    buf.add(_full(200));
    buf.add(_inc(300));
    buf.prune(1000); // no aged full -> keep from the first full (idx 2)
    final out = buf.drain();
    expect(_types(out), [2, 3]);
    expect(_timestamps(out), [200, 300]);
  });

  test('a Meta immediately preceding the base full is retained with it', () {
    final buf = SessionReplayErrorBuffer(windowMs: 15000);
    buf.add(_meta(200));
    buf.add(_full(201));
    buf.add(_inc(500));
    // cutoff 300: newest full <= 300 is full@201; the Meta@200 just before it
    // must be kept so the drained slice starts with [Meta, Full].
    buf.prune(15300);
    final out = buf.drain();
    expect(_types(out), [4, 2, 3]);
    expect(out.first['type'], 4);
  });

  test('an older Meta+Full checkpoint is dropped, keeping the newer one', () {
    final buf = SessionReplayErrorBuffer(windowMs: 15000);
    buf.add(_meta(0));
    buf.add(_full(1));
    buf.add(_inc(2));
    buf.add(_meta(10000));
    buf.add(_full(10001));
    buf.add(_inc(11000));
    // cutoff 11000: newest full <= 11000 is full@10001 -> keep from meta@10000.
    buf.prune(26000);
    final out = buf.drain();
    expect(_types(out), [4, 2, 3]);
    expect(_timestamps(out), [10000, 10001, 11000]);
  });

  test('drain clears the buffer', () {
    final buf = SessionReplayErrorBuffer(windowMs: 15000);
    buf.add(_full(0));
    buf.add(_inc(1000));
    final first = buf.drain();
    expect(first, isNotEmpty);
    expect(buf.isEmpty, isTrue);
    expect(buf.length, 0);
    expect(buf.drain(), isEmpty);
  });

  test('maxEvents cap collapses to the most recent checkpoint (never orphans)',
      () {
    // Large window so window-pruning never fires; small cap forces collapse.
    final buf = SessionReplayErrorBuffer(windowMs: 1000000, maxEvents: 3);
    buf.add(_meta(0));
    buf.add(_full(1));
    buf.add(_inc(2));
    buf.add(_meta(10000));
    buf.add(_full(10001));
    buf.add(_inc(10002));
    buf.prune(10002); // over cap -> collapse to the latest [Meta, Full] onward
    final out = buf.drain();
    expect(out.first['type'], 4); // starts with a Meta base, not orphaned
    expect(_types(out).contains(2), isTrue); // a FullSnapshot base is present
    // The old checkpoint (ts 0/1/2) is gone.
    expect(_timestamps(out).every((t) => t >= 10000), isTrue);
  });

  test('prune scans the whole list and preserves insertion order', () {
    final buf = SessionReplayErrorBuffer(windowMs: 15000);
    buf.add(_full(0));
    buf.add(_inc(2000));
    buf.add(_touch(1000)); // arrived out of order (ts between full and inc)
    buf.prune(2000); // no aged full -> keep from first full; nothing dropped
    final out = buf.drain();
    expect(_types(out), [2, 3, 3]);
    expect(_timestamps(out), [0, 2000, 1000]); // insertion order preserved
  });
}
