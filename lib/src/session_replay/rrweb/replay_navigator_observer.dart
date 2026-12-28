/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/widgets.dart';

/// Calls [_onRouteSettled] once for every route that is pushed, popped, replaced or removed,
/// dialogs and sheets included, when its transition has finished, so the recorder can take a new
/// full snapshot of the screen that is left rather than of both screens mid-transition.
///
/// A route with no animation, or one that has already finished, settles at once. For a route that
/// is still animating, [onTransitionStart] is called first, then [_onRouteSettled] on the
/// animation's first `completed` or `dismissed` status. Pass the recorder's `holdForTransition` as
/// [onTransitionStart] so it emits nothing in between. If the animation is disposed before it
/// finishes, [_onRouteSettled] is never called, and the recorder's own time limit ends the hold.
///
/// A [Navigator] reports only its own routes: add one observer to every Navigator that holds
/// screens, a nested one included.
class ReplayNavigatorObserver extends NavigatorObserver {
  ReplayNavigatorObserver(this._onRouteSettled, {VoidCallback? onTransitionStart})
      : _onTransitionStart = onTransitionStart;

  final VoidCallback _onRouteSettled;
  final VoidCallback? _onTransitionStart;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _settleWith(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _settleWith(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _settleWith(newRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _onRouteSettled();

  /// Settles once the animation of [route], the route whose transition decides the new screen.
  void _settleWith(Route<dynamic>? route) {
    final animation = route is TransitionRoute ? route.animation : null;
    if (route == null || animation == null || _isFinished(route, animation.status)) {
      _onRouteSettled();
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
