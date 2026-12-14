/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:collection';
import 'dart:developer' as developer;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'capture_frame.dart';

/// Builds the node for [box], whose global rect is [rect]. [icon] is the nearest [Icon]
/// widget above [element], if any.
typedef NodeExtractor = CaptureNode Function(Element element, RenderBox box, Rect rect, Icon? icon);

/// A node with nothing but its rect.
CaptureNode plainBoxNode(Element element, RenderBox box, Rect rect, Icon? icon) =>
    CaptureNode(kind: CaptureKind.box, rect: rect, renderObject: box, element: element);

/// Walks the onstage Element tree into a [CaptureFrame]: one node per attached, laid-out
/// [RenderBox] of the first view, nested as the render tree paints them.
class RenderTreeWalker {
  RenderTreeWalker({NodeExtractor? extractor, int Function()? clock})
      : _extractor = extractor ?? plainBoxNode,
        _clock = clock ?? _now;

  final NodeExtractor _extractor;
  final int Function() _clock;

  static final Set<Type> _loggedErrors = <Type>{};

  /// The frame for the tree under [root] (by default the app's root element), or null if
  /// there's no view yet or the walk failed. Never throws.
  CaptureFrame? capture([Element? root]) {
    try {
      final start = root ?? WidgetsBinding.instance.rootElement;
      if (start == null) return null;
      final walk = _Walk(_extractor);
      walk.visit(start);
      final frameRoot = walk.root;
      final viewSize = walk.viewSize;
      if (frameRoot == null || viewSize == null) return null;
      return CaptureFrame(timestampMs: _clock(), viewportSize: viewSize, root: frameRoot);
    } catch (error, stackTrace) {
      // Logged once per error type: a broken walk would otherwise log every tick.
      if (_loggedErrors.add(error.runtimeType)) {
        developer.log('Session replay capture failed', name: 'newrelic.sessionReplay', error: error, stackTrace: stackTrace);
      }
      return null;
    }
  }

  static int _now() => DateTime.now().millisecondsSinceEpoch;
}

class _Walk {
  _Walk(this._extractor);

  final NodeExtractor _extractor;
  final Map<RenderObject, CaptureNode> _emitted = HashMap<RenderObject, CaptureNode>.identity();

  CaptureNode? root;
  Size? viewSize;

  void visit(Element element) {
    CaptureNode? node;
    CaptureNode? parent;
    if (element is RenderObjectElement) {
      final renderObject = element.renderObject;
      if (root == null) {
        if (renderObject is RenderView) {
          viewSize = renderObject.size;
          root = CaptureNode(
            kind: CaptureKind.box,
            rect: Offset.zero & renderObject.size,
            renderObject: renderObject,
            element: element,
          );
          _emitted[renderObject] = root!;
        }
      } else if (renderObject is RenderBox && renderObject.attached && renderObject.hasSize) {
        parent = _nearestEmittedAncestor(renderObject);
        if (parent != null) {
          final rect = MatrixUtils.transformRect(renderObject.getTransformTo(null), Offset.zero & renderObject.size);
          node = _extractor(element, renderObject, rect, null);
          parent.children.add(node);
          _emitted[renderObject] = node;
        }
      }
    }

    // Skips what isn't onstage: offstage routes, Offstage, hidden IndexedStack children and
    // list items outside the viewport. The framework's own definition, free of class names.
    element.debugVisitOnstageChildren(visit);

    if (node != null && node.rect.isEmpty && node.children.isEmpty) {
      parent!.children.remove(node);
      _emitted.remove(node.renderObject);
    }
  }

  /// The node of the closest render ancestor emitted in this frame. Null outside the first
  /// view, whose root is the only node without a parent.
  CaptureNode? _nearestEmittedAncestor(RenderObject renderObject) {
    for (RenderObject? ancestor = renderObject.parent; ancestor != null; ancestor = ancestor.parent) {
      final node = _emitted[ancestor];
      if (node != null) return node;
    }
    return null;
  }
}
