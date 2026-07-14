/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:convert';

/// A rolling, time-windowed buffer of already-serialized rrweb events used for
/// **error-mode** session replay: instead of forwarding each event, error-mode
/// capture accumulates them here and flushes the whole window only when an
/// error occurs (see `newrelic_mobile_io.dart`).
///
/// The buffer keeps roughly the last [windowMs] of activity, pruned by each
/// event's own rrweb `timestamp`. Pruning is **checkpoint-aware**: the retained
/// slice always begins with a renderable base — a `FullSnapshot` (rrweb type 2),
/// preceded by its `Meta` (type 4) when present — so a drained window is always
/// playable. This relies on the capture emitting a fresh FullSnapshot every
/// N < [windowMs] (the `FrameProcessor.maxFullSnapshotIntervalMs` prereq), which
/// guarantees such a base exists inside the window.
///
/// Pure Dart (no Flutter / channel deps) so the prune logic is unit-testable.
class SessionReplayErrorBuffer {
  SessionReplayErrorBuffer({
    required this.windowMs,
    this.maxEvents = 2000,
    this.maxBytes = 2 * 1024 * 1024,
  });

  /// Rolling window length in milliseconds (match the native 15 s buffer).
  final int windowMs;

  /// Hard safety caps so a pathologically churny session can't grow unbounded.
  /// When exceeded, the buffer collapses to the most recent `[Meta,] Full`
  /// checkpoint — bounding memory without ever leaving an unrenderable slice.
  final int maxEvents;
  final int maxBytes;

  final List<_Buffered> _events = <_Buffered>[];
  int _approxBytes = 0;

  static const int _typeFull = 2;
  static const int _typeMeta = 4;

  bool get isEmpty => _events.isEmpty;
  int get length => _events.length;

  /// Running estimate of the serialized size of the buffered events (bytes).
  int get approxBytes => _approxBytes;

  /// Append one already-serialized rrweb event. Reads `type`/`timestamp` from
  /// the map. Does not prune — callers prune explicitly (typically by the just
  /// added event's timestamp).
  void add(Map<String, dynamic> event) {
    final int type = (event['type'] as num?)?.toInt() ?? -1;
    final int ts = (event['timestamp'] as num?)?.toInt() ?? 0;
    final int bytes = jsonEncode(event).length;
    _events.add(_Buffered(event, ts, type, bytes));
    _approxBytes += bytes;
  }

  /// Prune to the rolling window relative to [nowMs], keeping a renderable base.
  ///
  /// Keeps from the newest FullSnapshot whose timestamp has aged past the
  /// window cutoff (so in-window incrementals still have a base just behind the
  /// window edge); if no full has aged out yet, keeps from the first full
  /// (dropping any leading orphan events). A `Meta` immediately preceding the
  /// chosen full is retained with it. Then enforces the size caps.
  void prune(int nowMs) {
    if (_events.isEmpty) return;
    final int cutoff = nowMs - windowMs;

    int baseIdx = -1;
    for (int i = 0; i < _events.length; i++) {
      final e = _events[i];
      if (e.type == _typeFull && e.ts <= cutoff) baseIdx = i;
    }
    if (baseIdx == -1) {
      // No full has aged past the cutoff — keep from the first full so the
      // slice starts on a base and leading orphans are dropped.
      baseIdx = _events.indexWhere((e) => e.type == _typeFull);
      // No full at all yet: nothing renderable to anchor on; keep as-is until a
      // FullSnapshot arrives.
      if (baseIdx == -1) return;
    }
    // Retain a Meta emitted immediately before the base full (same checkpoint).
    if (baseIdx > 0 && _events[baseIdx - 1].type == _typeMeta) baseIdx -= 1;

    if (baseIdx > 0) _removeRange(0, baseIdx);
    _enforceCaps();
  }

  /// Return the buffered events (in insertion order) and clear the buffer.
  List<Map<String, dynamic>> drain() {
    final out = _events.map((e) => e.json).toList();
    _events.clear();
    _approxBytes = 0;
    return out;
  }

  /// When over a cap, collapse to the most recent `[Meta,] Full` checkpoint.
  void _enforceCaps() {
    if (_events.length <= maxEvents && _approxBytes <= maxBytes) return;
    int lastFull = -1;
    for (int i = _events.length - 1; i >= 0; i--) {
      if (_events[i].type == _typeFull) {
        lastFull = i;
        break;
      }
    }
    if (lastFull <= 0) return; // no full, or already at the front — can't trim
    int start = lastFull;
    if (_events[start - 1].type == _typeMeta) start -= 1;
    if (start > 0) _removeRange(0, start);
  }

  void _removeRange(int start, int end) {
    for (int i = start; i < end; i++) {
      _approxBytes -= _events[i].bytes;
    }
    _events.removeRange(start, end);
  }
}

class _Buffered {
  _Buffered(this.json, this.ts, this.type, this.bytes);
  final Map<String, dynamic> json;
  final int ts;
  final int type;
  final int bytes;
}
