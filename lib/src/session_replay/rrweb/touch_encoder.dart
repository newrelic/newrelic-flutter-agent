/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:ui';

import 'package:flutter/gestures.dart';

import '../capture/capture_frame.dart';
import 'node_id_allocator.dart';
import 'rrweb_constants.dart';

/// What a touch needs to know about one captured node, copied out of the frame so that the
/// render objects, elements and images behind it aren't kept alive.
class HitNode {
  const HitNode({
    required this.rect,
    required this.nodeId,
    required this.dropsTouches,
    required this.clips,
    required this.children,
  });

  final Rect rect;

  /// The rrweb id of the node's element.
  final int nodeId;

  /// Whether a touch that starts here is dropped: the node is blocked or touch-masked.
  final bool dropsTouches;

  /// Whether the node hides its children outside [rect].
  final bool clips;

  /// In paint order.
  final List<HitNode> children;

  /// Copies [node] and its descendants, taking ids from [ids].
  static HitNode of(CaptureNode node, NodeIdAllocator ids) => HitNode(
        rect: node.rect,
        nodeId: ids.idFor(node.renderObject),
        dropsTouches: node.touchMasked || node.blocked,
        clips: node.style.clips,
        children: List<HitNode>.unmodifiable(node.children.map((child) => HitNode.of(child, ids))),
      );

  /// The node under [point]: the deepest, last-painted one whose rect holds it, or null.
  /// A node that clips its children hides them outside its rect, so they're skipped when [point]
  /// isn't inside it. Other parents don't prune their children, because a child can paint outside
  /// its parent.
  HitNode? hit(Offset point) {
    HitNode? found;
    void visit(HitNode node) {
      final inside = node.rect.contains(point);
      if (inside) found = node;
      if (node.clips && !inside) return;
      node.children.forEach(visit);
    }

    visit(this);
    return found;
  }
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
/// starts, from the frame set with [frame]: one inside a blocked or touch-masked node, or with no frame to check,
/// is dropped whole.
class TouchEncoder {
  TouchEncoder({required NodeIdAllocator ids, required int Function() clock, this.moveFlushMs = 500})
      : _ids = ids,
        _clock = clock;

  final NodeIdAllocator _ids;
  final int Function() _clock;

  /// How long moves may wait in the buffer before they're sent.
  final int moveFlushMs;

  HitNode? _hitTree;

  /// Sets the last frame captured; null forgets it. Only what hit-testing needs is copied, so
  /// the frame, its render objects and its images are not retained.
  set frame(CaptureFrame? value) {
    _hitTree = value == null ? null : HitNode.of(value.root, _ids);
  }

  final Map<int, _Touch> _touches = <int, _Touch>{};

  /// Returned for every event that completes nothing. Shared, so callers must not modify it.
  static const List<Map<String, dynamic>> _none = <Map<String, dynamic>>[];

  /// The events [event] completes, if any.
  List<Map<String, dynamic>> handle(PointerEvent event) {
    if (event is PointerDownEvent) return _down(event);
    if (event is PointerMoveEvent) return _move(event);
    if (event is PointerUpEvent || event is PointerCancelEvent) return _end(event);
    return _none;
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
    final hit = _hitTree?.hit(event.position);
    final nodeId = (hit == null || hit.dropsTouches) ? null : hit.nodeId;
    final touch = _Touch(nodeId: nodeId);
    _touches[event.pointer] = touch;
    if (touch.dropped) return _none;
    return <Map<String, dynamic>>[_interaction(RRWebMouseInteraction.touchStart, touch.nodeId!, event.position)];
  }

  List<Map<String, dynamic>> _move(PointerMoveEvent event) {
    final touch = _touches[event.pointer];
    if (touch == null || touch.dropped) return _none;
    final now = _clock();
    touch.moves.add(_Move(event.position.dx, event.position.dy, now));
    if (now - touch.moves.first.timestamp < moveFlushMs) return _none;
    return <Map<String, dynamic>>[_moveEvent(touch)!];
  }

  List<Map<String, dynamic>> _end(PointerEvent event) {
    final touch = _touches.remove(event.pointer);
    if (touch == null || touch.dropped) return _none;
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
