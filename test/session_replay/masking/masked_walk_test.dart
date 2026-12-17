/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/capture/render_tree_walker.dart';
import 'package:newrelic_mobile/src/session_replay/masking/mask_signals.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_engine.dart';

import '../capture/capture_test_utils.dart';
import 'masking_test_utils.dart';

CaptureNode only(CaptureFrame frame, CaptureKind kind) =>
    flatten(frame.root).singleWhere((node) => node.kind == kind);

Future<ui.Image> testImage(WidgetTester tester) async {
  final image = (await tester.runAsync(() => createTestImage(width: 4, height: 2)))!;
  addTearDown(image.dispose);
  return image;
}

RenderTreeWalker walkerWith(Map<Key, MaskSignals> signals) => RenderTreeWalker(masking: engineWith(allShown, signals));

/// Throws reading the signals of the widget keyed [key].
class ThrowingSignals implements MaskSignalSource {
  ThrowingSignals(this.key);

  final Key key;

  @override
  MaskSignals signalsOf(Element element) {
    if (element.widget.key == key) throw StateError('signals');
    return MaskSignals.none;
  }
}

/// Throws deciding the text node that shows [text].
class ThrowingDecisions extends MaskingEngine {
  ThrowingDecisions(this.text) : super(config: allShown);

  final String text;

  @override
  MaskDecision decide(MaskContext context, CaptureNode node) {
    if (node.text?.text == text) throw StateError('decide');
    return super.decide(context, node);
  }
}

