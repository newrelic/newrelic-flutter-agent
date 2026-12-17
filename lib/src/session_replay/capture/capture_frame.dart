/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// What a captured node shows. Anything the extractors don't recognize is a [box].
enum CaptureKind { box, text, editable, icon, image, shape }

/// How a node looks. Colors are 32-bit ARGB. Null means the node doesn't set it.
@immutable
class CaptureStyle {
  const CaptureStyle({
    this.color,
    this.borderColor,
    this.borderWidth,
    this.cornerRadius,
    this.isCircle = false,
    this.opacity,
    this.clips = false,
    this.elevation,
    this.shadowColor,
  });

  static const CaptureStyle none = CaptureStyle();

  final int? color;
  final int? borderColor;
  final double? borderWidth;
  final double? cornerRadius;
  final bool isCircle;
  final double? opacity;

  /// Whether the node clips what its children paint to its own bounds.
  final bool clips;
  final double? elevation;
  final int? shadowColor;
}

/// A text style as drawn: [fontSize] already includes text scaling.
@immutable
class CaptureTextStyle {
  const CaptureTextStyle({
    this.color,
    required this.fontSize,
    this.fontWeight,
    this.italic = false,
    this.fontFamily,
    this.underline = false,
    this.lineThrough = false,
  });

  final int? color;
  final double fontSize;
  final int? fontWeight;
  final bool italic;
  final String? fontFamily;
  final bool underline;
  final bool lineThrough;
}

@immutable
class CaptureText {
  const CaptureText({required this.text, required this.style, required this.textAlign});

  final String text;
  final CaptureTextStyle style;
  final TextAlign textAlign;
}

/// A text field's content. [text] is what the field draws; for a password field it's only
/// mask characters, one per character drawn.
@immutable
class CaptureEditable {
  const CaptureEditable({
    required this.text,
    required this.obscureText,
    required this.style,
    required this.textAlign,
  });

  final String text;
  final bool obscureText;
  final CaptureTextStyle style;
  final TextAlign textAlign;
}

@immutable
class CaptureIcon {
  const CaptureIcon({required this.codePoint, this.fontFamily, this.color, required this.size});

  /// Null when the icon is masked.
  final int? codePoint;
  final String? fontFamily;
  final int? color;
  final double size;
}

/// An image node. [image] is a reference only; nothing reads its pixels here. It's null when
/// the image is masked.
@immutable
class CaptureImage {
  const CaptureImage({
    this.image,
    this.pixelWidth,
    this.pixelHeight,
    this.fit,
    this.color,
    this.colorBlendMode,
  });

  final ui.Image? image;
  final int? pixelWidth;
  final int? pixelHeight;
  final BoxFit? fit;
  final int? color;
  final BlendMode? colorBlendMode;
}

/// One render box on screen. [renderObject] and [element] are references for later stages
/// (node ids, masking); a node isn't kept past the frame it belongs to. They still reach what
/// masking hid, so a node's content is read only from its own fields.
class CaptureNode {
  CaptureNode({
    required this.kind,
    required this.rect,
    this.style = CaptureStyle.none,
    List<CaptureNode>? children,
    required this.renderObject,
    required this.element,
    this.text,
    this.editable,
    this.icon,
    this.image,
    this.masked = false,
    this.blocked = false,
    this.touchMasked = false,
  }) : children = children ?? <CaptureNode>[];

  final CaptureKind kind;

  /// Global, axis-aligned, in logical pixels.
  final Rect rect;
  final CaptureStyle style;

  /// In paint order.
  final List<CaptureNode> children;
  final RenderObject renderObject;
  final Element element;
  final CaptureText? text;
  final CaptureEditable? editable;
  final CaptureIcon? icon;
  final CaptureImage? image;

  /// Whether the node's content is hidden: masked text holds one `*` per character, and a
  /// masked image or icon has no image or code point.
  final bool masked;

  /// Whether the node is drawn as a plain box: it has no content and no children.
  final bool blocked;

  /// Whether touches on the node are dropped.
  final bool touchMasked;
}

/// What was on screen at [timestampMs] (milliseconds since the epoch).
class CaptureFrame {
  CaptureFrame({required this.timestampMs, required this.viewportSize, required this.root});

  final int timestampMs;

  /// In logical pixels.
  final Size viewportSize;

  /// The view, sized to [viewportSize].
  final CaptureNode root;
}
