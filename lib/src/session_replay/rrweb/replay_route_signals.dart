/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:ui' show VoidCallback;

import '../capture/capture_log.dart';

/// A static hub between the public navigation observer and whichever session replay recorder is
/// running, so the observer can report route changes without importing the recorder.
///
/// Only one recorder listens at a time: the last [attach] wins. With nobody attached the signals
/// do nothing. A signal never throws to its caller, because it runs inside the app's navigation.
class ReplayRouteSignals {
  const ReplayRouteSignals._();

  static Object? _owner;
  static VoidCallback? _onTransitionStart;
  static VoidCallback? _onSettled;
  static VoidCallback? _onSnapshotNeeded;

  /// Whether a recorder is listening. The navigation observer checks it so an app that doesn't use
  /// session replay does no replay work on a route change.
  static bool get isAttached => _owner != null;

  /// Makes [owner] the listener, replacing any previous one.
  static void attach(
    Object owner, {
    required VoidCallback onTransitionStart,
    required VoidCallback onSettled,
    required VoidCallback onSnapshotNeeded,
  }) {
    _owner = owner;
    _onTransitionStart = onTransitionStart;
    _onSettled = onSettled;
    _onSnapshotNeeded = onSnapshotNeeded;
  }

  /// Removes the listener, only if [owner] is the current one.
  static void detach(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _onTransitionStart = null;
    _onSettled = null;
    _onSnapshotNeeded = null;
  }

  /// A route transition has started and the screen is mid-animation.
  static void transitionStart() => _call(_onTransitionStart);

  /// A transition that [transitionStart] announced has finished.
  static void routeSettled() => _call(_onSettled);

  /// A route change needs a new snapshot but has no transition of its own to wait for: a route
  /// without an animation, or a removal. It never ends a transition that is running.
  static void snapshotNeeded() => _call(_onSnapshotNeeded);

  static void _call(VoidCallback? callback) {
    if (callback == null) return;
    try {
      callback();
    } catch (error, stackTrace) {
      logCaptureErrorOnce('Session replay could not handle a route change', error, stackTrace);
    }
  }
}
