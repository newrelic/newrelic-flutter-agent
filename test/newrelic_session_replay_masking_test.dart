/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/newrelic_session_replay_masking.dart';

void main() {
  testWidgets('the public library exports the three markers', (tester) async {
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: NewRelicMask(
        child: NewRelicUnmask(
          child: NewRelicBlock(child: Text('x')),
        ),
      ),
    ));

    expect(find.text('x'), findsOneWidget);
  });
}
