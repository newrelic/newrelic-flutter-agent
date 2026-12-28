/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/widgets.dart';

/// Calls [_onRouteChange] whenever a route is pushed, popped, replaced or removed, dialogs and
/// sheets included, so the recorder can take a new full snapshot.
///
/// A [Navigator] reports only its own routes: add one observer to every Navigator that holds
/// screens, a nested one included.
class ReplayNavigatorObserver extends NavigatorObserver {
  ReplayNavigatorObserver(this._onRouteChange);

  final VoidCallback _onRouteChange;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _onRouteChange();

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _onRouteChange();

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _onRouteChange();

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _onRouteChange();
}
