/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';

/// Nodes only keep a reference to an element; nothing here reads it, so one unmounted element
/// stands in for all of them.
final Element _element = const SizedBox().createElement();

/// A render object to key a fake node on. Keep it in a variable to get the same node again.
RenderObject newRenderObject() => RenderConstrainedBox(additionalConstraints: const BoxConstraints());

CaptureNode fakeNode({
  RenderObject? renderObject,
  CaptureKind kind = CaptureKind.box,
  Rect rect = const Rect.fromLTWH(0, 0, 10, 10),
  CaptureStyle style = CaptureStyle.none,
  List<CaptureNode>? children,
  CaptureText? text,
  CaptureEditable? editable,
  CaptureIcon? icon,
  bool masked = false,
  bool blocked = false,
  bool touchMasked = false,
}) {
  return CaptureNode(
    kind: kind,
    rect: rect,
    style: style,
    children: children,
    renderObject: renderObject ?? newRenderObject(),
    element: _element,
    text: text,
    editable: editable,
    icon: icon,
    masked: masked,
    blocked: blocked,
    touchMasked: touchMasked,
  );
}

CaptureFrame fakeFrame(CaptureNode root, {int timestampMs = 1000, Size size = const Size(100, 200)}) {
  return CaptureFrame(timestampMs: timestampMs, viewportSize: size, root: root);
}
