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
import 'package:newrelic_mobile/src/session_replay/masking/masking_config.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_engine.dart';

import '../capture/capture_test_utils.dart';
import 'masking_test_utils.dart';

const MaskSignals mask = MaskSignals(mask: true);
const MaskSignals unmask = MaskSignals(unmask: true);
const MaskSignals block = MaskSignals(block: true);

const ValueKey<String> swatch = ValueKey<String>('swatch');

MaskSignals overrides(MaskOverrides overrides, {bool unmask = false}) => MaskSignals(unmask: unmask, overrides: overrides);

CaptureNode only(CaptureKind kind) =>
    flatten(RenderTreeWalker().capture()!.root).singleWhere((node) => node.kind == kind);

CaptureNode textNode(String text) => nodeFor(RenderTreeWalker().capture()!, find.text(text));

Future<ui.Image> testImage(WidgetTester tester) async {
  final image = (await tester.runAsync(() => createTestImage(width: 4, height: 2)))!;
  addTearDown(image.dispose);
  return image;
}

void main() {
  testWidgets('a block blocks in both modes', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));

    for (final mode in MaskingMode.values) {
      final decision = decideNode(engineWith(config(mode: mode), {outer: block}), textNode('Hello'));

      expect(decision.blocked, isTrue, reason: '$mode');
      expect(decision.masked, isTrue, reason: '$mode');
      expect(decision.touchMasked, isTrue, reason: '$mode');
    }
  });

  testWidgets('a password field is masked under any unmask', (tester) async {
    await tester.pumpWidget(app(nested(TextField(obscureText: true, controller: TextEditingController(text: 'secret')))));
    final signals = {outer: overrides(const MaskOverrides(maskUserInputText: false), unmask: true)};

    expect(decideNode(engineWith(allShown, signals), only(CaptureKind.editable)).masked, isTrue);
  });

  testWidgets('default mode masks every kind with a flag', (tester) async {
    final image = await testImage(tester);
    await tester.pumpWidget(app(nested(Column(children: [
      const Text('label'),
      TextField(controller: TextEditingController(text: 'typed')),
      RawImage(image: image, width: 40, height: 20),
      const Icon(Icons.add),
      const ColoredBox(key: swatch, color: Color(0xFF00FF00), child: SizedBox(width: 10, height: 10)),
    ]))));
    final engine = engineWith(config(mode: MaskingMode.defaultMode), {outer: unmask});

    expect(decideNode(engine, textNode('label')).masked, isTrue);
    expect(decideNode(engine, only(CaptureKind.editable)).masked, isTrue);
    expect(decideNode(engine, only(CaptureKind.image)).masked, isTrue);
    expect(decideNode(engine, only(CaptureKind.icon)).masked, isTrue);
    expect(decideNode(engine, nodeFor(RenderTreeWalker().capture()!, find.byKey(swatch))).masked, isFalse);
  });

  testWidgets('default mode ignores a per-widget false', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));
    final signals = {inner: overrides(const MaskOverrides(maskApplicationText: false))};

    expect(decideNode(engineWith(config(mode: MaskingMode.defaultMode), signals), textNode('Hello')).masked, isTrue);
  });

  testWidgets('a masked parent beats a child unmask', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));

    expect(decideNode(engineWith(allShown, {outer: mask, inner: unmask}), textNode('Hello')).masked, isTrue);
  });

  testWidgets('a per-widget true beats an unmask rule', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));
    final signals = {inner: overrides(const MaskOverrides(maskApplicationText: true), unmask: true)};

    expect(decideNode(engineWith(allShown, signals), textNode('Hello')).masked, isTrue);
  });

  testWidgets('an unmask rule beats the config flag', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));

    expect(decideNode(engineWith(MaskingConfig.privacyOn, {inner: unmask}), textNode('Hello')).masked, isFalse);
  });

  testWidgets('a per-widget false beats the config flag', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));
    final signals = {inner: overrides(const MaskOverrides(maskApplicationText: false))};

    expect(decideNode(engineWith(MaskingConfig.privacyOn, signals), textNode('Hello')).masked, isFalse);
  });

  testWidgets('the config flag decides last', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));

    expect(decideNode(engineWith(MaskingConfig.privacyOn), textNode('Hello')).masked, isTrue);
    expect(decideNode(engineWith(allShown), textNode('Hello')).masked, isFalse);
  });

  testWidgets('a true override cannot be turned off below it', (tester) async {
    final image = await testImage(tester);
    await tester.pumpWidget(ltr(nested(RawImage(image: image, width: 40, height: 20))));
    final signals = {
      outer: overrides(const MaskOverrides(maskAllImages: true)),
      inner: overrides(const MaskOverrides(maskAllImages: false)),
    };

    expect(decideNode(engineWith(allShown, signals), only(CaptureKind.image)).masked, isTrue);
  });

  testWidgets('an unmasked parent does not unmask a per-widget true child', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));
    final signals = {outer: unmask, inner: overrides(const MaskOverrides(maskApplicationText: true))};

    expect(decideNode(engineWith(allShown, signals), textNode('Hello')).masked, isTrue);
  });

  testWidgets('review focus 4: masked parent, unmasked child, false grandchild', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));
    final signals = {
      outer: mask,
      middle: unmask,
      inner: overrides(const MaskOverrides(maskApplicationText: false)),
    };

    expect(decideNode(engineWith(allShown, signals), textNode('Hello')).masked, isTrue);
  });

  testWidgets('icons follow maskAllImages', (tester) async {
    await tester.pumpWidget(ltr(nested(const Icon(Icons.add))));

    expect(decideNode(engineWith(config(allImages: true)), only(CaptureKind.icon)).masked, isTrue);
    expect(decideNode(engineWith(config(applicationText: true)), only(CaptureKind.icon)).masked, isFalse);
  });

  testWidgets('boxes and shapes are never masked', (tester) async {
    await tester.pumpWidget(ltr(nested(const Column(children: [
      ColoredBox(key: swatch, color: Color(0xFF00FF00), child: SizedBox(width: 10, height: 10)),
      PhysicalModel(color: Color(0xFF0000FF), child: SizedBox(width: 10, height: 10)),
    ]))));
    final engine = engineWith(MaskingConfig.privacyOn);
    final box = nodeFor(RenderTreeWalker().capture()!, find.byKey(swatch));
    final shape = only(CaptureKind.shape);

    expect(box.kind, CaptureKind.box);
    expect(decideNode(engine, box).masked, isFalse);
    expect(decideNode(engine, shape).masked, isFalse);
  });

  testWidgets('touches: block, override, rules, config', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));
    bool touchMasked(MaskingConfig config, Map<Key, MaskSignals> signals) =>
        decideNode(engineWith(config, signals), textNode('Hello')).touchMasked;
    final recordsOverride = overrides(const MaskOverrides(maskAllUserTouches: false));

    expect(touchMasked(allShown, {outer: block}), isTrue);
    expect(touchMasked(allShown, {outer: mask, inner: recordsOverride}), isFalse);
    expect(touchMasked(allShown, {outer: mask}), isTrue);
    expect(touchMasked(config(allUserTouches: true), {outer: unmask}), isFalse);
    expect(touchMasked(config(allUserTouches: true), {}), isTrue);
    expect(touchMasked(allShown, {}), isFalse);
  });

  testWidgets('rule state does not decide touches in default mode', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));
    final engine = engineWith(config(mode: MaskingMode.defaultMode), {outer: mask});

    expect(decideNode(engine, textNode('Hello')).touchMasked, isFalse);
  });

  testWidgets('review focus 5: default mode honors a touch override', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));
    final signals = {outer: overrides(const MaskOverrides(maskAllUserTouches: true))};

    expect(decideNode(engineWith(config(mode: MaskingMode.defaultMode), signals), textNode('Hello')).touchMasked, isTrue);
  });

  testWidgets('a failed enter masks content and touches', (tester) async {
    await tester.pumpWidget(ltr(const Text('Hello')));
    final engine = engineWith(allShown);

    final decision = engine.decide(engine.failedEnter(MaskContext.root), textNode('Hello'));

    expect(decision.masked, isTrue);
    expect(decision.touchMasked, isTrue);
    expect(decision.blocked, isFalse);
  });

  testWidgets('key lists work in custom mode, not in default', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));
    final listed = {outer: MaskSignals.fromKeys(['name'], const MaskingRules(unmaskKeys: {'name'}))};

    expect(decideNode(engineWith(MaskingConfig.privacyOn, listed), textNode('Hello')).masked, isFalse);
    expect(
      decideNode(engineWith(config(mode: MaskingMode.defaultMode, applicationText: true), listed), textNode('Hello')).masked,
      isTrue,
    );
  });

  testWidgets('built-in keys work in custom mode, not in default', (tester) async {
    await tester.pumpWidget(ltr(nested(const Text('Hello'))));
    final unmaskKey = {outer: MaskSignals.fromKeys(['nr-unmask'], MaskingRules.none)};
    final blockKey = {outer: MaskSignals.fromKeys(['nr-block'], MaskingRules.none)};
    const defaultMode = MaskingConfig(
      mode: MaskingMode.defaultMode,
      maskApplicationText: true,
      maskUserInputText: true,
      maskAllImages: true,
      maskAllUserTouches: false,
    );

    expect(decideNode(engineWith(MaskingConfig.privacyOn, unmaskKey), textNode('Hello')).masked, isFalse);
    expect(decideNode(engineWith(defaultMode, unmaskKey), textNode('Hello')).masked, isTrue);
    expect(decideNode(engineWith(MaskingConfig.privacyOn, blockKey), textNode('Hello')).blocked, isTrue);
    expect(decideNode(engineWith(defaultMode, blockKey), textNode('Hello')).blocked, isTrue);
  });
}

Widget ltr(Widget child) => Directionality(textDirection: TextDirection.ltr, child: child);
