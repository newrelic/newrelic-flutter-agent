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

  test('full mode: recordError does not upload a replay chunk', () async {
    NewrelicMobile.instance.debugSetSessionReplayFullImmediate();
    NewrelicMobile.instance.recordError(Exception('x'), StackTrace.current);
    await settle();
    expect(srCalls(), isEmpty);
  });
}
