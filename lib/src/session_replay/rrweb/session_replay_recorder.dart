/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:async';
import 'dart:ui';

import 'package:flutter/gestures.dart';

import '../capture/capture_frame.dart';
import '../capture/capture_log.dart';
import 'frame_differ.dart';
import 'node_id_allocator.dart';
import 'rnode.dart';
import 'rnode_builder.dart';
import 'rrweb_encoder.dart';
import 'touch_encoder.dart';

/// Receives events in play order. Never called with an empty list.
typedef ReplayEventSink = void Function(List<Map<String, dynamic>> events);

typedef PeriodicTimerFactory = Timer Function(Duration interval, void Function(Timer timer) callback);

/// Turns captured frames, route changes and pointer events into rrweb events.
///
/// A frame becomes a Meta + FullSnapshot on the first frame, after [requestFullSnapshot] (a
/// route change), once a new viewport size has held for two frames, and after every
/// [snapshotInterval] whether or not anything changed. Any other frame becomes one mutation,
/// or nothing if it looks the same. The interval is a fixed clock: other snapshots don't reset it.
class SessionReplayRecorder {
  SessionReplayRecorder({
    required ReplayEventSink onEvents,
    int Function()? clock,
    PeriodicTimerFactory? timerFactory,
    this.snapshotInterval = const Duration(seconds: 60),
    this.attachPointerRoute = true,
    NodeIdAllocator? ids,
  })  : _onEvents = onEvents,
        _clock = clock ?? _systemClock,
        _timerFactory = timerFactory ?? Timer.periodic,
        _ids = ids ?? NodeIdAllocator() {
    _builder = RNodeBuilder(_ids);
    _touch = TouchEncoder(ids: _ids, clock: _clock);
  }

  final ReplayEventSink _onEvents;
  final int Function() _clock;
  final PeriodicTimerFactory _timerFactory;
  final NodeIdAllocator _ids;
  final Duration snapshotInterval;

  /// Whether [start] listens to every pointer event through the gesture binding. Tests that
  /// call [handlePointer] directly turn it off.
  final bool attachPointerRoute;

  late final RNodeBuilder _builder;
  late final TouchEncoder _touch;
  final RRWebEncoder _encoder = RRWebEncoder();
  final FrameDiffer _differ = const FrameDiffer();

  Timer? _timer;
  bool _running = false;
  bool _snapshotRequested = false;
  bool _periodicDue = false;
  RTree? _previous;

  /// The viewport size of the last snapshot, and a different size seen since.
  Size? _snapshotSize;
  Size? _pendingSize;
  int _lastTimestamp = 0;

  static int _systemClock() => DateTime.now().millisecondsSinceEpoch;

  bool get isRunning => _running;

  void start() {
    if (_running) return;
    _running = true;
    _timer = _timerFactory(snapshotInterval, (_) => _periodicDue = true);
    if (attachPointerRoute) GestureBinding.instance.pointerRouter.addGlobalRoute(handlePointer);
  }

  /// Stops recording and forgets the frame. A later [start] begins with a full snapshot.
  void stop() {
    if (!_running) return;
    _running = false;
    _timer?.cancel();
    _timer = null;
    if (attachPointerRoute) GestureBinding.instance.pointerRouter.removeGlobalRoute(handlePointer);
    _snapshotRequested = false;
    _periodicDue = false;
    _previous = null;
    _snapshotSize = null;
    _pendingSize = null;
    _touch.reset();
    _touch.frame = null;
  }

  /// Takes a full snapshot at the next frame. A navigator observer calls this on a route change.
  void requestFullSnapshot() {
    if (_running) _snapshotRequested = true;
  }

  void onFrame(CaptureFrame frame) {
    if (!_running) return;
    try {
      _process(frame);
    } catch (error, stackTrace) {
      logCaptureErrorOnce('Session replay could not encode a frame', error, stackTrace);
    }
  }

  void handlePointer(PointerEvent event) {
    if (!_running) return;
    try {
      _emit(_touch.handle(event));
    } catch (error, stackTrace) {
      logCaptureErrorOnce('Session replay could not record a touch', error, stackTrace);
    }
  }

  void _process(CaptureFrame frame) {
    final tree = _builder.build(frame);
    // Moves buffered since the last frame happened before it.
    final events = <Map<String, dynamic>>[..._touch.flush()];
    _touch.frame = frame;
    final previous = _previous;
    final sizeHeld = _sizeHeld(frame.viewportSize);
    final full = previous == null || _snapshotRequested || _periodicDue || sizeHeld;
    if (previous == null || full) {
      events.add(_encoder.meta(frame.viewportSize, frame.timestampMs));
      events.add(_encoder.fullSnapshot(tree, frame.timestampMs));
      _snapshotRequested = false;
      _periodicDue = false;
      _snapshotSize = frame.viewportSize;
      _pendingSize = null;
    } else {
      final mutation = _differ.diff(previous, tree);
      if (mutation != null) events.add(_encoder.incremental(mutation, frame.timestampMs));
    }
    _previous = tree;
    _emit(events);
  }

  /// Whether [size] differs from the last snapshot's and was already seen on the frame before.
  /// A rotation animation passes through sizes that don't repeat; the final one does.
  bool _sizeHeld(Size size) {
    if (_snapshotSize == null) return false;
    if (size == _snapshotSize) {
      _pendingSize = null;
      return false;
    }
    if (size == _pendingSize) return true;
    _pendingSize = size;
    return false;
  }

  /// Sends [events] on, raising any timestamp that would go backwards to the last one sent.
  /// A Meta and its FullSnapshot share a timestamp, so they stay together.
  void _emit(List<Map<String, dynamic>> events) {
    if (events.isEmpty) return;
    for (final event in events) {
      final timestamp = event['timestamp'] as int;
      final clamped = timestamp < _lastTimestamp ? _lastTimestamp : timestamp;
      event['timestamp'] = clamped;
      _lastTimestamp = clamped;
    }
    _onEvents(events);
  }
}
