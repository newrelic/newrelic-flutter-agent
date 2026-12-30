/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:ui';

import 'package:flutter/gestures.dart';

import '../capture/capture_frame.dart';
import '../capture/capture_log.dart';
import 'frame_differ.dart';
import 'node_id_allocator.dart';
import 'replay_route_signals.dart';
import 'rnode.dart';
import 'rnode_builder.dart';
import 'rrweb_encoder.dart';
import 'touch_encoder.dart';

/// Receives events in play order. Never called with an empty list.
typedef ReplayEventSink = void Function(List<Map<String, dynamic>> events);

/// Turns captured frames, route changes and pointer events into rrweb events.
///
/// A frame becomes a Meta + FullSnapshot on the first frame, after [requestFullSnapshot] or [transitionSettled] (a
/// route change), once a new viewport size has held for two frames, and every [snapshotInterval]
/// whether or not anything changed. Any other frame becomes one mutation, or nothing if it looks
/// the same.
///
/// The interval is driven by frame timestamps, not a timer of its own: frames arrive from the
/// capture scheduler about once a second, and the first frame after each interval boundary takes
/// the snapshot. The boundaries are anchored to the first frame and other snapshots don't move
/// them. A long gap between frames yields one snapshot, not a burst.
///
/// While running, the recorder listens to [ReplayRouteSignals], which `NewRelicNavigationObserver`
/// feeds, so an app that already uses that observer needs no other setup.
///
/// A route change is not snapshotted at once: mid-transition both screens are on stage. A
/// navigator observer calls [holdForTransition] when a transition starts, and the recorder emits
/// nothing, so the replay keeps showing the last screen, until [transitionSettled] has arrived for
/// every transition held for. If that never happens, the first frame at least [maxTransitionHold]
/// after the first held one ends the hold and takes the snapshot anyway.
///
/// While running, the gesture binding's pointer router holds a reference to the recorder, from
/// [start] until [stop]. An owner must call [stop] on teardown, or the recorder (and what it
/// retains) stays alive.
///
/// If handling a frame fails (encoding, diffing or the sink), the next frame is a full snapshot
/// so the player never receives a mutation without a base to apply it to.
class SessionReplayRecorder {
  SessionReplayRecorder({
    required ReplayEventSink onEvents,
    int Function()? clock,
    this.snapshotInterval = const Duration(seconds: 60),
    this.maxTransitionHold = const Duration(seconds: 2),
    this.attachPointerRoute = true,
    NodeIdAllocator? ids,
  })  : assert(snapshotInterval > Duration.zero),
        assert(maxTransitionHold > Duration.zero),
        _onEvents = onEvents,
        _clock = clock ?? _systemClock,
        _ids = ids ?? NodeIdAllocator() {
    _builder = RNodeBuilder(_ids);
    _touch = TouchEncoder(ids: _ids, clock: _clock);
  }

  final ReplayEventSink _onEvents;
  final int Function() _clock;
  final NodeIdAllocator _ids;

  /// The time between periodic snapshots, measured in frame timestamps and anchored at the first
  /// frame. Must be positive.
  final Duration snapshotInterval;

  /// The longest a [holdForTransition] lasts, measured in frame timestamps from the first frame
  /// that was held. It is the fail-safe for a settle that never arrives, such as a route whose
  /// animation was disposed. Must be positive.
  final Duration maxTransitionHold;

  /// Whether [start] listens to every pointer event through the gesture binding. Tests that
  /// call [handlePointer] directly turn it off.
  final bool attachPointerRoute;

  late final RNodeBuilder _builder;
  late final TouchEncoder _touch;
  final RRWebEncoder _encoder = RRWebEncoder();
  final FrameDiffer _differ = const FrameDiffer();

  bool _running = false;
  bool _snapshotRequested = false;

  /// The route transitions still running, from [holdForTransition] to [transitionSettled]. Frames
  /// are held while there is one or more.
  int _pendingTransitions = 0;

  bool get _holding => _pendingTransitions > 0;

  /// The timestamp of the first frame skipped by the current hold, once there is one.
  int? _holdStartedAt;
  RTree? _previous;

  /// Each node's style as written in the last full snapshot's style sheet, which keeps a rule per
  /// element until the next snapshot.
  Map<int, Map<String, String>> _sheetStyles = const <int, Map<String, String>>{};

  /// The frame timestamp at or after which the next periodic snapshot is due.
  int? _nextPeriodicAt;

  /// The viewport size of the last snapshot, and a different size seen since.
  Size? _snapshotSize;
  Size? _pendingSize;
  int _lastTimestamp = 0;

  static int _systemClock() => DateTime.now().millisecondsSinceEpoch;

  bool get isRunning => _running;

