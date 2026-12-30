/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/rendering.dart';

/// Hands out rrweb node ids for one session. A render object keeps its id for as long as it
/// lives, so a node is the same node from frame to frame. Ids are a plain counter: nothing
/// about the device or the user goes into them. A new session needs a new allocator.
class NodeIdAllocator {
  static const int documentId = 1;
  static const int htmlId = 2;
  static const int headId = 3;
  static const int styleId = 4;
  static const int styleTextId = 5;
  static const int bodyId = 6;
  static const int _firstNodeId = 7;

  int _next = _firstNodeId;
  final Expando<int> _ids = Expando<int>('newrelic.sessionReplay.nodeId');
  final Expando<int> _textIds = Expando<int>('newrelic.sessionReplay.textId');

  /// The id of the element for [renderObject].
  int idFor(RenderObject renderObject) => _ids[renderObject] ??= _next++;

  /// The id of the text child of the element for [renderObject].
  int textIdFor(RenderObject renderObject) => _textIds[renderObject] ??= _next++;
}
