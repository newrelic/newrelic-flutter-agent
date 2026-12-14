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
    final drawn = text == null ? '' : _plainText(text);
    return CaptureNode(
      kind: CaptureKind.editable,
      rect: rect,
      renderObject: box,
      element: element,
      editable: CaptureEditable(
        // A password field briefly draws the character just typed in the clear, so it only
        // ever gets mask characters, one per character drawn.
        text: box.obscureText ? _passwordMask * drawn.length : drawn,
        obscureText: box.obscureText,
        style: _textStyle(text == null ? null : _firstStyle(text), box.textScaler),
        textAlign: box.textAlign,
      ),
    );
  }
  if (box is RenderImage) {
    final image = box.image;
    final color = box.color;
    return CaptureNode(
      kind: CaptureKind.image,
      rect: rect,
      renderObject: box,
      element: element,
      image: CaptureImage(
        image: image,
        pixelWidth: image?.width,
        pixelHeight: image?.height,
        fit: box.fit,
        color: color == null ? null : argb(color),
        colorBlendMode: box.colorBlendMode,
      ),
    );
  }
  if (box is RenderPhysicalModel) {
    return CaptureNode(
      kind: CaptureKind.shape,
      rect: rect,
      renderObject: box,
      element: element,
      style: CaptureStyle(
        color: argb(box.color),
        shadowColor: argb(box.shadowColor),
        elevation: box.elevation,
        isCircle: box.shape == BoxShape.circle,
        cornerRadius: box.shape == BoxShape.rectangle ? box.borderRadius?.topLeft.x : null,
        clips: box.clipBehavior != Clip.none,
      ),
    );
  }
  if (box is RenderPhysicalShape) {
    final clipper = box.clipper;
    final shape = clipper is ShapeBorderClipper ? clipper.shape : null;
    return CaptureNode(
      kind: CaptureKind.shape,
      rect: rect,
      renderObject: box,
      element: element,
      style: CaptureStyle(
        color: argb(box.color),
        shadowColor: argb(box.shadowColor),
        elevation: box.elevation,
        isCircle: shape is CircleBorder,
        cornerRadius: _shapeCornerRadius(shape, box.size, clipper is ShapeBorderClipper ? clipper.textDirection : null),
        clips: box.clipBehavior != Clip.none,
      ),
    );
  }
  final style = _boxStyle(element, box);
  if (style == null) return plainBoxNode(element, box, rect, icon);
  return CaptureNode(kind: CaptureKind.box, rect: rect, renderObject: box, element: element, style: style);
}

/// The look of a box that isn't text, an image or a shape, or null for a box that draws
/// nothing of its own.
CaptureStyle? _boxStyle(Element element, RenderBox box) {
  final widget = element.widget;
  if (widget is ColoredBox) return CaptureStyle(color: argb(widget.color));
  if (box is RenderDecoratedBox) {
    final decoration = box.decoration;
    if (decoration is! BoxDecoration) return null;
    final border = decoration.border;
    final uniformBorder = border is Border && border.isUniform ? border.top : null;
    final gradientColors = decoration.gradient?.colors;
    final color = decoration.color ?? (gradientColors == null || gradientColors.isEmpty ? null : gradientColors.first);
    return CaptureStyle(
      color: color == null ? null : argb(color),
      borderColor: uniformBorder == null || uniformBorder.style == BorderStyle.none ? null : argb(uniformBorder.color),
      borderWidth: uniformBorder == null || uniformBorder.style == BorderStyle.none ? null : uniformBorder.width,
      cornerRadius: decoration.borderRadius?.resolve(TextDirection.ltr).topLeft.x,
      isCircle: decoration.shape == BoxShape.circle,
    );
  }
  if (box is RenderClipRRect) {
    return CaptureStyle(
      clips: box.clipBehavior != Clip.none,
      cornerRadius: box.borderRadius.resolve(TextDirection.ltr).topLeft.x,
    );
  }
  if (box is RenderClipOval) return CaptureStyle(clips: box.clipBehavior != Clip.none, isCircle: true);
  if (box is RenderClipRect) return CaptureStyle(clips: box.clipBehavior != Clip.none);
  if (box is RenderClipPath) return CaptureStyle(clips: box.clipBehavior != Clip.none);
  if (box is RenderViewportBase) return CaptureStyle(clips: box.clipBehavior != Clip.none);
  // Other viewports, such as SingleChildScrollView's, are private types that clip by default.
  if (box is RenderAbstractViewport) return const CaptureStyle(clips: true);
  if (box is RenderOpacity) return CaptureStyle(opacity: box.opacity);
  if (box is RenderAnimatedOpacity) return CaptureStyle(opacity: box.opacity.value);
  return null;
}

/// The corner radius a [shape] gives a box of [size], for the shapes that have one.
double? _shapeCornerRadius(ShapeBorder? shape, Size size, TextDirection? textDirection) {
  if (shape is RoundedRectangleBorder) {
    return shape.borderRadius.resolve(textDirection ?? TextDirection.ltr).topLeft.x;
  }
  if (shape is StadiumBorder) return size.shortestSide / 2;
  return null;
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

/// Flutter's default obscuring character.
const String _passwordMask = '•';
