/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/capture/extractors.dart';

import 'capture_test_utils.dart';

Widget ltr(Widget child) => Directionality(textDirection: TextDirection.ltr, child: child);

CaptureNode only(CaptureFrame frame, CaptureKind kind) =>
    flatten(frame.root).singleWhere((node) => node.kind == kind);

/// The text field's node as extracted, before masking replaces a password field's content.
CaptureNode extractedEditable() {
  CaptureNode? editable;
  unmaskedWalker(extractor: (element, box, rect, icon) {
    final node = extractNode(element, box, rect, icon);
    if (node.kind == CaptureKind.editable) editable = node;
    return node;
  }).capture();
  return editable!;
}

void main() {
  testWidgets('Text gives a text node with its style', (tester) async {
    await tester.pumpWidget(ltr(const Text(
      'Hello',
      textAlign: TextAlign.center,
      style: TextStyle(
        color: Color(0xFF112233),
        fontSize: 20,
        fontWeight: FontWeight.w700,
        fontStyle: FontStyle.italic,
        fontFamily: 'Roboto',
        decoration: TextDecoration.underline,
      ),
    )));

    final node = nodeFor(unmaskedWalker().capture()!, find.text('Hello'));

    expect(node.kind, CaptureKind.text);
    expect(node.text!.text, 'Hello');
    expect(node.text!.style.color, 0xFF112233);
    expect(node.text!.style.fontSize, 20);
    expect(node.text!.style.fontWeight, 700);
    expect(node.text!.style.italic, isTrue);
    expect(node.text!.style.fontFamily, 'Roboto');
    expect(node.text!.style.underline, isTrue);
    expect(node.text!.style.lineThrough, isFalse);
    expect(node.text!.textAlign, TextAlign.center);
  });

  testWidgets('text scaling scales the font size', (tester) async {
    await tester.pumpWidget(ltr(const MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(2)),
      child: Text('big', style: TextStyle(fontSize: 10)),
    )));

    final node = nodeFor(unmaskedWalker().capture()!, find.text('big'));

    expect(node.text!.style.fontSize, 20);
  });

  testWidgets('a RichText with an unstyled root takes its first styled child', (tester) async {
    await tester.pumpWidget(ltr(RichText(
      text: const TextSpan(children: [
        TextSpan(text: 'a', style: TextStyle(color: Color(0xFF00FF00))),
        TextSpan(text: 'b', style: TextStyle(color: Color(0xFF0000FF))),
      ]),
    )));

    final node = only(unmaskedWalker().capture()!, CaptureKind.text);

    expect(node.text!.text, 'ab');
    expect(node.text!.style.color, 0xFF00FF00);
  });

  testWidgets('a WidgetSpan leaves no placeholder', (tester) async {
    const inline = Key('inline');
    await tester.pumpWidget(ltr(const Text.rich(TextSpan(children: [
      TextSpan(text: 'a'),
      WidgetSpan(child: SizedBox(key: inline, width: 5, height: 5)),
      TextSpan(text: 'b'),
    ]))));

    final frame = unmaskedWalker().capture()!;

    expect(only(frame, CaptureKind.text).text!.text, 'ab');
    expect(nodeFor(frame, find.byKey(inline)).rect.size, const Size(5, 5));
  });

  testWidgets('a TextField gives an editable node', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Material(child: TextField(controller: TextEditingController(text: 'typed'))),
    ));

    final node = only(unmaskedWalker().capture()!, CaptureKind.editable);

    expect(node.editable!.text, 'typed');
    expect(node.editable!.obscureText, isFalse);
  });

  testWidgets('a password field holds what it draws, never the password', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Material(child: TextField(obscureText: true, controller: TextEditingController(text: 'secret'))),
    ));

    final node = extractedEditable();

    expect(node.editable!.obscureText, isTrue);
    expect(node.editable!.text, '••••••');
  });

  testWidgets('a password field never holds a typed character', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Material(child: TextField(obscureText: true))));
    await tester.showKeyboard(find.byType(TextField));
    // typed one character at a time, so the field briefly shows the latest one in the clear
    for (var length = 1; length <= 6; length++) {
      tester.testTextInput.updateEditingValue(TextEditingValue(
        text: 'secret'.substring(0, length),
        selection: TextSelection.collapsed(offset: length),
      ));
      await tester.pump();
    }

    final node = extractedEditable();

    expect(node.editable!.text, '••••••');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('an Icon gives an icon node', (tester) async {
    await tester.pumpWidget(ltr(const Icon(Icons.add, size: 30, color: Color(0xFFFF0000))));

    final node = nodeFor(unmaskedWalker().capture()!, find.byType(RichText));

    expect(node.kind, CaptureKind.icon);
    expect(node.icon!.codePoint, Icons.add.codePoint);
    expect(node.icon!.fontFamily, 'MaterialIcons');
    expect(node.icon!.size, 30);
    expect(node.icon!.color, 0xFFFF0000);
    expect(node.text, isNull);
  });

  testWidgets('an extractor that throws gives a plain box', (tester) async {
    const failing = Key('failing');
    await tester.pumpWidget(ltr(const Column(children: [
      SizedBox(key: failing, width: 30, height: 20),
      Text('still here'),
    ])));
    final failingBox = tester.renderObject(find.byKey(failing));

    final frame = unmaskedWalker(extractor: (element, box, rect, icon) {
      if (identical(box, failingBox)) throw StateError('extractor failed');
      return extractNode(element, box, rect, icon);
    }).capture()!;
    final node = nodeFor(frame, find.byKey(failing));

    expect(node.kind, CaptureKind.box);
    expect(identical(node.style, CaptureStyle.none), isTrue);
    expect(node.rect.size, const Size(30, 20));
    expect(nodeFor(frame, find.text('still here')).kind, CaptureKind.text);
  });
}
