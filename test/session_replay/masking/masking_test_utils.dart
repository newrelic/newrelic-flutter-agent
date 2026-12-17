/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/masking/mask_signals.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_config.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_engine.dart';

const ValueKey<String> outer = ValueKey<String>('outer');
const ValueKey<String> middle = ValueKey<String>('middle');
const ValueKey<String> inner = ValueKey<String>('inner');

/// [child] under three keyed widgets that own no render box: [outer], [middle], [inner].
Widget nested(Widget child) =>
    KeyedSubtree(key: outer, child: KeyedSubtree(key: middle, child: KeyedSubtree(key: inner, child: child)));

Widget app(Widget child) => MaterialApp(home: Material(child: child));

MaskingConfig config({
  MaskingMode mode = MaskingMode.custom,
  bool applicationText = false,
  bool userInputText = false,
  bool allImages = false,
  bool allUserTouches = false,
}) =>
    MaskingConfig(
      mode: mode,
      maskApplicationText: applicationText,
      maskUserInputText: userInputText,
      maskAllImages: allImages,
      maskAllUserTouches: allUserTouches,
    );

/// Signals by widget key.
class FakeSignals implements MaskSignalSource {
  FakeSignals(this.byKey);

  final Map<Key, MaskSignals> byKey;

  @override
  MaskSignals signalsOf(Element element) => byKey[element.widget.key] ?? MaskSignals.none;
}

MaskingEngine engineWith(MaskingConfig config, [Map<Key, MaskSignals> signals = const <Key, MaskSignals>{}]) =>
    MaskingEngine(config: config, signals: FakeSignals(signals));

/// The context of [element], entered from the root down through each of its ancestors.
MaskContext contextOf(MaskingEngine engine, Element element) {
  final chain = <Element>[element];
  element.visitAncestorElements((ancestor) {
    chain.add(ancestor);
    return true;
  });
  var context = MaskContext.root;
  for (final link in chain.reversed) {
    context = engine.enter(context, link);
  }
  return context;
}

MaskDecision decideNode(MaskingEngine engine, CaptureNode node) => engine.decide(contextOf(engine, node.element), node);
