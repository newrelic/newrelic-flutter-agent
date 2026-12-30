/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/newrelic_navigation_observer.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/replay_route_signals.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/session_replay_recorder.dart';

import 'session_replay/capture/capture_test_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('newrelic_mobile');
  late List<MethodCall> calls;
  late List<List<Map<String, dynamic>>> batches;
  late SessionReplayRecorder recorder;
  late GlobalKey<NavigatorState> navigatorKey;
  late BuildContext homeContext;

  setUp(() {
    calls = <MethodCall>[];
    batches = <List<Map<String, dynamic>>>[];
    recorder = SessionReplayRecorder(onEvents: batches.add, attachPointerRoute: false);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
  });

  tearDown(() {
    // The route signals are static, so a recorder left running would leak into the next test.
    recorder.stop();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> pumpApp(WidgetTester tester) async {
    navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigatorKey,
      navigatorObservers: [NewRelicNavigationObserver()],
      home: Builder(builder: (context) {
        homeContext = context;
        return const Scaffold(body: Text('Home'));
      }),
    ));
    await tester.pumpAndSettle();
    // The home route's own push is a breadcrumb too; the tests look at what comes after it.
    calls.clear();
  }

  MaterialPageRoute<void> page(String label) =>
      MaterialPageRoute<void>(builder: (_) => Scaffold(body: Text(label)), settings: RouteSettings(name: label));

  List<MethodCall> breadcrumbs() => calls.where((call) => call.method == 'recordBreadcrumb').toList();

  List<int> lastTypes() => batches.last.map((event) => event['type'] as int).toList();

  testWidgets('a pushed page holds the recorder mid-transition and snapshots once it settles', (tester) async {
    await pumpApp(tester);
    final walker = unmaskedWalker();
    recorder.start();

    recorder.onFrame(walker.capture()!);
    expect(batches, hasLength(1));

    navigatorKey.currentState!.push(page('Next'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    recorder.onFrame(walker.capture()!);
    expect(batches, hasLength(1), reason: 'held while both screens are on stage');

    await tester.pumpAndSettle();
    recorder.onFrame(walker.capture()!);
    expect(batches, hasLength(2));
    expect(lastTypes(), [4, 2], reason: 'a meta, then the full snapshot of the new screen');
    expect(breadcrumbs(), hasLength(1));
  });

  testWidgets('a dialog takes a snapshot but is not a breadcrumb', (tester) async {
    await pumpApp(tester);
    final walker = unmaskedWalker();
    recorder.start();
    recorder.onFrame(walker.capture()!);

    showDialog<void>(context: homeContext, builder: (_) => const AlertDialog(title: Text('Hi')));
    await tester.pumpAndSettle();
    recorder.onFrame(walker.capture()!);

    expect(batches, hasLength(2));
    expect(lastTypes(), [4, 2]);
    expect(breadcrumbs(), isEmpty, reason: 'only page routes are breadcrumbs, as before');
  });

  testWidgets('a removed route takes a snapshot', (tester) async {
    await pumpApp(tester);
    final walker = unmaskedWalker();
    final middle = page('Middle');
    navigatorKey.currentState!.push(middle);
    await tester.pumpAndSettle();
    navigatorKey.currentState!.push(page('Top'));
    await tester.pumpAndSettle();
    recorder.start();
    recorder.onFrame(walker.capture()!);
    expect(batches, hasLength(1));
    calls.clear();

    navigatorKey.currentState!.removeRoute(middle);
    await tester.pumpAndSettle();
    recorder.onFrame(walker.capture()!);

    expect(batches, hasLength(2));
    expect(lastTypes(), [4, 2]);
    expect(breadcrumbs(), isEmpty, reason: 'didRemove has never been a breadcrumb');
  });

  testWidgets('without a recorder the observer still records its breadcrumbs', (tester) async {
    await pumpApp(tester);

    navigatorKey.currentState!.push(page('Next'));
    await tester.pumpAndSettle();
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    expect(breadcrumbs().map((call) => (call.arguments as Map)['eventAttributes']), [
      {'methodType': 'didPush', 'from': '/', 'to': 'Next'},
      {'methodType': 'didPop', 'from': 'Next', 'to': '/'},
    ]);
  });

  testWidgets('with no recorder running the observer adds no listener to a route animation', (tester) async {
    await pumpApp(tester);
    final idle = _CountingRoute();
    navigatorKey.currentState!.push(idle);
    await tester.pumpAndSettle();
    expect(idle.statusListenersAdded, 0);

    recorder.start();
    final watched = _CountingRoute();
    navigatorKey.currentState!.push(watched);
    await tester.pumpAndSettle();
    expect(watched.statusListenersAdded, 1, reason: 'the same route is observed once a recorder is attached');
  });

  testWidgets('a replay callback that throws does not stop the breadcrumb', (tester) async {
    await pumpApp(tester);
    final owner = Object();
    ReplayRouteSignals.attach(
      owner,
      onTransitionStart: () => throw StateError('start'),
      onSettled: () => throw StateError('settled'),
      onSnapshotNeeded: () => throw StateError('needed'),
    );
    addTearDown(() => ReplayRouteSignals.detach(owner));

    navigatorKey.currentState!.push(page('Next'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(breadcrumbs(), hasLength(1));
    expect((breadcrumbs().single.arguments as Map)['eventAttributes'], containsPair('to', 'Next'));
  });
}

/// A page route whose animation counts the status listeners added to it.
class _CountingRoute extends PageRouteBuilder<void> {
  _CountingRoute() : super(pageBuilder: (_, __, ___) => const Scaffold(body: Text('counting')));

  _CountingAnimation? _counting;

  int get statusListenersAdded => _counting?.added ?? 0;

  @override
  Animation<double>? get animation {
    final real = super.animation;
    if (real == null) return null;
    return _counting ??= _CountingAnimation(real);
  }
}

class _CountingAnimation extends ProxyAnimation {
  _CountingAnimation(Animation<double> parent) : super(parent);

  int added = 0;

  @override
  void addStatusListener(AnimationStatusListener listener) {
    added++;
    super.addStatusListener(listener);
  }
}
