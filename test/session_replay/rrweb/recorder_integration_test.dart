/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/replay_navigator_observer.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/session_replay_recorder.dart';

import '../capture/capture_test_utils.dart';

void main() {
  testWidgets('a real tap becomes a touch start and end, and a route change a new snapshot', (tester) async {
    final batches = <List<Map<String, dynamic>>>[];
    final recorder = SessionReplayRecorder(onEvents: batches.add);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigatorKey,
      navigatorObservers: [ReplayNavigatorObserver(recorder.requestFullSnapshot)],
      home: Scaffold(body: Center(child: ElevatedButton(onPressed: () {}, child: const Text('Go')))),
    ));
    final walker = unmaskedWalker();

    // start() adds a route to the app-wide pointer router, so stop it whatever happens.
    recorder.start();
    try {
      recorder.onFrame(walker.capture()!);
      await tester.tap(find.text('Go'));

      var events = batches.expand((batch) => batch).toList();
      expect(events.map((e) => e['type']).take(2), [4, 2], reason: 'meta, then its full snapshot');
      final touches = events
          .where((e) => e['type'] == 3 && (e['data'] as Map)['source'] == 2)
          .map((e) => e['data'] as Map)
          .toList();
      expect(touches.map((t) => t['type']), [7, 9]);
      expect(touches[0]['id'], touches[1]['id']);
      expect(() => jsonEncode(events), returnsNormally);

      // An unchanged screen adds nothing.
      final before = batches.length;
      recorder.onFrame(walker.capture()!);
      expect(batches.length, before);

      // A route change takes a new snapshot at the next frame.
      navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Next'))));
      await tester.pumpAndSettle();
      recorder.onFrame(walker.capture()!);
      events = batches.last;
      expect(events.map((e) => e['type']), [4, 2]);
      expect(events[0]['timestamp'], events[1]['timestamp']);
    } finally {
      recorder.stop();
    }
  });

  testWidgets('a route snapshot waits for the transition and holds only the new screen', (tester) async {
    final batches = <List<Map<String, dynamic>>>[];
    final recorder = SessionReplayRecorder(onEvents: batches.add);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigatorKey,
      navigatorObservers: [
        ReplayNavigatorObserver(
          recorder.transitionSettled,
          onTransitionStart: recorder.holdForTransition,
          onSnapshotNeeded: recorder.requestFullSnapshot,
        ),
      ],
      home: Scaffold(body: Center(child: ElevatedButton(onPressed: () {}, child: const Text('Go')))),
    ));
    final walker = unmaskedWalker();

    recorder.start();
    try {
      recorder.onFrame(walker.capture()!);
      expect(batches, hasLength(1));
      expect(jsonEncode(batches.single), contains('Go'));

      navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Next'))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      recorder.onFrame(walker.capture()!);
      expect(batches, hasLength(1), reason: 'nothing is emitted while both screens are on stage');

      await tester.pumpAndSettle();
      recorder.onFrame(walker.capture()!);
      expect(batches, hasLength(2));
      final events = batches.last;
      expect(events.map((e) => e['type']), [4, 2]);
      expect(events[0]['timestamp'], events[1]['timestamp']);
      final snapshot = jsonEncode(events[1]);
      expect(snapshot, contains('Next'));
      expect(snapshot, isNot(contains('Go')), reason: 'the snapshot holds the new screen alone');
    } finally {
      recorder.stop();
    }
  });

  group('holding across several route changes', () {
    late List<List<Map<String, dynamic>>> batches;
    late SessionReplayRecorder recorder;
    late GlobalKey<NavigatorState> navigatorKey;

    Future<void> pumpApp(WidgetTester tester) async {
      batches = <List<Map<String, dynamic>>>[];
      recorder = SessionReplayRecorder(onEvents: batches.add);
      navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigatorKey,
        navigatorObservers: [
          ReplayNavigatorObserver(
            recorder.transitionSettled,
            onTransitionStart: recorder.holdForTransition,
            onSnapshotNeeded: recorder.requestFullSnapshot,
          ),
        ],
        home: const Scaffold(body: Text('Home')),
      ));
      await tester.pumpAndSettle();
    }

    MaterialPageRoute<void> page(String label) => MaterialPageRoute<void>(builder: (_) => Scaffold(body: Text(label)));

    testWidgets('pushAndRemoveUntil holds until the new screen has settled, then snapshots it alone', (tester) async {
      await pumpApp(tester);
      final walker = unmaskedWalker();
      recorder.start();
      addTearDown(recorder.stop);
      recorder.onFrame(walker.capture()!);
      expect(batches, hasLength(1));

      navigatorKey.currentState!.pushAndRemoveUntil(page('Next'), (_) => false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      recorder.onFrame(walker.capture()!);
      expect(batches, hasLength(1), reason: 'the removal must not end the hold at the start of the animation');

      await tester.pumpAndSettle();
      recorder.onFrame(walker.capture()!);
      expect(batches, hasLength(2));
      expect(batches.last.map((e) => e['type']), [4, 2]);
      final snapshot = jsonEncode(batches.last[1]);
      expect(snapshot, contains('Next'));
      expect(snapshot, isNot(contains('Home')));
    });

    testWidgets('a second push holds until it too has settled', (tester) async {
      await pumpApp(tester);
      final walker = unmaskedWalker();
      recorder.start();
      addTearDown(recorder.stop);
      recorder.onFrame(walker.capture()!);

      navigatorKey.currentState!.push(timedPage('First', 200));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      navigatorKey.currentState!.push(timedPage('Second', 600));
      await tester.pump();
      // The first route has finished by now; the second is only a little way in.
      await tester.pump(const Duration(milliseconds: 250));
      recorder.onFrame(walker.capture()!);
      expect(batches, hasLength(1), reason: 'the second transition is still running');

      await tester.pumpAndSettle();
      recorder.onFrame(walker.capture()!);
      expect(batches, hasLength(2));
      expect(batches.last.map((e) => e['type']), [4, 2]);
      expect(jsonEncode(batches.last[1]), contains('Second'));
    });
  });
}

/// A route with a fixed transition time, so tests can overlap transitions exactly.
PageRouteBuilder<void> timedPage(String label, int milliseconds) => PageRouteBuilder<void>(
      transitionDuration: Duration(milliseconds: milliseconds),
      reverseTransitionDuration: Duration(milliseconds: milliseconds),
      pageBuilder: (_, __, ___) => Scaffold(body: Text(label)),
    );
