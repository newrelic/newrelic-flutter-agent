/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import '../capture/capture_frame.dart';
import 'masking_engine.dart';

/// [node] with [decision] applied: a masked node's text is one `*` per character (per Unicode
/// code point) and its image or icon glyph is dropped, keeping its style and size; a blocked
/// node has no content and no children.
CaptureNode redact(CaptureNode node, MaskDecision decision) {
  final blocked = decision.blocked;
  final masked = decision.masked || blocked;
  return CaptureNode(
    kind: node.kind,
    rect: node.rect,
    style: node.style,
    children: blocked ? <CaptureNode>[] : node.children,
    renderObject: node.renderObject,
    element: node.element,
    text: blocked ? null : (masked ? _maskedText(node.text) : node.text),
    editable: blocked ? null : (masked ? _maskedEditable(node.editable) : node.editable),
    icon: blocked ? null : (masked ? _maskedIcon(node.icon) : node.icon),
    image: blocked ? null : (masked ? _maskedImage(node.image) : node.image),
    masked: masked,
    blocked: blocked,
    touchMasked: decision.touchMasked,
  );
}

CaptureText? _maskedText(CaptureText? text) =>
    text == null ? null : CaptureText(text: _stars(text.text), style: text.style, textAlign: text.textAlign);

CaptureEditable? _maskedEditable(CaptureEditable? editable) => editable == null
    ? null
    : CaptureEditable(
        text: _stars(editable.text),
        obscureText: editable.obscureText,
        style: editable.style,
        textAlign: editable.textAlign,
      );

CaptureIcon? _maskedIcon(CaptureIcon? icon) =>
    icon == null ? null : CaptureIcon(codePoint: null, fontFamily: icon.fontFamily, color: icon.color, size: icon.size);

CaptureImage? _maskedImage(CaptureImage? image) => image == null
    ? null
    : CaptureImage(
        pixelWidth: image.pixelWidth,
        pixelHeight: image.pixelHeight,
        fit: image.fit,
        color: image.color,
        colorBlendMode: image.colorBlendMode,
      );

String _stars(String text) => '*' * text.runes.length;
