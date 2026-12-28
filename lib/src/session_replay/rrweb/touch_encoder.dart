/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/gestures.dart';

import '../capture/capture_frame.dart';
import 'node_id_allocator.dart';
import 'rrweb_constants.dart';

/// The node under [point]: the deepest, last-painted one whose rect holds it, or null.
/// A node that clips its children hides them outside its rect, so they're skipped when [point]
/// isn't inside it. Other parents don't prune their children, because a child can paint outside
/// its parent.
CaptureNode? hitTestFrame(CaptureFrame frame, Offset point) {
  CaptureNode? hit;
  void visit(CaptureNode node) {
    final inside = node.rect.contains(point);
    if (inside) hit = node;
    if (node.style.clips && !inside) return;
    node.children.forEach(visit);
  }

  visit(frame.root);
  return hit;
}

class _Move {
  _Move(this.x, this.y, this.timestamp);
  final double x;
  final double y;
  final int timestamp;
}

class _Touch {
  _Touch({required this.nodeId});

  /// Null when the touch is dropped.
  final int? nodeId;
  final List<_Move> moves = <_Move>[];

  bool get dropped => nodeId == null;
}

/// Turns pointer events into rrweb touch events. Whether a touch is kept is decided where it
/// starts, from [frame]: one inside a blocked or touch-masked node, or with no frame to check,
/// is dropped whole.
class TouchEncoder {
  TouchEncoder({required NodeIdAllocator ids, required int Function() clock, this.moveFlushMs = 500})
      : _ids = ids,
        _clock = clock;

  final NodeIdAllocator _ids;
  final int Function() _clock;

  /// How long moves may wait in the buffer before they're sent.
  final int moveFlushMs;

  /// The last frame captured.
  CaptureFrame? frame;

  final Map<int, _Touch> _touches = <int, _Touch>{};

  /// The events [event] completes, if any.
  List<Map<String, dynamic>> handle(PointerEvent event) {
    if (event is PointerDownEvent) return _down(event);
    if (event is PointerMoveEvent) return _move(event);
    if (event is PointerUpEvent || event is PointerCancelEvent) return _end(event);
    return <Map<String, dynamic>>[];
  }

  /// The moves still buffered, as events.
  List<Map<String, dynamic>> flush() {
    final events = <Map<String, dynamic>>[];
    for (final touch in _touches.values) {
      final moves = _moveEvent(touch);
      if (moves != null) events.add(moves);
    }
    return events;
  }

  void reset() => _touches.clear();

  List<Map<String, dynamic>> _down(PointerDownEvent event) {
    final current = frame;
    final hit = current == null ? null : hitTestFrame(current, event.position);
    final nodeId = (hit == null || hit.touchMasked || hit.blocked) ? null : _ids.idFor(hit.renderObject);
    final touch = _Touch(nodeId: nodeId);
    _touches[event.pointer] = touch;
    if (touch.dropped) return <Map<String, dynamic>>[];
    return <Map<String, dynamic>>[_interaction(RRWebMouseInteraction.touchStart, touch.nodeId!, event.position)];
  }

  List<Map<String, dynamic>> _move(PointerMoveEvent event) {
    final touch = _touches[event.pointer];
    if (touch == null || touch.dropped) return <Map<String, dynamic>>[];
    final now = _clock();
    touch.moves.add(_Move(event.position.dx, event.position.dy, now));
    if (now - touch.moves.first.timestamp < moveFlushMs) return <Map<String, dynamic>>[];
    return <Map<String, dynamic>>[_moveEvent(touch)!];
  }

  List<Map<String, dynamic>> _end(PointerEvent event) {
    final touch = _touches.remove(event.pointer);
    if (touch == null || touch.dropped) return <Map<String, dynamic>>[];
    final events = <Map<String, dynamic>>[];
    final moves = _moveEvent(touch);
    if (moves != null) events.add(moves);
    events.add(_interaction(RRWebMouseInteraction.touchEnd, touch.nodeId!, event.position));
    return events;
  }

  Map<String, dynamic> _interaction(int type, int nodeId, Offset position) => <String, dynamic>{
        'type': RRWebEventType.incrementalSnapshot,
        'timestamp': _clock(),
        'data': <String, dynamic>{
          'source': RRWebSource.mouseInteraction,
          'type': type,
          'id': nodeId,
          'x': _round(position.dx),
          'y': _round(position.dy),
        },
      };

  /// The buffered moves as one event stamped at the last move, each position offset back from it.
  Map<String, dynamic>? _moveEvent(_Touch touch) {
    if (touch.moves.isEmpty) return null;
    final last = touch.moves.last.timestamp;
    final event = <String, dynamic>{
      'type': RRWebEventType.incrementalSnapshot,
      'timestamp': last,
      'data': <String, dynamic>{
        'source': RRWebSource.touchMove,
        'positions': <Map<String, dynamic>>[
          for (final move in touch.moves)
            <String, dynamic>{
              'id': touch.nodeId,
              'x': _round(move.x),
              'y': _round(move.y),
              'timeOffset': move.timestamp - last,
            },
        ],
      },
    };
    touch.moves.clear();
    return event;
  }

  static double _round(double value) => (value * 100).round() / 100;
}
