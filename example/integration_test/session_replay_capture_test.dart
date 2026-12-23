/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

// Session replay capture on an obfuscated build, where class names are scrambled.
// Run with tool/run_obfuscated_integration_test.sh <device-id>.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:newrelic_mobile/newrelic_session_replay_masking.dart';
// ignore: implementation_imports
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
// ignore: implementation_imports
import 'package:newrelic_mobile/src/session_replay/capture/render_tree_walker.dart';
// ignore: implementation_imports
import 'package:newrelic_mobile/src/session_replay/masking/masking_config.dart';
// ignore: implementation_imports
import 'package:newrelic_mobile/src/session_replay/masking/masking_engine.dart';

const bool expectObfuscated = bool.fromEnvironment('NR_EXPECT_OBFUSCATED');

List<CaptureNode> flatten(CaptureNode root) => [root, for (final child in root.children) ...flatten(child)];

MaskingConfig textFlags({required bool applicationText, required bool userInputText}) => MaskingConfig(
      mode: MaskingMode.custom,
      maskApplicationText: applicationText,
      maskUserInputText: userInputText,
      maskAllImages: false,
      maskAllUserTouches: false,
    );

CaptureNode textNode(CaptureFrame frame, String text) {
  final renderObject = find.text(text).evaluate().single.renderObject;
  return flatten(frame.root).singleWhere((node) => identical(node.renderObject, renderObject));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the build is obfuscated', (tester) async {
    if (!expectObfuscated) return;
    expect('$RenderParagraph', isNot('RenderParagraph'));
  });

  testWidgets('a route under an opaque route is not captured', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Text('Route A text')));
    tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(
      builder: (_) => const Text('Route B text'),
    ));
    await tester.pumpAndSettle();

    final walker = RenderTreeWalker(
      masking: MaskingEngine(config: textFlags(applicationText: false, userInputText: false)),
    );
    final texts = flatten(walker.capture()!.root).map((node) => node.text?.text).whereType<String>();

    expect(texts, contains('Route B text'));
    expect(texts, isNot(contains('Route A text')));
  });

  testWidgets('masking finds input controls and masks by default', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Material(child: Column(children: [Text('label'), TextField(decoration: InputDecoration(hintText: 'hint'))])),
    ));

    final byDefault = RenderTreeWalker().capture()!;
    final userInputOnly = RenderTreeWalker(
      masking: MaskingEngine(config: textFlags(applicationText: false, userInputText: true)),
    ).capture()!;

    expect(textNode(byDefault, 'label').text!.text, '*****');
    expect(textNode(userInputOnly, 'hint').masked, isTrue);
    expect(textNode(userInputOnly, 'label').masked, isFalse);
  });

  testWidgets('a NewRelicMask masks what it wraps on an obfuscated build', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Material(
        child: Column(children: [NewRelicMask(child: Text('private')), Text('public')]),
      ),
    ));

    final frame = RenderTreeWalker(
      masking: MaskingEngine(config: textFlags(applicationText: false, userInputText: false)),
    ).capture()!;

    expect(textNode(frame, 'private').text!.text, '*******');
    expect(textNode(frame, 'private').masked, isTrue);
    expect(textNode(frame, 'public').text!.text, 'public');
  });
}
