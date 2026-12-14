/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_scheduler.dart';
import 'package:newrelic_mobile/src/session_replay/capture/render_tree_walker.dart';

import 'capture_test_utils.dart';

const _second = Duration(seconds: 1);

/// A label that a test can change, which schedules a frame.
class _Label extends StatefulWidget {
  const _Label({super.key});

  @override
  State<_Label> createState() => _LabelState();
}

class _LabelState extends State<_Label> {
  String text = 'before';

  void change(String value) => setState(() => text = value);

  @override
  Widget build(BuildContext context) => Text(text, textDirection: TextDirection.ltr);
}

const _label = GlobalObjectKey<_LabelState>('label');

void main() {
  late List<CaptureFrame> frames;

  // Each test stops its scheduler before it ends: the framework fails a test that leaves a
  // timer pending, and checks before tear-downs run.
  CaptureScheduler scheduler({Duration interval = _second, CaptureFrame? Function()? capture}) =>
      CaptureScheduler(
        capture: capture ?? () => RenderTreeWalker().capture(),
        onFrame: frames.add,
        interval: interval,
      );

  Iterable<String> texts(CaptureFrame frame) =>
      flatten(frame.root).map((node) => node.text?.text).whereType<String>();

  setUp(() => frames = <CaptureFrame>[]);

  testWidgets('an idle tick walks without scheduling a frame', (tester) async {
    await tester.pumpWidget(const _Label(key: _label));
    final capture = scheduler()..start();

    await tester.binding.delayed(_second);
    capture.stop();

    expect(frames, hasLength(1));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('a tick during a pending frame walks after that frame', (tester) async {
    await tester.pumpWidget(const _Label(key: _label));
    final capture = scheduler()..start();
    _label.currentState!.change('after');

    await tester.binding.delayed(_second);
    expect(frames, isEmpty);

    await tester.pump();
    capture.stop();
    expect(frames, hasLength(1));
    expect(texts(frames.single), ['after']);
  });

  testWidgets('ticks do not stack post-frame walks', (tester) async {
    await tester.pumpWidget(const _Label(key: _label));
    final capture = scheduler()..start();
    _label.currentState!.change('after');

    await tester.binding.delayed(_second * 3);
    await tester.pump();
    capture.stop();

    expect(frames, hasLength(1));
  });

  testWidgets('stop cancels ticks and a pending walk', (tester) async {
    await tester.pumpWidget(const _Label(key: _label));
    final capture = scheduler()..start();
    _label.currentState!.change('after');
    await tester.binding.delayed(_second);

    capture.stop();
    await tester.pump();
    await tester.binding.delayed(_second * 3);

    expect(frames, isEmpty);
    expect(capture.isRunning, isFalse);
  });

  testWidgets('a null frame is not delivered', (tester) async {
    await tester.pumpWidget(const _Label(key: _label));
    final capture = scheduler(capture: () => null)..start();

    await tester.binding.delayed(_second * 2);
    capture.stop();

    expect(frames, isEmpty);
  });

  testWidgets('the interval is configurable', (tester) async {
    await tester.pumpWidget(const _Label(key: _label));
    final capture = scheduler(interval: const Duration(milliseconds: 250))..start();

    await tester.binding.delayed(_second);
    capture.stop();

    expect(frames, hasLength(4));
  });

  testWidgets('starting twice keeps one timer', (tester) async {
    await tester.pumpWidget(const _Label(key: _label));
    final capture = scheduler()
      ..start()
      ..start();

    await tester.binding.delayed(_second);
    capture.stop();

    expect(frames, hasLength(1));
  });

  testWidgets('an onFrame that throws does not escape', (tester) async {
    await tester.pumpWidget(const _Label(key: _label));
    final capture = CaptureScheduler(
      capture: () => RenderTreeWalker().capture(),
      onFrame: (_) => throw StateError('consumer failed'),
    );
    capture.start();

    await tester.binding.delayed(_second * 2);
    final stillRunning = capture.isRunning;
    capture.stop();

    expect(stillRunning, isTrue);
  });
}