  /// Starts recording. Unless [attachPointerRoute] is off, the gesture binding's pointer router
  /// keeps a reference to this recorder until [stop], so call [stop] when the owner is torn down.
  void start() {
    if (_running) return;
    if (attachPointerRoute) GestureBinding.instance.pointerRouter.addGlobalRoute(handlePointer);
    _running = true;
    // The app's NewRelicNavigationObserver reports route changes through this hub.
    ReplayRouteSignals.attach(
      this,
      onTransitionStart: holdForTransition,
      onSettled: transitionSettled,
      onSnapshotNeeded: requestFullSnapshot,
    );
  }

  /// Stops recording, removes the pointer route (releasing the router's reference to this
  /// recorder) and forgets the frame. Owners must call it on teardown. A later [start] begins with a full snapshot.
  void stop() {
    if (!_running) return;
    _running = false;
    ReplayRouteSignals.detach(this);
    if (attachPointerRoute) GestureBinding.instance.pointerRouter.removeGlobalRoute(handlePointer);
    _snapshotRequested = false;
    _pendingTransitions = 0;
    _holdStartedAt = null;
    _nextPeriodicAt = null;
    _previous = null;
    _sheetStyles = const <int, Map<String, String>>{};
    _snapshotSize = null;
    _pendingSize = null;
    _touch.reset();
    _touch.frame = null;
  }

  /// Emits nothing from the next frame on, until every transition held for has called
  /// [transitionSettled], or [maxTransitionHold] ends the hold. A navigator observer calls this
  /// when a route transition starts. Transitions can overlap, so each call needs its own
  /// [transitionSettled].
  void holdForTransition() {
    if (_running) _pendingTransitions++;
  }

  /// A transition that [holdForTransition] announced has settled: takes a full snapshot at the
  /// next frame, once no other transition is still running.
  void transitionSettled() {
    if (!_running) return;
    if (_pendingTransitions > 0) _pendingTransitions--;
    if (_pendingTransitions == 0) _holdStartedAt = null;
    _snapshotRequested = true;
  }

  /// Takes a full snapshot at the next frame, or at the first one after the hold if a transition
  /// is running. It never ends a hold: a navigator observer calls this for a route change that has
  /// no transition of its own to wait for, such as a removal.
  void requestFullSnapshot() {
    if (_running) _snapshotRequested = true;
  }

  void onFrame(CaptureFrame frame) {
    if (!_running) return;
    if (_holding && _skipHeldFrame(frame.timestampMs)) return;
    try {
      _process(frame);
    } catch (error, stackTrace) {
      logCaptureErrorOnce('Session replay could not encode a frame', error, stackTrace);
      // The player may or may not have this frame, so the next one starts again from a snapshot.
      _previous = null;
    }
  }

  /// Whether [timestamp]'s frame is skipped by the hold. A frame past the hold window ends the
  /// hold and takes the snapshot instead. A skipped frame changes nothing else, so the periodic
  /// cadence carries on from the frames that are processed.
  bool _skipHeldFrame(int timestamp) {
    final startedAt = _holdStartedAt ??= timestamp;
    if (timestamp - startedAt < maxTransitionHold.inMilliseconds) return true;
    _pendingTransitions = 0;
    _holdStartedAt = null;
    _snapshotRequested = true;
    return false;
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
    final periodicDue = _periodicSnapshotDue(frame.timestampMs);
    final tree = _builder.build(frame);
    // Moves buffered since the last frame happened before it.
    final events = <Map<String, dynamic>>[..._touch.flush()];
    final previous = _previous;
    final sizeHeld = _sizeHeld(frame.viewportSize);
    final full = previous == null || _snapshotRequested || periodicDue || sizeHeld;
    if (previous == null || full) {
      events.add(_encoder.meta(frame.viewportSize, frame.timestampMs));
      events.add(_encoder.fullSnapshot(tree, frame.timestampMs));
      _snapshotRequested = false;
      _snapshotSize = frame.viewportSize;
      _pendingSize = null;
      _sheetStyles = <int, Map<String, String>>{for (final entry in tree.nodes.entries) entry.key: entry.value.style};
    } else {
      final mutation = _differ.diff(previous, tree, sheetStyles: _sheetStyles);
      if (mutation != null) events.add(_encoder.incremental(mutation, frame.timestampMs));
    }
    _previous = tree;
    _emit(events);
    // Only once the player has the frame: if the diff or the sink threw, touches keep hit-testing
    // against the last frame it did get.
    _touch.frame = frame;
  }

  /// Whether a periodic snapshot is due at [timestamp]. Runs on every frame so the cadence keeps
  /// advancing when another trigger takes the snapshot. The first frame anchors the cadence, and a
  /// late frame moves the next boundary to the first anchored one after it.
  bool _periodicSnapshotDue(int timestamp) {
    final intervalMs = snapshotInterval.inMilliseconds;
    final next = _nextPeriodicAt;
    if (next == null) {
      _nextPeriodicAt = timestamp + intervalMs;
      return false;
    }
    if (timestamp < next) return false;
    _nextPeriodicAt = next + ((timestamp - next) ~/ intervalMs + 1) * intervalMs;
    return true;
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
