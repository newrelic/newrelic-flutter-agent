/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

// Session replay capture on an obfuscated build, where class names are scrambled.
// Run with tool/run_obfuscated_integration_test.sh <device-id>.

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const bool expectObfuscated = bool.fromEnvironment('NR_EXPECT_OBFUSCATED');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the build is obfuscated', (tester) async {
    if (!expectObfuscated) return;
    expect('$RenderParagraph', isNot('RenderParagraph'));
  });
}
