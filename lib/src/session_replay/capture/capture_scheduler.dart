/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:async';

import 'package:flutter/scheduler.dart';

import 'capture_frame.dart';
import 'capture_log.dart';

/// Runs [capture] every [interval] and hands each frame to [onFrame]. A tick that lands while a
/// frame is scheduled or being drawn waits for that frame to finish, so sizes are final. An
/// idle tree is already laid out, so an idle tick walks at once. It never schedules a frame.
class CaptureScheduler {
  CaptureScheduler({
    required CaptureFrame? Function() capture,
    required void Function(CaptureFrame frame) onFrame,
    this.interval = const Duration(seconds: 1),
  })  : _capture = capture,
        _onFrame = onFrame;

  final CaptureFrame? Function() _capture;
  final void Function(CaptureFrame frame) _onFrame;
  final Duration interval;

  Timer? _timer;
  bool _walkPending = false;

  /// Changes on every stop, so a post-frame walk queued before it doesn't run. Post-frame
  /// callbacks can't be removed.
  int _generation = 0;

  bool get isRunning => _timer != null;

  void start() {
    _timer ??= Timer.periodic(interval, (_) => _tick());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _walkPending = false;
    _generation++;
  }

  void _tick() {
    final binding = SchedulerBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.idle && !binding.hasScheduledFrame) {
      _walk();
      return;
    }
    if (_walkPending) return;
    _walkPending = true;
    final generation = _generation;
    binding.addPostFrameCallback((_) {
      if (generation != _generation) return;
      _walkPending = false;
      _walk();
    });
  }

  void _walk() {
    try {
      final frame = _capture();
      if (frame != null) _onFrame(frame);
    } catch (error, stackTrace) {
      // Runs from a timer or a frame callback: anything that escapes would reach the app's zone.
      logCaptureErrorOnce('Session replay could not deliver a frame', error, stackTrace);
    }
  }
}
