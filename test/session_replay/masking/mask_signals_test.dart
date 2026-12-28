/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/masking/mask_signals.dart';

MaskSignals fromKeys(List<String> keys, [MaskingRules rules = MaskingRules.none]) => MaskSignals.fromKeys(keys, rules);

bool hasSignal(MaskSignals signals) => signals.mask || signals.unmask || signals.block;

void main() {
  test('built-in keys match exactly or after a dot', () {
    expect(fromKeys(['nr-mask']).mask, isTrue);
    expect(fromKeys(['a.nr-mask']).mask, isTrue);
    expect(fromKeys(['nr-unmask']).unmask, isTrue);
    expect(fromKeys(['.nr-unmask']).unmask, isTrue);
    expect(fromKeys(['nr-block']).block, isTrue);
    expect(fromKeys(['x.nr-block']).block, isTrue);
  });

  test('a built-in key gives only its own signal', () {
    final mask = fromKeys(['nr-mask']);
    final block = fromKeys(['nr-block']);

    expect(mask.unmask || mask.block, isFalse);
    expect(block.mask || block.unmask, isFalse);
  });

  test('near misses do not match', () {
    for (final key in ['my-nr-mask', 'nr-masked', 'NR-MASK', 'nr-mask.x', 'my-nr-unmask', 'nr-blocked']) {
      expect(hasSignal(fromKeys([key])), isFalse, reason: key);
    }
  });

  test('key lists match exactly', () {
    const rules = MaskingRules(maskKeys: {'card'}, unmaskKeys: {'name'});

    expect(fromKeys(['card'], rules).mask, isTrue);
    expect(hasSignal(fromKeys(['Card'], rules)), isFalse);
    expect(hasSignal(fromKeys(['card.x'], rules)), isFalse);
    expect(hasSignal(fromKeys(['x.card'], rules)), isFalse);
    expect(fromKeys(['name'], rules).unmask, isTrue);
    expect(fromKeys(['name'], rules).mask, isFalse);
  });

  test('every key of an element counts', () {
    expect(fromKeys(['other', 'nr-block']).block, isTrue);
    final both = fromKeys(['nr-mask', 'nr-unmask']);
    expect(both.mask && both.unmask, isTrue);
  });

  testWidgets('the default source reads nothing', (tester) async {
    await tester.pumpWidget(const SizedBox(key: ValueKey<String>('nr-mask')));

    final signals = const NoMaskSignals().signalsOf(tester.element(find.byType(SizedBox)));

    expect(hasSignal(signals), isFalse);
    expect(signals.overrides.maskApplicationText, isNull);
  });
}