void main() {
  testWidgets('the default walker masks everything private', (tester) async {
    final image = await testImage(tester);
    await tester.pumpWidget(app(Column(children: [
      const Text('Hello'),
      RawImage(image: image, fit: BoxFit.cover, width: 40, height: 20),
      const Icon(Icons.add, size: 30, color: Color(0xFFFF0000)),
    ])));

    final frame = RenderTreeWalker().capture()!;
    final text = nodeFor(frame, find.text('Hello'));
    final imageNode = only(frame, CaptureKind.image);
    final icon = only(frame, CaptureKind.icon);

    expect(text.text!.text, '*****');
    expect(text.masked, isTrue);
    expect(imageNode.masked, isTrue);
    expect(imageNode.image!.image, isNull);
    expect(imageNode.image!.pixelWidth, 4);
    expect(imageNode.image!.pixelHeight, 2);
    expect(imageNode.image!.fit, BoxFit.cover);
    expect(icon.masked, isTrue);
    expect(icon.icon!.codePoint, isNull);
    expect(icon.icon!.size, 30);
    expect(icon.icon!.color, 0xFFFF0000);
  });

  testWidgets('an all-shown engine leaves content', (tester) async {
    final image = await testImage(tester);
    await tester.pumpWidget(app(Column(children: [
      const Text('Hello'),
      RawImage(image: image, width: 40, height: 20),
      const Icon(Icons.add),
    ])));

    final frame = unmaskedWalker().capture()!;
    final text = nodeFor(frame, find.text('Hello'));
    final imageNode = only(frame, CaptureKind.image);
    final icon = only(frame, CaptureKind.icon);

    expect(text.text!.text, 'Hello');
    expect(text.masked, isFalse);
    expect(imageNode.image!.image!.isCloneOf(image), isTrue);
    expect(imageNode.masked, isFalse);
    expect(icon.icon!.codePoint, Icons.add.codePoint);
  });

  testWidgets('masked text keeps its style and rect', (tester) async {
    await tester.pumpWidget(app(const Text(
      'Hello',
      textAlign: TextAlign.center,
      style: TextStyle(color: Color(0xFF112233), fontSize: 20),
    )));

    final masked = nodeFor(RenderTreeWalker().capture()!, find.text('Hello'));
    final shown = nodeFor(unmaskedWalker().capture()!, find.text('Hello'));

    expect(masked.rect, shown.rect);
    expect(masked.text!.style.color, 0xFF112233);
    expect(masked.text!.style.fontSize, shown.text!.style.fontSize);
    expect(masked.text!.textAlign, TextAlign.center);
  });

  testWidgets('review focus 3: one star per code point', (tester) async {
    await tester.pumpWidget(app(const Text('a👍🏽b')));

    expect(nodeFor(RenderTreeWalker().capture()!, find.text('a👍🏽b')).text!.text, '****');
  });

  testWidgets('a blocked widget is a childless node', (tester) async {
    await tester.pumpWidget(app(Container(key: outer, color: const Color(0xFF00FF00), child: const Text('secret'))));

    final frame = walkerWith({outer: const MaskSignals(block: true)}).capture()!;
    final blocked = flatten(frame.root).where((node) => node.blocked).toList();
    final secret = tester.renderObject(find.text('secret'));

    expect(blocked, hasLength(1));
    expect(blocked.single.children, isEmpty);
    expect(blocked.single.masked, isTrue);
    expect(blocked.single.touchMasked, isTrue);
    expect(flatten(frame.root).any((node) => identical(node.renderObject, secret)), isFalse);
  });

  testWidgets('a blocked text node has no content', (tester) async {
    await tester.pumpWidget(app(KeyedSubtree(key: outer, child: const Text('secret'))));

    final node = nodeFor(walkerWith({outer: const MaskSignals(block: true)}).capture()!, find.text('secret'));

    expect(node.blocked, isTrue);
    expect(node.text, isNull);
  });

  testWidgets('review focus 1: a signal on a widget without a render box', (tester) async {
    await tester.pumpWidget(app(Builder(key: outer, builder: (_) => const Text('Hello'))));

    final node = nodeFor(walkerWith({outer: const MaskSignals(mask: true)}).capture()!, find.text('Hello'));

    expect(node.masked, isTrue);
    expect(node.text!.text, '*****');
  });

  testWidgets('review focus 2: overlay portal content inherits the mask', (tester) async {
    final controller = OverlayPortalController();
    await tester.pumpWidget(app(KeyedSubtree(
      key: outer,
      child: OverlayPortal(
        controller: controller,
        overlayChildBuilder: (_) => const Positioned(left: 0, top: 0, child: Text('portal')),
        child: const Text('anchor'),
      ),
    )));
    controller.show();
    await tester.pump();

    final frame = walkerWith({outer: const MaskSignals(mask: true)}).capture()!;

    expect(nodeFor(frame, find.text('portal')).masked, isTrue);
    expect(nodeFor(frame, find.text('portal')).text!.text, '******');
  });

  testWidgets('a signal source that throws masks the subtree', (tester) async {
    await tester.pumpWidget(app(Column(children: const [
      KeyedSubtree(key: outer, child: Text('inside')),
      Text('beside'),
    ])));

    final frame = RenderTreeWalker(masking: MaskingEngine(config: allShown, signals: ThrowingSignals(outer))).capture()!;
    final inside = nodeFor(frame, find.text('inside'));
    final beside = nodeFor(frame, find.text('beside'));

    expect(inside.masked, isTrue);
    expect(inside.touchMasked, isTrue);
    expect(inside.text!.text, '******');
    expect(beside.masked, isFalse);
    expect(beside.touchMasked, isFalse);
  });

  testWidgets('a decision that throws masks the node', (tester) async {
    await tester.pumpWidget(app(Column(children: const [Text('boom'), Text('fine')])));

    final frame = RenderTreeWalker(masking: ThrowingDecisions('boom')).capture()!;
    final boom = nodeFor(frame, find.text('boom'));
    final fine = nodeFor(frame, find.text('fine'));

    expect(boom.masked, isTrue);
    expect(boom.touchMasked, isTrue);
    expect(boom.text!.text, '****');
    expect(fine.masked, isFalse);
    expect(fine.text!.text, 'fine');
  });

  testWidgets('a password field is masked with stars', (tester) async {
    await tester.pumpWidget(app(TextField(obscureText: true, controller: TextEditingController(text: 'secret'))));

    final node = only(unmaskedWalker().capture()!, CaptureKind.editable);

    expect(node.editable!.text, '******');
    expect(node.masked, isTrue);
  });

  testWidgets('the root node takes the touch decision', (tester) async {
    await tester.pumpWidget(app(const Text('Hello')));

    final frame = RenderTreeWalker(masking: engineWith(config(allUserTouches: true))).capture()!;

    expect(frame.root.touchMasked, isTrue);
    expect(frame.root.masked, isFalse);
  });
}
