/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/session_replay.dart';

Widget _ltr(Widget child) =>
    Directionality(textDirection: TextDirection.ltr, child: Center(child: child));

int _typeOf(RrwebEvent e) => e.toJson()['type'] as int;

void main() {
  testWidgets('first frame emits Meta + FullSnapshot', (tester) async {
    await tester.pumpWidget(_ltr(const Text('hello')));
    final fp = FrameProcessor();
    final ir = SessionReplay.captureCurrentFrame()!;
    final events = fp.processFrame(ir, timestamp: 1);

    expect(events.length, 2);
    expect(_typeOf(events[0]), 4); // Meta
    expect(_typeOf(events[1]), 2); // FullSnapshot
    final meta = events[0].toJson();
    expect(meta['data']['width'], 800);
    expect(meta['data']['height'], 600);
  });

  testWidgets('an unchanged second frame emits nothing', (tester) async {
    await tester.pumpWidget(_ltr(const Text('steady')));
    final fp = FrameProcessor();
    final reg = NodeIdRegistry();
    fp.processFrame(SessionReplay.captureCurrentFrame(idRegistry: reg)!,
        timestamp: 1);
    // Re-capture the identical tree with the SAME registry => identical ids.
    final events = fp.processFrame(
        SessionReplay.captureCurrentFrame(idRegistry: reg)!,
        timestamp: 2);
    expect(events, isEmpty);
  });

  testWidgets('a changed second frame emits a single IncrementalSnapshot',
      (tester) async {
    final fp = FrameProcessor();
    final reg = NodeIdRegistry();

    await tester.pumpWidget(_ltr(const Text('count: 1')));
    final first = fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 1);
    expect(first.length, 2); // Meta + Full

    await tester.pumpWidget(_ltr(const Text('count: 2')));
    final second = fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 2);

    expect(second.length, 1);
    expect(_typeOf(second.first), 3); // IncrementalSnapshot
    final data = second.first.toJson()['data'];
    expect(data['source'], 0); // mutation
    // A text-only change => exactly one text record, no structural churn.
    expect((data['texts'] as List).length, 1);
    expect((data['adds'] as List), isEmpty);
    expect((data['removes'] as List), isEmpty);
  });

  testWidgets('a viewport resize forces a fresh FullSnapshot (with Meta)',
      (tester) async {
    final fp = FrameProcessor();
    final reg = NodeIdRegistry();

    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_ltr(const Text('resize me')));
    final first = fp.processFrame(
        SessionReplay.captureCurrentFrame(idRegistry: reg)!,
        timestamp: 1);
    expect(first.length, 2);

    tester.view.physicalSize = const Size(1000, 700);
    await tester.pumpWidget(_ltr(const Text('resize me')));
    final second = fp.processFrame(
        SessionReplay.captureCurrentFrame(idRegistry: reg)!,
        timestamp: 2);

    expect(second.length, 2, reason: 'resize => Meta + FullSnapshot');
    expect(_typeOf(second[0]), 4);
    expect(_typeOf(second[1]), 2);
  });

  testWidgets('processCurrentFrame uses the owned registry => stable ids',
      (tester) async {
    await tester.pumpWidget(_ltr(const Text('a')));
    final fp = FrameProcessor(
        maskingConfig: SessionReplayMaskingConfig.unmasked);
    final first = fp.processCurrentFrame(timestamp: 1);
    expect(first.length, 2); // Meta + FullSnapshot

    await tester.pumpWidget(_ltr(const Text('b')));
    final second = fp.processCurrentFrame(timestamp: 2);
    // A single incremental (NOT another full) proves ids stayed stable across
    // frames via the processor's own persistent registry.
    expect(second.length, 1);
    expect(_typeOf(second.first), 3);
    expect((second.first.toJson()['data']['texts'] as List).length, 1);
  });

  testWidgets('reset() makes the next frame a fresh FullSnapshot',
      (tester) async {
    await tester.pumpWidget(_ltr(const Text('x')));
    final fp = FrameProcessor();
    final reg = NodeIdRegistry();
    fp.processFrame(SessionReplay.captureCurrentFrame(idRegistry: reg)!,
        timestamp: 1);
    fp.reset();
    final events = fp.processFrame(
        SessionReplay.captureCurrentFrame(idRegistry: reg)!,
        timestamp: 2);
    expect(events.length, 2); // full again, not an empty/incremental
  });

  testWidgets('max-interval forces a fresh FullSnapshot once the base ages out',
      (tester) async {
    final fp = FrameProcessor(
        maxFullSnapshotIntervalMs: 10000,
        maskingConfig: SessionReplayMaskingConfig.unmasked);
    final reg = NodeIdRegistry();

    await tester.pumpWidget(_ltr(const Text('count: 1')));
    final first = fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 1);
    expect(first.length, 2); // Meta + Full (base @ ts=1)

    // Small change within the interval => incremental (base not stale yet).
    await tester.pumpWidget(_ltr(const Text('count: 2')));
    final within = fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 5000);
    expect(within.length, 1);
    expect(_typeOf(within.first), 3); // IncrementalSnapshot

    // Small change once the base has aged past the interval => forced full
    // snapshot. In error mode (interval > 0) the forced full carries a Meta so
    // any rolling-buffer checkpoint is a renderable [Meta, FullSnapshot] base.
    await tester.pumpWidget(_ltr(const Text('count: 3')));
    final aged = fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 1 + 10000);
    expect(aged.length, 2,
        reason: 'error-mode forced full => Meta + FullSnapshot');
    expect(_typeOf(aged[0]), 4); // Meta
    expect(_typeOf(aged[1]), 2); // FullSnapshot
  });

  testWidgets('full mode: a churn resync stays Meta-less (no viewport change)',
      (tester) async {
    // fullSnapshotOpRatio 0 => any mutation is "too churny" and forces a full
    // resync. Interval 0 (full mode) => the resync carries no Meta.
    final fp = FrameProcessor(
        fullSnapshotOpRatio: 0,
        maskingConfig: SessionReplayMaskingConfig.unmasked);
    final reg = NodeIdRegistry();

    await tester.pumpWidget(_ltr(const Text('count: 1')));
    final first = fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 1);
    expect(first.length, 2); // Meta + Full

    await tester.pumpWidget(_ltr(const Text('count: 2')));
    final churn = fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 2);
    expect(churn.length, 1, reason: 'full mode churn resync => no Meta');
    expect(_typeOf(churn.first), 2); // FullSnapshot only
  });

  testWidgets('error mode: a churn resync carries a Meta', (tester) async {
    final fp = FrameProcessor(
        fullSnapshotOpRatio: 0,
        maxFullSnapshotIntervalMs: 10000,
        maskingConfig: SessionReplayMaskingConfig.unmasked);
    final reg = NodeIdRegistry();

    await tester.pumpWidget(_ltr(const Text('count: 1')));
    final first = fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 1);
    expect(first.length, 2);

    await tester.pumpWidget(_ltr(const Text('count: 2')));
    final churn = fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 2);
    expect(churn.length, 2, reason: 'error mode churn resync => Meta + Full');
    expect(_typeOf(churn[0]), 4); // Meta
    expect(_typeOf(churn[1]), 2); // FullSnapshot
  });

  testWidgets('with the interval disabled (default), a stale frame stays incremental',
      (tester) async {
    final fp = FrameProcessor(
        maskingConfig: SessionReplayMaskingConfig.unmasked); // interval off (0)
    final reg = NodeIdRegistry();

    await tester.pumpWidget(_ltr(const Text('count: 1')));
    fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 1);

    await tester.pumpWidget(_ltr(const Text('count: 2')));
    final late = fp.processFrame(
        SessionReplay.captureCurrentFrame(
            idRegistry: reg,
            maskingConfig: SessionReplayMaskingConfig.unmasked)!,
        timestamp: 999999);
    expect(late.length, 1);
    expect(_typeOf(late.first), 3); // still incremental — interval disabled
  });
}
