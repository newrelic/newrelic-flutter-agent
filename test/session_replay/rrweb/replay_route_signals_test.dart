/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/replay_route_signals.dart';

void main() {
  final owners = <Object>[];

  Object newOwner() {
    final owner = Object();
    owners.add(owner);
    return owner;
  }

  tearDown(() {
    owners.forEach(ReplayRouteSignals.detach);
    owners.clear();
  });

  test('signals are no-ops while nothing is attached', () {
    expect(ReplayRouteSignals.transitionStart, returnsNormally);
    expect(ReplayRouteSignals.routeSettled, returnsNormally);
    expect(ReplayRouteSignals.snapshotNeeded, returnsNormally);
  });

  test('an attached owner receives both signals', () {
    var starts = 0;
    var settles = 0;
    var needed = 0;
    ReplayRouteSignals.attach(
      newOwner(),
      onTransitionStart: () => starts++,
      onSettled: () => settles++,
      onSnapshotNeeded: () => needed++,
    );

    ReplayRouteSignals.transitionStart();
    expect([starts, settles, needed], [1, 0, 0]);
    ReplayRouteSignals.routeSettled();
    expect([starts, settles, needed], [1, 1, 0]);
    ReplayRouteSignals.snapshotNeeded();
    expect([starts, settles, needed], [1, 1, 1]);
  });

  test('isAttached follows attach and detach', () {
    expect(ReplayRouteSignals.isAttached, isFalse);
    final owner = newOwner();
    ReplayRouteSignals.attach(owner, onTransitionStart: () {}, onSettled: () {}, onSnapshotNeeded: () {});
    expect(ReplayRouteSignals.isAttached, isTrue);
    ReplayRouteSignals.detach(owner);
    expect(ReplayRouteSignals.isAttached, isFalse);
  });

  test('the last attach wins', () {
    final calls = <String>[];
    ReplayRouteSignals.attach(newOwner(),
        onTransitionStart: () => calls.add('a-start'), onSettled: () => calls.add('a'), onSnapshotNeeded: () {});
    ReplayRouteSignals.attach(newOwner(),
        onTransitionStart: () => calls.add('b-start'), onSettled: () => calls.add('b'), onSnapshotNeeded: () {});

    ReplayRouteSignals.transitionStart();
    ReplayRouteSignals.routeSettled();
    expect(calls, ['b-start', 'b']);
  });

  test('only the current owner can detach', () {
    var settles = 0;
    final first = newOwner();
    final second = newOwner();
    ReplayRouteSignals.attach(first, onTransitionStart: () {}, onSettled: () {}, onSnapshotNeeded: () {});
    ReplayRouteSignals.attach(second, onTransitionStart: () {}, onSettled: () => settles++, onSnapshotNeeded: () {});

    ReplayRouteSignals.detach(first);
    ReplayRouteSignals.routeSettled();
    expect(settles, 1, reason: 'a stale owner must not detach the current one');

    ReplayRouteSignals.detach(second);
    ReplayRouteSignals.routeSettled();
    expect(settles, 1);
  });

  test('a throwing callback does not reach the caller', () {
    ReplayRouteSignals.attach(
      newOwner(),
      onTransitionStart: () => throw StateError('start'),
      onSettled: () => throw StateError('settled'),
      onSnapshotNeeded: () => throw StateError('needed'),
    );

    expect(ReplayRouteSignals.transitionStart, returnsNormally);
    expect(ReplayRouteSignals.routeSettled, returnsNormally);
    expect(ReplayRouteSignals.snapshotNeeded, returnsNormally);
  });
}
