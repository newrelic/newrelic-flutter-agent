/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/widgets.dart';

import 'mask_signals.dart';
import 'masking_widgets.dart';

/// Reads the signals of the masking marker widgets. Matches by widget type, so it holds on
/// `--obfuscate` builds.
class MarkerMaskSignals implements MaskSignalSource {
  const MarkerMaskSignals();

  static const MaskSignals _mask = MaskSignals(mask: true);
  static const MaskSignals _unmask = MaskSignals(unmask: true);
  static const MaskSignals _block = MaskSignals(block: true);

  @override
  MaskSignals signalsOf(Element element) {
    final widget = element.widget;
    if (widget is NewRelicBlock) return _block;
    if (widget is NewRelicMask) return _mask;
    if (widget is NewRelicUnmask) return _unmask;
    return MaskSignals.none;
  }
}
