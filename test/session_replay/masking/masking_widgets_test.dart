/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/capture/render_tree_walker.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_config.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_engine.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_widgets.dart';

import '../capture/capture_test_utils.dart';
import 'masking_test_utils.dart';

const ValueKey<String> boxKey = ValueKey<String>('box');

CaptureNode only(CaptureFrame frame, CaptureKind kind) => flatten(frame.root).singleWhere((node) => node.kind == kind);

Iterable<String> textsOf(CaptureFrame frame) => flatten(frame.root).map((node) => node.text?.text).whereType<String>();

/// Walks with the settings that mask all app text, user input and images, and record touches
/// (the walker's own default), so only a marker can show something.
RenderTreeWalker privacyOnWalker() => RenderTreeWalker();

void main() {
  group('NewRelicMask', () {
    testWidgets('masks what it wraps and nothing outside it', (tester) async {
      await tester.pumpWidget(app(const Column(children: [
        NewRelicMask(child: Text('Secret')),
        Text('Public'),
      ])));

      final frame = unmaskedWalker().capture()!;

      expect(nodeFor(frame, find.text('Secret')).text!.text, '******');
      expect(nodeFor(frame, find.text('Secret')).masked, isTrue);
      expect(nodeFor(frame, find.text('Public')).text!.text, 'Public');
      expect(nodeFor(frame, find.text('Public')).masked, isFalse);
    });

    testWidgets('covers the whole subtree', (tester) async {
      await tester.pumpWidget(app(const NewRelicMask(
        child: Column(children: [Text('One'), Padding(padding: EdgeInsets.all(4), child: Text('Two'))]),
      )));

      final texts = textsOf(unmaskedWalker().capture()!);

      expect(texts.where((text) => text == '***'), hasLength(2));
      expect(texts, isNot(contains('One')));
      expect(texts, isNot(contains('Two')));
    });

    testWidgets('masks touches in custom mode', (tester) async {
      await tester.pumpWidget(app(const Column(children: [
        NewRelicMask(child: Text('Secret')),
        Text('Public'),
      ])));

      final frame = unmaskedWalker().capture()!;

      expect(nodeFor(frame, find.text('Secret')).touchMasked, isTrue);
      expect(nodeFor(frame, find.text('Public')).touchMasked, isFalse);
    });

    testWidgets('masks an icon, keeping its size', (tester) async {
      await tester.pumpWidget(app(const NewRelicMask(child: Icon(Icons.add, size: 30))));

      final icon = only(unmaskedWalker().capture()!, CaptureKind.icon);

      expect(icon.masked, isTrue);
      expect(icon.icon!.codePoint, isNull);
      expect(icon.icon!.size, 30);
    });
  });

  group('NewRelicUnmask', () {
    testWidgets('shows what it wraps even where the settings mask it', (tester) async {
      await tester.pumpWidget(app(const Column(children: [
        NewRelicUnmask(child: Text('Welcome')),
        Text('Other'),
      ])));

      final frame = privacyOnWalker().capture()!;

      expect(nodeFor(frame, find.text('Welcome')).text!.text, 'Welcome');
      expect(nodeFor(frame, find.text('Welcome')).masked, isFalse);
      expect(nodeFor(frame, find.text('Other')).text!.text, '*****');
    });

    testWidgets('stops masking touches the settings record', (tester) async {
      await tester.pumpWidget(app(const Column(children: [
        NewRelicUnmask(child: Text('Welcome')),
        Text('Other'),
      ])));

      final frame = RenderTreeWalker(masking: MaskingEngine(config: config(allUserTouches: true))).capture()!;

      expect(nodeFor(frame, find.text('Welcome')).touchMasked, isFalse);
      expect(nodeFor(frame, find.text('Other')).touchMasked, isTrue);
    });

    testWidgets('has no effect when the mode masks everything', (tester) async {
      await tester.pumpWidget(app(const NewRelicUnmask(child: Text('Welcome'))));

      final walker = RenderTreeWalker(masking: MaskingEngine(config: config(mode: MaskingMode.defaultMode)));

      expect(nodeFor(walker.capture()!, find.text('Welcome')).text!.text, '*******');
    });

    testWidgets('does not show a password field', (tester) async {
      await tester.pumpWidget(app(const NewRelicUnmask(child: TextField(obscureText: true))));

      final field = only(privacyOnWalker().capture()!, CaptureKind.editable);

      expect(field.masked, isTrue);
    });
  });

  group('nesting', () {
    testWidgets('a mask beats an unmask below it', (tester) async {
      await tester.pumpWidget(app(const NewRelicMask(child: NewRelicUnmask(child: Text('Secret')))));

      expect(nodeFor(privacyOnWalker().capture()!, find.text('Secret')).masked, isTrue);
    });

    testWidgets('an unmask above a mask still masks the inner text', (tester) async {
      await tester.pumpWidget(app(const NewRelicUnmask(
        child: Column(children: [NewRelicMask(child: Text('Secret')), Text('Shown')]),
      )));

      final frame = privacyOnWalker().capture()!;

      expect(nodeFor(frame, find.text('Secret')).masked, isTrue);
      expect(nodeFor(frame, find.text('Shown')).masked, isFalse);
    });

    testWidgets('an unmask and a sibling mask each keep their own', (tester) async {
      await tester.pumpWidget(app(const Column(children: [
        NewRelicUnmask(child: Padding(padding: EdgeInsets.all(2), child: Text('Deep'))),
        NewRelicMask(child: Text('Hidden')),
      ])));

      final frame = privacyOnWalker().capture()!;

      expect(nodeFor(frame, find.text('Deep')).text!.text, 'Deep');
      expect(nodeFor(frame, find.text('Hidden')).masked, isTrue);
    });
  });

  group('NewRelicBlock', () {
    Widget blockedBox() => const NewRelicBlock(
          child: SizedBox(key: boxKey, width: 100, height: 50, child: Text('Secret')),
        );

    testWidgets('keeps the box and drops its content and children', (tester) async {
      await tester.pumpWidget(app(Column(children: [blockedBox(), const Text('Public')])));

      final frame = unmaskedWalker().capture()!;
      final box = nodeFor(frame, find.byKey(boxKey));

      expect(box.blocked, isTrue);
      expect(box.masked, isTrue);
      expect(box.rect.size, const Size(100, 50));
      expect(box.children, isEmpty);
      expect(textsOf(frame), isNot(contains('Secret')));
      expect(nodeFor(frame, find.text('Public')).text!.text, 'Public');
    });

    testWidgets('beats an unmask above it', (tester) async {
      await tester.pumpWidget(app(Column(children: [
        NewRelicUnmask(child: blockedBox()),
      ])));

      final box = nodeFor(privacyOnWalker().capture()!, find.byKey(boxKey));

      expect(box.blocked, isTrue);
      expect(box.children, isEmpty);
    });

    testWidgets('beats a mask above it', (tester) async {
      await tester.pumpWidget(app(Column(children: [NewRelicMask(child: blockedBox())])));

      final box = nodeFor(unmaskedWalker().capture()!, find.byKey(boxKey));

      expect(box.blocked, isTrue);
    });

    testWidgets('an unmask inside a block shows nothing', (tester) async {
      await tester.pumpWidget(app(const Column(children: [
        NewRelicBlock(
          child: SizedBox(key: boxKey, width: 100, height: 50, child: NewRelicUnmask(child: Text('Secret'))),
        ),
      ])));

      final frame = privacyOnWalker().capture()!;

      expect(nodeFor(frame, find.byKey(boxKey)).blocked, isTrue);
      expect(textsOf(frame), isNot(contains('Secret')));
    });

    testWidgets('a sliver child blocks each box beneath it', (tester) async {
      await tester.pumpWidget(app(const CustomScrollView(
        slivers: [NewRelicBlock(child: SliverToBoxAdapter(child: Text('Hidden')))],
      )));

      final frame = unmaskedWalker().capture()!;

      expect(textsOf(frame), isNot(contains('Hidden')));
      expect(nodeFor(frame, find.text('Hidden')).blocked, isTrue);
    });
  });

  group('built elsewhere', () {
    Future<void> openDialog(WidgetTester tester, {required Widget Function(Widget) around}) async {
      await tester.pumpWidget(MaterialApp(
        home: Material(
          child: Builder(
            builder: (context) => NewRelicMask(
              child: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => around(const AlertDialog(content: Text('Dialog text'))),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    testWidgets('a dialog does not inherit a mask around the button that opened it', (tester) async {
      await openDialog(tester, around: (dialog) => dialog);

      final frame = unmaskedWalker().capture()!;

      expect(nodeFor(frame, find.text('Open')).masked, isTrue);
      expect(nodeFor(frame, find.text('Dialog text')).masked, isFalse);
    });

    testWidgets('a mask inside the dialog builder masks the dialog', (tester) async {
      await openDialog(tester, around: (dialog) => NewRelicMask(child: dialog));

      expect(nodeFor(unmaskedWalker().capture()!, find.text('Dialog text')).masked, isTrue);
    });
  });

  testWidgets('a marker does not change a node rect', (tester) async {
    await tester.pumpWidget(app(const Column(children: [Text('Hello')])));
    final bare = nodeFor(unmaskedWalker().capture()!, find.text('Hello')).rect;

    for (final marker in <Widget Function(Widget)>[
      (child) => NewRelicMask(child: child),
      (child) => NewRelicUnmask(child: child),
      (child) => NewRelicBlock(child: child),
    ]) {
      await tester.pumpWidget(app(Column(children: [marker(const Text('Hello'))])));
      expect(nodeFor(unmaskedWalker().capture()!, find.text('Hello')).rect, bare);
    }
  });
}
