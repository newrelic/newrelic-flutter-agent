/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/css_style.dart';

import 'rrweb_test_utils.dart';

void main() {
  test('positions every node with whole-pixel global geometry', () {
    final style = cssStyleOf(fakeNode(rect: const Rect.fromLTWH(10.4, 20.5, 100.2, 50.5)));
    expect(style, {'position': 'fixed', 'left': '10px', 'top': '21px', 'width': '100px', 'height': '51px'});
  });

  test('formats numbers with at most two decimals and no trailing zeros', () {
    expect(formatNumber(1), '1');
    expect(formatNumber(0), '0');
    expect(formatNumber(0.5), '0.5');
    expect(formatNumber(12.346), '12.35');
  });

  test('formatNumber keeps the zeros of whole numbers and trims only fractional ones', () {
    expect(formatNumber(10), '10');
    expect(formatNumber(100), '100');
    expect(formatNumber(0.1), '0.1');
    expect(formatNumber(0.05), '0.05');
    expect(formatNumber(-1.5), '-1.5');
    expect(formatNumber(-0.001), '-0');
    expect(formatNumber(double.nan), 'NaN');
    expect(formatNumber(double.infinity), 'Infinity');
  });

  test('writes opaque colors as hex and translucent ones as rgba', () {
    expect(cssColor(0xFF112233), '#112233');
    expect(cssColor(0x80FF0000), 'rgba(255, 0, 0, 0.5)');
  });

  test('cssText joins properties in order', () {
    expect(cssText({'a': '1', 'b': '2'}), 'a: 1; b: 2;');
  });

  test('writes color, border, radius, clip and shadow', () {
    final style = cssStyleOf(fakeNode(
      style: const CaptureStyle(
        color: 0xFFFF0000,
        borderColor: 0xFF000000,
        borderWidth: 2,
        cornerRadius: 8,
        clips: true,
        elevation: 4,
        shadowColor: 0xFF000000,
      ),
    ));
    expect(style['background-color'], '#ff0000');
    expect(style['border'], '2px solid #000000');
    expect(style['box-sizing'], 'border-box');
    expect(style['border-radius'], '8px');
    expect(style['overflow'], 'hidden');
    expect(style['box-shadow'], '0px 4px 8px #000000');
  });

  test('a circle gets a 50% radius', () {
    expect(cssStyleOf(fakeNode(style: const CaptureStyle(isCircle: true, cornerRadius: 8)))['border-radius'], '50%');
  });

  test('keeps a fully transparent node with opacity 0 and omits opacity 1', () {
    expect(cssStyleOf(fakeNode(style: const CaptureStyle(opacity: 0)))['opacity'], '0');
    expect(cssStyleOf(fakeNode(style: const CaptureStyle(opacity: 0.5)))['opacity'], '0.5');
    expect(cssStyleOf(fakeNode(style: const CaptureStyle(opacity: 1))).containsKey('opacity'), isFalse);
  });

  test('writes the full text style', () {
    final style = cssStyleOf(fakeNode(
      kind: CaptureKind.text,
      text: const CaptureText(
        text: 'Hi',
        textAlign: TextAlign.center,
        style: CaptureTextStyle(
          color: 0xFF0000FF,
          fontSize: 16,
          fontWeight: 700,
          italic: true,
          fontFamily: 'Roboto',
          underline: true,
          lineThrough: true,
        ),
      ),
    ));
    expect(style['white-space'], 'pre-wrap');
    expect(style['font-size'], '16px');
    expect(style['color'], '#0000ff');
    expect(style['font-weight'], '700');
    expect(style['font-style'], 'italic');
    expect(style['font-family'], '"Roboto"');
    expect(style['text-decoration'], 'underline line-through');
    expect(style['text-align'], 'center');
  });

  test('maps start and end alignment to left and right', () {
    String align(TextAlign a) => cssStyleOf(fakeNode(
          kind: CaptureKind.text,
          text: CaptureText(text: 'x', textAlign: a, style: const CaptureTextStyle(fontSize: 14)),
        ))['text-align']!;
    expect(align(TextAlign.start), 'left');
    expect(align(TextAlign.end), 'right');
    expect(align(TextAlign.justify), 'justify');
  });

  test('an icon from a package font keeps the package family, quoted', () {
    final style = cssStyleOf(fakeNode(
      kind: CaptureKind.icon,
      icon: const CaptureIcon(
        codePoint: 0xe318,
        fontFamily: 'packages/cupertino_icons/CupertinoIcons',
        color: 0xFF000000,
        size: 24,
      ),
    ));
    expect(style['font-family'], '"packages/cupertino_icons/CupertinoIcons"');
    expect(style['font-size'], '24px');
    expect(style['color'], '#000000');
  });

  test('an image is a plain positioned box', () {
    expect(cssStyleOf(fakeNode(kind: CaptureKind.image)).keys, ['position', 'left', 'top', 'width', 'height']);
  });
}
