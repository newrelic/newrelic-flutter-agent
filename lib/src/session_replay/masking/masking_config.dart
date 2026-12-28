/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/foundation.dart';

/// [defaultMode] masks all content whatever the rules and flags say; [custom] applies them.
enum MaskingMode { defaultMode, custom }

/// The agent's session replay masking settings.
@immutable
class MaskingConfig {
  const MaskingConfig({
    required this.mode,
    required this.maskApplicationText,
    required this.maskUserInputText,
    required this.maskAllImages,
    required this.maskAllUserTouches,
  });

  /// What applies where the agent sets nothing.
  static const MaskingConfig privacyOn = MaskingConfig(
    mode: MaskingMode.custom,
    maskApplicationText: true,
    maskUserInputText: true,
    maskAllImages: true,
    maskAllUserTouches: false,
  );

  /// Reads the agent's settings. A missing key takes [privacyOn]'s value, a mode other than
  /// `custom` masks like `default`, and a flag that isn't a bool takes its default.
  factory MaskingConfig.fromMap(Map<Object?, Object?>? map) {
    if (map == null) return privacyOn;
    return MaskingConfig(
      mode: _mode(map['mode']),
      maskApplicationText: _flag(map['maskApplicationText'], privacyOn.maskApplicationText),
      maskUserInputText: _flag(map['maskUserInputText'], privacyOn.maskUserInputText),
      maskAllImages: _flag(map['maskAllImages'], privacyOn.maskAllImages),
      maskAllUserTouches: _flag(map['maskAllUserTouches'], privacyOn.maskAllUserTouches),
    );
  }

  final MaskingMode mode;
  final bool maskApplicationText;
  final bool maskUserInputText;
  final bool maskAllImages;
  final bool maskAllUserTouches;

  static MaskingMode _mode(Object? value) {
    if (value == null) return privacyOn.mode;
    return value == 'custom' ? MaskingMode.custom : MaskingMode.defaultMode;
  }

  static bool _flag(Object? value, bool fallback) => value is bool ? value : fallback;
}
