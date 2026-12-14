/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:collection';
import 'dart:developer' as developer;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'capture_frame.dart';
import 'extractors.dart';

/// Builds the node for [box], whose global rect is [rect]. [icon] is the nearest [Icon]
/// widget above [element], if any.
typedef NodeExtractor = CaptureNode Function(Element element, RenderBox box, Rect rect, Icon? icon);

/// Walks the onstage Element tree into a [CaptureFrame]: one node per attached, laid-out
/// [RenderBox] of the first view, nested as the render tree paints them.
class RenderTreeWalker {
  RenderTreeWalker({NodeExtractor? extractor, int Function()? clock})
      : _extractor = extractor ?? extractNode,
        _clock = clock ?? _now;

  final NodeExtractor _extractor;
  final int Function() _clock;

  /// The frame for the tree under [root] (by default the app's root element), or null if
  /// there's no view yet or the walk failed. Never throws.
  CaptureFrame? capture([Element? root]) {
    try {
      final start = root ?? WidgetsBinding.instance.rootElement;
      if (start == null) return null;
      final walk = _Walk(_extractor);
      walk.visit(start, null);
      final frameRoot = walk.root;
      final viewSize = walk.viewSize;
      if (frameRoot == null || viewSize == null) return null;
      return CaptureFrame(timestampMs: _clock(), viewportSize: viewSize, root: frameRoot);
    } catch (error, stackTrace) {
      _logOnce('Session replay capture failed', error, stackTrace);
      return null;
    }
  }

  static int _now() => DateTime.now().millisecondsSinceEpoch;
}

final Set<Type> _loggedErrors = <Type>{};

/// Logs once per error type: a broken walk or extractor would otherwise log every tick.
void _logOnce(String message, Object error, StackTrace stackTrace) {
  if (_loggedErrors.add(error.runtimeType)) {
    developer.log(message, name: 'newrelic.sessionReplay', error: error, stackTrace: stackTrace);
  }
}

class _Walk {
  _Walk(this._extractor);

  final NodeExtractor _extractor;
  final Map<RenderObject, CaptureNode> _emitted = HashMap<RenderObject, CaptureNode>.identity();

  CaptureNode? root;
  Size? viewSize;

  void visit(Element element, Icon? icon) {
    final widget = element.widget;
    final nearestIcon = widget is Icon ? widget : icon;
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
          node = _extract(element, renderObject, rect, nearestIcon);
          parent.children.add(node);
          _emitted[renderObject] = node;
        }
      }
    }

    // Skips what isn't onstage: offstage routes, Offstage, hidden IndexedStack children and
    // list items outside the viewport. The framework's own definition, free of class names.
    element.debugVisitOnstageChildren((child) => visit(child, nearestIcon));

    if (node != null && node.rect.isEmpty && node.children.isEmpty) {
      parent!.children.remove(node);
      _emitted.remove(node.renderObject);
    }
  }

  /// A node that fails to extract stays, as a plain box: the rest of the frame is still good.
  CaptureNode _extract(Element element, RenderBox box, Rect rect, Icon? icon) {
    try {
      return _extractor(element, box, rect, icon);
    } catch (error, stackTrace) {
      _logOnce('Session replay could not read a node', error, stackTrace);
      return plainBoxNode(element, box, rect, icon);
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
