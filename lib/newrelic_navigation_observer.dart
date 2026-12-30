/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:developer' as developer;

// Flutter 3.47+ deprecates these barrels in favor of package:cupertino_ui and
// package:material_ui, but those require Flutter >=3.47 and this plugin
// supports older versions. Keep the SDK imports until the minimum Flutter
// constraint is raised.
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:newrelic_mobile/newrelic_mobile.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/replay_navigator_observer.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/replay_route_signals.dart';

const breadCrumbName = 'navigation';

/// Records a breadcrumb for every page route change, and tells session replay about every route
/// change, dialogs and sheets included, so it can take a new snapshot once the transition ends.
class NewRelicNavigationObserver extends RouteObserver<PageRoute<dynamic>> {
  /// Forwards route changes to whichever session replay recorder is running, if any.
  final ReplayNavigatorObserver _replayObserver = ReplayNavigatorObserver(
    ReplayRouteSignals.routeSettled,
    onTransitionStart: ReplayRouteSignals.transitionStart,
    onSnapshotNeeded: ReplayRouteSignals.snapshotNeeded,
  );

  static bool _replayFailureLogged = false;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    _forwardToReplay((observer) => observer.didPop(route, previousRoute));
    // Only record if both routes are PageRoute
    if (route is PageRoute && previousRoute is PageRoute) {
      _recordNavigation('didPop', route, previousRoute);
    }
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    _forwardToReplay((observer) => observer.didPush(route, previousRoute));
    // Only record if the main route is PageRoute
    if (route is PageRoute) {
      _recordNavigation('didPush', previousRoute, route);
    }
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    _forwardToReplay((observer) => observer.didReplace(newRoute: newRoute, oldRoute: oldRoute));
    // Only record if both routes are PageRoute
    if (newRoute is PageRoute && oldRoute is PageRoute) {
      _recordNavigation('didReplace', oldRoute, newRoute);
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    _forwardToReplay((observer) => observer.didRemove(route, previousRoute));
  }

  /// Session replay must never break the app's navigation or its breadcrumbs, so a failure here is
  /// logged once and swallowed.
  void _forwardToReplay(void Function(ReplayNavigatorObserver observer) forward) {
    // With no recorder running there is nothing to tell, so skip the replay observer's work,
    // including the animation listener it adds to a route.
    if (!ReplayRouteSignals.isAttached) return;
    try {
      forward(_replayObserver);
    } catch (error, stackTrace) {
      if (_replayFailureLogged) return;
      _replayFailureLogged = true;
      developer.log(
        'Session replay could not handle a route change',
        name: 'newrelic.sessionReplay',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Records navigation event
  void _recordNavigation(
    String methodType,
    Route<dynamic>? fromRoute,
    Route<dynamic>? toRoute,
  ) {
    NewrelicMobile.instance.recordBreadcrumb(
      breadCrumbName,
      eventAttributes: {
        'methodType': methodType,
        'from': _getRouteName(fromRoute?.settings),
        'to': _getRouteName(toRoute?.settings),
      },
    );
  }

  /// Extracts route name for all route types
  String _getRouteName(RouteSettings? settings) {
    if (settings == null) {
      return '/';
    }

    if (settings is MaterialPage) {
      return _formatPageName(settings.child, settings.key, settings.name);
    }

    if (settings is CupertinoPage) {
      return _formatPageName(settings.child, settings.key, settings.name);
    }

    if (settings is CustomTransitionPage) {
      return _formatPageName(settings.child, settings.key, settings.name);
    }

    if (settings is NoTransitionPage) {
      return _formatPageName(settings.child, settings.key, settings.name);
    }

    // Handle standard routes
    return settings.name ?? '/';
  }

  String _formatPageName(Widget child, LocalKey? key, String? fallbackName) {
    final childString = child.toString();

    if (childString.isEmpty) {
      return fallbackName ?? '/';
    }

    // When key is null, toString() returns "null" as a string
    return '$childString(${key.toString()})';
  }
}
