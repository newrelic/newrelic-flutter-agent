/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/painting.dart';

import '../capture/capture_frame.dart';

/// [value] with at most two decimals and no trailing zeros: `1`, `0.5`, `12.35`.
String formatNumber(double value) {
  final text = value.toStringAsFixed(2);
  // NaN and Infinity have no decimal point, and integers keep their zeros: "100" stays "100".
  final point = text.indexOf('.');
  if (point < 0) return text;
  var end = text.length;
  while (end > point && text.codeUnitAt(end - 1) == _zero) {
    end--;
  }
  if (end == point + 1) end = point;
  return text.substring(0, end);
}

const int _zero = 0x30;

/// [argb] as `#rrggbb`, or `rgba(...)` when it isn't opaque.
String cssColor(int argb) {
  final alpha = (argb >> 24) & 0xff;
  final red = (argb >> 16) & 0xff;
  final green = (argb >> 8) & 0xff;
  final blue = argb & 0xff;
  if (alpha == 0xff) {
    String hex(int v) => v.toRadixString(16).padLeft(2, '0');
    return '#${hex(red)}${hex(green)}${hex(blue)}';
  }
  return 'rgba($red, $green, $blue, ${formatNumber(alpha / 255)})';
}

/// [style] as declarations: `left: 0px; top: 0px;`.
String cssText(Map<String, String> style) => style.entries.map((e) => '${e.key}: ${e.value};').join(' ');

String _px(double value) => '${value.round()}px';

/// The CSS of [node]: global geometry plus whatever it draws, as ordered property/value pairs.
/// Clipping is written as `overflow: hidden`. It's best effort, because `position: fixed`
/// children (as the native agents emit them) aren't clipped by a parent's overflow.
Map<String, String> cssStyleOf(CaptureNode node) {
  final rect = node.rect;
  final css = <String, String>{
    'position': 'fixed',
    'left': _px(rect.left),
    'top': _px(rect.top),
    'width': _px(rect.width),
    'height': _px(rect.height),
  };
  final style = node.style;
  final color = style.color;
  if (color != null) css['background-color'] = cssColor(color);
  final borderColor = style.borderColor;
  final borderWidth = style.borderWidth ?? 0;
  if (borderColor != null && borderWidth > 0) {
    css['border'] = '${formatNumber(borderWidth)}px solid ${cssColor(borderColor)}';
    css['box-sizing'] = 'border-box';
  }
  final radius = style.cornerRadius ?? 0;
  if (style.isCircle) {
    css['border-radius'] = '50%';
  } else if (radius > 0) {
    css['border-radius'] = '${formatNumber(radius)}px';
  }
  final opacity = style.opacity;
  if (opacity != null && opacity < 1) css['opacity'] = formatNumber(opacity);
  if (style.clips) css['overflow'] = 'hidden';
  final elevation = style.elevation ?? 0;
  if (elevation > 0) {
    final shadow = cssColor(style.shadowColor ?? 0xFF000000);
    css['box-shadow'] = '0px ${formatNumber(elevation)}px ${formatNumber(elevation * 2)}px $shadow';
  }
  final text = node.text;
  if (text != null) _writeText(css, text.style, text.textAlign);
  final editable = node.editable;
  if (editable != null) _writeText(css, editable.style, editable.textAlign);
  final icon = node.icon;
  if (icon != null) {
    final family = icon.fontFamily;
    if (family != null) css['font-family'] = '"$family"';
    css['font-size'] = '${formatNumber(icon.size)}px';
    final iconColor = icon.color;
    if (iconColor != null) css['color'] = cssColor(iconColor);
  }
  return css;
}

void _writeText(Map<String, String> css, CaptureTextStyle style, TextAlign align) {
  css['white-space'] = 'pre-wrap';
  css['font-size'] = '${formatNumber(style.fontSize)}px';
  final color = style.color;
  if (color != null) css['color'] = cssColor(color);
  final weight = style.fontWeight;
  if (weight != null) css['font-weight'] = '$weight';
  if (style.italic) css['font-style'] = 'italic';
  final family = style.fontFamily;
  if (family != null) css['font-family'] = '"$family"';
  final decoration = <String>[if (style.underline) 'underline', if (style.lineThrough) 'line-through'];
  if (decoration.isNotEmpty) css['text-decoration'] = decoration.join(' ');
  css['text-align'] = _cssAlign(align);
}

String _cssAlign(TextAlign align) {
  switch (align) {
    case TextAlign.right:
    case TextAlign.end:
      return 'right';
    case TextAlign.center:
      return 'center';
    case TextAlign.justify:
      return 'justify';
    case TextAlign.left:
    case TextAlign.start:
      return 'left';
  }
}
