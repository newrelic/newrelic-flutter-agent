/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:developer' as developer;

final Set<Type> _loggedErrors = <Type>{};

/// Logs [error] once per error type: a failure in a capture that runs every tick would
/// otherwise log every tick. `print` and `debugPrint` would reach the app's New Relic logs.
void logCaptureErrorOnce(String message, Object error, StackTrace stackTrace) {
  if (_loggedErrors.add(error.runtimeType)) {
    developer.log(message, name: 'newrelic.sessionReplay', error: error, stackTrace: stackTrace);
  }
}
