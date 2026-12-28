/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/widgets.dart';

/// One widget's settings for the config's flags. Null leaves a flag to the widget's ancestors
/// and the config.
@immutable
class MaskOverrides {
  const MaskOverrides({
    this.maskApplicationText,
    this.maskUserInputText,
    this.maskAllImages,
    this.maskAllUserTouches,
  });

  static const MaskOverrides none = MaskOverrides();

  final bool? maskApplicationText;
  final bool? maskUserInputText;
  final bool? maskAllImages;
  final bool? maskAllUserTouches;
}

/// The app's key lists, matched exactly and case-sensitively.
@immutable
class MaskingRules {
  const MaskingRules({this.maskKeys = const <String>{}, this.unmaskKeys = const <String>{}});

  static const MaskingRules none = MaskingRules();

  final Set<String> maskKeys;
  final Set<String> unmaskKeys;
}

/// What one element asks of masking.
@immutable
class MaskSignals {
  const MaskSignals({
    this.block = false,
    this.mask = false,
    this.unmask = false,
    this.overrides = MaskOverrides.none,
  });

  static const MaskSignals none = MaskSignals();

  /// The signals of an element's [keys]: the built-in keys `nr-mask`, `nr-unmask` and
  /// `nr-block`, alone or after a `.` (`a.nr-mask`), and [rules]' key lists.
  factory MaskSignals.fromKeys(Iterable<String> keys, MaskingRules rules) {
    var block = false;
    var mask = false;
    var unmask = false;
    for (final key in keys) {
      if (_isBuiltIn(key, 'nr-block')) block = true;
      if (_isBuiltIn(key, 'nr-mask') || rules.maskKeys.contains(key)) mask = true;
      if (_isBuiltIn(key, 'nr-unmask') || rules.unmaskKeys.contains(key)) unmask = true;
    }
    return MaskSignals(block: block, mask: mask, unmask: unmask);
  }

  final bool block;
  final bool mask;
  final bool unmask;
  final MaskOverrides overrides;

  static bool _isBuiltIn(String key, String builtIn) => key == builtIn || key.endsWith('.$builtIn');
}

/// Where masking reads each element's signals.
abstract class MaskSignalSource {
  MaskSignals signalsOf(Element element);
}

/// Reads no signals.
class NoMaskSignals implements MaskSignalSource {
  const NoMaskSignals();

  @override
  MaskSignals signalsOf(Element element) => MaskSignals.none;
}
