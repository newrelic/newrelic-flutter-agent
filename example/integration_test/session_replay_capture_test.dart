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
// ignore: implementation_imports
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
// ignore: implementation_imports
import 'package:newrelic_mobile/src/session_replay/capture/render_tree_walker.dart';

const bool expectObfuscated = bool.fromEnvironment('NR_EXPECT_OBFUSCATED');

List<CaptureNode> flatten(CaptureNode root) => [root, for (final child in root.children) ...flatten(child)];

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

    final texts = flatten(RenderTreeWalker().capture()!.root).map((node) => node.text?.text).whereType<String>();

    expect(texts, contains('Route B text'));
    expect(texts, isNot(contains('Route A text')));
  });
}
