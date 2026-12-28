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

  /// Makes [owner] the listener, replacing any previous one.
  static void attach(Object owner, {required VoidCallback onTransitionStart, required VoidCallback onSettled}) {
    _owner = owner;
    _onTransitionStart = onTransitionStart;
    _onSettled = onSettled;
  }

  /// Removes the listener, only if [owner] is the current one.
  static void detach(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _onTransitionStart = null;
    _onSettled = null;
  }

  /// A route transition has started and the screen is mid-animation.
  static void transitionStart() => _call(_onTransitionStart);

  /// A route change has finished, or has no animation to wait for.
  static void routeSettled() => _call(_onSettled);

  static void _call(VoidCallback? callback) {
    if (callback == null) return;
    try {
      callback();
    } catch (error, stackTrace) {
      logCaptureErrorOnce('Session replay could not handle a route change', error, stackTrace);
    }
  }
}
