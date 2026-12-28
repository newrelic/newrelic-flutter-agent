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
}
