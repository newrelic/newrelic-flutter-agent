/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'argb.dart';
import 'capture_frame.dart';

/// A node with nothing but its rect: what an unknown render type, or one whose extractor
/// failed, becomes.
CaptureNode plainBoxNode(Element element, RenderBox box, Rect rect, Icon? icon) =>
    CaptureNode(kind: CaptureKind.box, rect: rect, renderObject: box, element: element);

/// The node for [box], read by render type, or from [element]'s widget where the render type
/// is private. Every check is a type test, so it holds on an obfuscated build.
CaptureNode extractNode(Element element, RenderBox box, Rect rect, Icon? icon) {
  if (box is RenderParagraph) {
    final style = _textStyle(_firstStyle(box.text), box.textScaler);
    final iconData = icon?.icon;
    if (iconData != null) {
      return CaptureNode(
        kind: CaptureKind.icon,
        rect: rect,
        renderObject: box,
        element: element,
        icon: CaptureIcon(
          codePoint: iconData.codePoint,
          fontFamily: style.fontFamily,
          color: style.color,
          size: style.fontSize,
        ),
      );
    }
    return CaptureNode(
      kind: CaptureKind.text,
      rect: rect,
      renderObject: box,
      element: element,
      text: CaptureText(text: _plainText(box.text), style: style, textAlign: box.textAlign),
    );
  }
  if (box is RenderEditable) {
    final text = box.text;
    return CaptureNode(
      kind: CaptureKind.editable,
      rect: rect,
      renderObject: box,
      element: element,
      // What the field draws: a password field holds its obscuring characters, never the password.
      editable: CaptureEditable(
        text: text == null ? '' : _plainText(text),
        obscureText: box.obscureText,
        style: _textStyle(text == null ? null : _firstStyle(text), box.textScaler),
        textAlign: box.textAlign,
      ),
    );
  }
  return plainBoxNode(element, box, rect, icon);
}

String _plainText(InlineSpan span) => span.toPlainText(includeSemanticsLabels: false, includePlaceholders: false);

/// The root span's style, or the first descendant's when the root has none.
TextStyle? _firstStyle(InlineSpan span) {
  TextStyle? found = span.style;
  if (found != null) return found;
  span.visitChildren((child) {
    found = child.style;
    return found == null;
  });
  return found;
}

CaptureTextStyle _textStyle(TextStyle? style, TextScaler textScaler) {
  final color = style?.color;
  final decoration = style?.decoration;
  return CaptureTextStyle(
    color: color == null ? null : argb(color),
    fontSize: textScaler.scale(style?.fontSize ?? _defaultFontSize),
    fontWeight: style?.fontWeight?.value,
    italic: style?.fontStyle == FontStyle.italic,
    fontFamily: style?.fontFamily,
    underline: decoration?.contains(TextDecoration.underline) ?? false,
    lineThrough: decoration?.contains(TextDecoration.lineThrough) ?? false,
  );
}

/// The size Flutter draws text at when no style sets one.
const double _defaultFontSize = 14;
