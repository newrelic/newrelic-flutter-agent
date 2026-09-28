/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/newrelic_mobile.dart';

// Drives the error-mode session-replay state machine in newrelic_mobile_io.dart
// via @visibleForTesting seams, asserting on the mocked method channel.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('newrelic_mobile');
  final logs = <MethodCall>[];

  Map<String, dynamic> meta(int ts) =>
      {'type': 4, 'timestamp': ts, 'data': <String, dynamic>{}};
  Map<String, dynamic> full(int ts) =>
      {'type': 2, 'timestamp': ts, 'data': <String, dynamic>{}};
  Map<String, dynamic> inc(int ts) =>
      {'type': 3, 'timestamp': ts, 'data': <String, dynamic>{'source': 0}};
  Map<String, dynamic> touch(int ts) => {
        'type': 3,
        'timestamp': ts,
        'data': <String, dynamic>{'source': 2, 'type': 7, 'x': 1.0, 'y': 1.0}
      };

  List<MethodCall> srCalls() =>
      logs.where((c) => c.method == 'recordSessionReplayEvents').toList();

  // recordError is fire-and-forget (void async); give its microtasks + the
  // mocked channel round-trip time to settle.
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

  setUp(() {
    logs.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      logs.add(call);
      return true;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('error buffering: nothing uploads before an error', () async {
    NewrelicMobile.instance.debugStartSessionReplayErrorBuffering();
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(meta(1000));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(full(1001));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(inc(1500));
    await settle();

    expect(srCalls(), isEmpty);
    expect(NewrelicMobile.instance.debugSrUploadMode, 'errorBuffering');
  });

  test('recordError flushes the buffered window (Meta+Full first) then forwards',
      () async {
    NewrelicMobile.instance.debugStartSessionReplayErrorBuffering();
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(meta(1000));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(full(1001));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(inc(1500));

    NewrelicMobile.instance.recordError(Exception('boom'), StackTrace.current);
    await settle();

    final sr = srCalls();
    expect(sr, hasLength(1));
    final payload = jsonDecode(
        (sr.first.arguments as Map)['eventsJSON'] as String) as List;
    expect(payload.map((e) => e['type']).take(2).toList(), [4, 2],
        reason: 'flushed window begins with a renderable Meta+Full base');

    // The replay chunk is dispatched before the error is reported.
    final srIdx = logs.indexWhere((c) => c.method == 'recordSessionReplayEvents');
    final errIdx = logs.indexWhere((c) => c.method == 'recordError');
    expect(srIdx, lessThan(errIdx));

    // Transitioned to immediate forwarding for the rest of the session.
    expect(NewrelicMobile.instance.debugSrUploadMode, 'full');
  });

  test('a second error does not re-drain (no duplicate upload)', () async {
    NewrelicMobile.instance.debugStartSessionReplayErrorBuffering();
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(meta(1000));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(full(1001));
    NewrelicMobile.instance.recordError(Exception('one'), StackTrace.current);
    await settle();
    expect(srCalls(), hasLength(1));

    logs.clear();
    NewrelicMobile.instance.recordError(Exception('two'), StackTrace.current);
    await settle();
    expect(srCalls(), isEmpty);
  });

  // The rrweb player rejects a chunk whose first event isn't Meta. Touch
  // capture starts alongside frame capture, so a touch can arrive before the
  // first tick emits Meta + FullSnapshot.
  test('full mode: a touch before the first Meta does not lead the chunk',
      () async {
    NewrelicMobile.instance.debugSetSessionReplayFullImmediate();
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(touch(999));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(meta(1000));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(full(1001));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(touch(1002));
    NewrelicMobile.instance.debugFlushSessionReplayBatch();
    await settle();

    final sr = srCalls();
    expect(sr, hasLength(1));
    final payload = jsonDecode(
        (sr.first.arguments as Map)['eventsJSON'] as String) as List;
    expect(payload.first['type'], 4, reason: 'chunk must start with Meta');
    expect(payload.map((e) => e['timestamp']).toList(), [1000, 1001, 1002],
        reason: 'pre-Meta touch dropped; later touches kept');
  });

  test('full mode: events after the first Meta are never dropped', () async {
    NewrelicMobile.instance.debugSetSessionReplayFullImmediate();
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(meta(1000));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(full(1001));
    NewrelicMobile.instance.debugFlushSessionReplayBatch();
    await settle();
    logs.clear();

    // Next chunk legitimately starts with incrementals.
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(touch(2000));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(inc(2001));
    NewrelicMobile.instance.debugFlushSessionReplayBatch();
    await settle();

    final payload = jsonDecode(
        (srCalls().single.arguments as Map)['eventsJSON'] as String) as List;
    expect(payload.map((e) => e['timestamp']).toList(), [2000, 2001]);
  });

  test('error→full transition keeps forwarding without waiting for a Meta',
      () async {
    NewrelicMobile.instance.debugStartSessionReplayErrorBuffering();
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(meta(1000));
    NewrelicMobile.instance.debugEnqueueSessionReplayJson(full(1001));
    NewrelicMobile.instance.recordError(Exception('boom'), StackTrace.current);
    await settle();
    logs.clear();

    NewrelicMobile.instance.debugEnqueueSessionReplayJson(inc(1500));
    NewrelicMobile.instance.debugFlushSessionReplayBatch();
    await settle();
    expect(srCalls(), hasLength(1));
  });

  test('full mode: recordError does not upload a replay chunk', () async {
    NewrelicMobile.instance.debugSetSessionReplayFullImmediate();
    NewrelicMobile.instance.recordError(Exception('x'), StackTrace.current);
    await settle();
    expect(srCalls(), isEmpty);
  });
}
