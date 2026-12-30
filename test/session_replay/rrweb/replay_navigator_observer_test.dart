/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/replay_navigator_observer.dart';

void main() {
  testWidgets('every kind of route change asks for a new snapshot', (tester) async {
    var requests = 0;
    late BuildContext homeContext;
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigatorKey,
      navigatorObservers: [ReplayNavigatorObserver(() => requests++)],
      home: Builder(builder: (context) {
        homeContext = context;
        return const Text('home');
      }),
    ));
    final navigator = navigatorKey.currentState!;

    Future<void> expectOneRequest(String what, Future<void> Function() action) async {
      final before = requests;
      await action();
      await tester.pumpAndSettle();
      expect(requests, before + 1, reason: what);
    }

    MaterialPageRoute<void> page(String label) => MaterialPageRoute<void>(builder: (_) => Text(label));

    // Block bodies, not `async =>`: a push returns a future that only completes on pop, and an
    // async function that returns a future waits for it.
    await expectOneRequest('push', () async {
      navigator.push(page('a'));
    });
    await expectOneRequest('replace', () async {
      navigator.pushReplacement(page('b'));
    });
    await expectOneRequest('pop', () async {
      navigator.pop();
    });
    final first = page('c');
    await expectOneRequest('push again', () async {
      navigator.push(first);
    });
    await expectOneRequest('push on top', () async {
      navigator.push(page('d'));
    });
    await expectOneRequest('remove', () async {
      navigator.removeRoute(first);
    });
    await expectOneRequest('dialog', () async {
      showDialog<void>(context: homeContext, builder: (_) => const AlertDialog(title: Text('Hi')));
    });
  });

  group('transitions', () {
    late int starts;
    late int settles;
    late int needed;
    late GlobalKey<NavigatorState> navigatorKey;
    late BuildContext homeContext;

    setUp(() {
      starts = 0;
      settles = 0;
      needed = 0;
    });

    Future<void> pumpApp(WidgetTester tester) async {
      navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigatorKey,
        navigatorObservers: [
          ReplayNavigatorObserver(
            () => settles++,
            onTransitionStart: () => starts++,
            onSnapshotNeeded: () => needed++,
          ),
        ],
        home: Builder(builder: (context) {
          homeContext = context;
          return const Text('home');
        }),
      ));
      await tester.pumpAndSettle();
      // The home route is pushed as the app starts; count from the changes after it.
      starts = 0;
      settles = 0;
      needed = 0;
    }

    MaterialPageRoute<void> page(String label) => MaterialPageRoute<void>(builder: (_) => Text(label));

    testWidgets('a push starts a transition and settles when it ends', (tester) async {
      await pumpApp(tester);
      navigatorKey.currentState!.push(page('a'));
      await tester.pump();
      expect(starts, 1);
      expect(settles, 0);
      await tester.pump(const Duration(milliseconds: 100));
      expect(settles, 0, reason: 'still mid-transition');
      await tester.pumpAndSettle();
      expect(starts, 1);
      expect(settles, 1);
    });

    testWidgets('a pop starts a transition and settles when it ends', (tester) async {
      await pumpApp(tester);
      navigatorKey.currentState!.push(page('a'));
      await tester.pumpAndSettle();
      starts = 0;
      settles = 0;
      navigatorKey.currentState!.pop();
      await tester.pump();
      expect(starts, 1);
      expect(settles, 0);
      await tester.pump(const Duration(milliseconds: 100));
      expect(settles, 0);
      await tester.pumpAndSettle();
      expect(starts, 1);
      expect(settles, 1);
    });

    testWidgets('a route with no transition time settles at once, without a transition start', (tester) async {
      await pumpApp(tester);
      navigatorKey.currentState!.push(PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, __, ___) => const Text('instant'),
      ));
      await tester.pump();
      expect([starts, settles, needed], [0, 0, 1], reason: 'no transition to wait for');
      navigatorKey.currentState!.pop();
      await tester.pump();
      expect([starts, settles, needed], [0, 0, 2]);
      await tester.pumpAndSettle();
      expect([starts, settles, needed], [0, 0, 2]);
    });

    testWidgets('removing a route below the top settles at once', (tester) async {
      await pumpApp(tester);
      final below = page('below');
      navigatorKey.currentState!.push(below);
      await tester.pumpAndSettle();
      navigatorKey.currentState!.push(page('top'));
      await tester.pumpAndSettle();
      starts = 0;
      settles = 0;
      needed = 0;
      navigatorKey.currentState!.removeRoute(below);
      await tester.pump();
      expect([starts, settles, needed], [0, 0, 1]);
      await tester.pumpAndSettle();
      expect([starts, settles, needed], [0, 0, 1]);
    });

    testWidgets('pushAndRemoveUntil starts one transition, settles once, and asks for a snapshot for the removals',
        (tester) async {
      await pumpApp(tester);
      navigatorKey.currentState!.pushAndRemoveUntil(page('home2'), (_) => false);
      await tester.pump();
      expect(starts, 1);
      expect(settles, 0, reason: 'a removal must not end the transition that has just started');
      expect(needed, greaterThanOrEqualTo(1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(settles, 0);
      await tester.pumpAndSettle();
      expect([starts, settles], [1, 1]);
    });

    testWidgets('two overlapping pushes start two transitions and settle each when its own animation ends',
        (tester) async {
      await pumpApp(tester);
      navigatorKey.currentState!.push(timedPage('a', 200));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      navigatorKey.currentState!.push(timedPage('b', 600));
      await tester.pump();
      expect(starts, 2);
      await tester.pump(const Duration(milliseconds: 250));
      expect(settles, 1, reason: 'the first route has finished, the second has not');
      await tester.pumpAndSettle();
      expect([starts, settles], [2, 2]);
    });

    testWidgets('a replacement settles once, after the transition', (tester) async {
      await pumpApp(tester);
      navigatorKey.currentState!.push(page('a'));
      await tester.pumpAndSettle();
      starts = 0;
      settles = 0;
      navigatorKey.currentState!.pushReplacement(page('b'));
      await tester.pump();
      expect(starts, 1);
      expect(settles, 0);
      await tester.pumpAndSettle();
      expect(settles, 1);
    });

    testWidgets('a dialog settles once when it opens and once when it closes', (tester) async {
      await pumpApp(tester);
      showDialog<void>(context: homeContext, builder: (_) => const AlertDialog(title: Text('Hi')));
      await tester.pump();
      expect(starts, 1);
      expect(settles, 0);
      await tester.pumpAndSettle();
      expect(settles, 1);
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(starts, 2);
      expect(settles, 2);
    });

    testWidgets('a route that is disposed before it finishes does not throw or settle', (tester) async {
      await pumpApp(tester);
      navigatorKey.currentState!.push(page('a'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(settles, 0);
      // The whole app goes away mid-transition; the recorder's hold time covers the lost callback.
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
      expect(settles, 0);
    });
  });
}

/// A route with a fixed transition time, so tests can overlap transitions exactly.
PageRouteBuilder<void> timedPage(String label, int milliseconds) => PageRouteBuilder<void>(
      transitionDuration: Duration(milliseconds: milliseconds),
      reverseTransitionDuration: Duration(milliseconds: milliseconds),
      pageBuilder: (_, __, ___) => Scaffold(body: Text(label)),
    );
