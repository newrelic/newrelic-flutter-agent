/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/masking/mask_signals.dart';
import 'package:newrelic_mobile/src/session_replay/masking/marker_mask_signals.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_widgets.dart';

void main() {
  const source = MarkerMaskSignals();

  MaskSignals signalsOf(WidgetTester tester, Finder finder) =>
      source.signalsOf(tester.element(finder));

  testWidgets('NewRelicMask signals mask and nothing else', (tester) async {
    await tester.pumpWidget(const NewRelicMask(child: SizedBox()));

    final signals = signalsOf(tester, find.byType(NewRelicMask));

    expect(signals.mask, isTrue);
    expect(signals.unmask, isFalse);
    expect(signals.block, isFalse);
    expect(signals.overrides, MaskOverrides.none);
  });

  testWidgets('NewRelicUnmask signals unmask and nothing else', (tester) async {
    await tester.pumpWidget(const NewRelicUnmask(child: SizedBox()));

    final signals = signalsOf(tester, find.byType(NewRelicUnmask));

    expect(signals.unmask, isTrue);
    expect(signals.mask, isFalse);
    expect(signals.block, isFalse);
    expect(signals.overrides, MaskOverrides.none);
  });

  testWidgets('NewRelicBlock signals block and nothing else', (tester) async {
    await tester.pumpWidget(const NewRelicBlock(child: SizedBox()));

    final signals = signalsOf(tester, find.byType(NewRelicBlock));

    expect(signals.block, isTrue);
    expect(signals.mask, isFalse);
    expect(signals.unmask, isFalse);
    expect(signals.overrides, MaskOverrides.none);
  });

  testWidgets('any other widget gets the shared none instance', (tester) async {
    await tester.pumpWidget(
        const NewRelicMask(child: SizedBox(key: ValueKey<String>('plain'))));

    final signals =
        signalsOf(tester, find.byKey(const ValueKey<String>('plain')));

    // The engine short-circuits on identical(signals, MaskSignals.none).
    expect(identical(signals, MaskSignals.none), isTrue);
  });

  testWidgets(
      'a key named nr-mask is not a signal: markers are the only source',
      (tester) async {
    await tester.pumpWidget(const SizedBox(key: ValueKey<String>('nr-mask')));

    final signals = signalsOf(tester, find.byType(SizedBox));

    expect(identical(signals, MaskSignals.none), isTrue);
  });

  testWidgets('a marker builds exactly its child and changes no layout',
      (tester) async {
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
          alignment: Alignment.topLeft,
          child:
              SizedBox(key: ValueKey<String>('bare'), width: 30, height: 20)),
    ));
    final bare = tester.getRect(find.byKey(const ValueKey<String>('bare')));

    for (final marker in <Widget Function(Widget)>[
      (child) => NewRelicMask(child: child),
      (child) => NewRelicUnmask(child: child),
      (child) => NewRelicBlock(child: child),
    ]) {
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: marker(const SizedBox(
              key: ValueKey<String>('bare'), width: 30, height: 20)),
        ),
      ));
      expect(tester.getRect(find.byKey(const ValueKey<String>('bare'))), bare);
    }
  });
}
