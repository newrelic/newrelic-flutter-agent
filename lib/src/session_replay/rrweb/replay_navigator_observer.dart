/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/widgets.dart';

/// Reports every route that is pushed, popped, replaced or removed, dialogs and sheets included,
/// so the recorder can take a new full snapshot of the screen that is left rather than of both
/// screens mid-transition.
///
/// A route that is still animating calls [onTransitionStart], then [_onRouteSettled] on the
/// animation's first `completed` or `dismissed` status. Pass the recorder's `holdForTransition` as
/// [onTransitionStart] so it emits nothing in between. Transitions can overlap, so every
/// [onTransitionStart] is followed by its own [_onRouteSettled]. If the animation is disposed
/// before it finishes, [_onRouteSettled] is never called, and the recorder's own time limit ends
/// the hold.
///
/// A route with no animation, one that has already finished, and a removal have no transition to
/// wait for. They call [onSnapshotNeeded] and nothing else, so they can't end the transition of
/// another route that is still running. It defaults to [_onRouteSettled], for a caller that has
/// no hold to keep.
///
/// A [Navigator] reports only its own routes: add one observer to every Navigator that holds
/// screens, a nested one included.
class ReplayNavigatorObserver extends NavigatorObserver {
  ReplayNavigatorObserver(
    this._onRouteSettled, {
    VoidCallback? onTransitionStart,
    VoidCallback? onSnapshotNeeded,
  })  : _onTransitionStart = onTransitionStart,
        _onSnapshotNeeded = onSnapshotNeeded ?? _onRouteSettled;

  final VoidCallback _onRouteSettled;
  final VoidCallback? _onTransitionStart;
  final VoidCallback _onSnapshotNeeded;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _settleWith(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _settleWith(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _settleWith(newRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _onSnapshotNeeded();

  /// Settles once the animation of [route], the route whose transition decides the new screen.
  void _settleWith(Route<dynamic>? route) {
    final animation = route is TransitionRoute ? route.animation : null;
    if (route == null || animation == null || _isFinished(route, animation.status)) {
      _onSnapshotNeeded();
      return;
    }
    _onTransitionStart?.call();
    late final AnimationStatusListener listener;
    listener = (status) {
      if (!_isFinished(route, status)) return;
      animation.removeStatusListener(listener);
      _onRouteSettled();
    };
    animation.addStatusListener(listener);
  }

  /// Whether [status] is the end of [route]'s transition. A modal route that is [ModalRoute.offstage]
  /// reports `completed` whatever its controller is doing: the hero controller parks a new route
  /// there for a frame, just after the route is pushed, to measure it.
  static bool _isFinished(Route<dynamic> route, AnimationStatus status) {
    if (route is ModalRoute && route.offstage) return false;
    return status == AnimationStatus.completed || status == AnimationStatus.dismissed;
  }
}
