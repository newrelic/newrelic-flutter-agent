/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_config.dart';

void expectConfig(
  MaskingConfig config, {
  required MaskingMode mode,
  required bool applicationText,
  required bool userInputText,
  required bool allImages,
  required bool allUserTouches,
}) {
  expect(config.mode, mode);
  expect(config.maskApplicationText, applicationText);
  expect(config.maskUserInputText, userInputText);
  expect(config.maskAllImages, allImages);
  expect(config.maskAllUserTouches, allUserTouches);
}

void main() {
  test('a missing map is privacy-on', () {
    expectConfig(
      MaskingConfig.fromMap(null),
      mode: MaskingMode.custom,
      applicationText: true,
      userInputText: true,
      allImages: true,
      allUserTouches: false,
    );
  });

  test('missing keys take the defaults', () {
    expectConfig(
      MaskingConfig.fromMap(const <Object?, Object?>{}),
      mode: MaskingMode.custom,
      applicationText: true,
      userInputText: true,
      allImages: true,
      allUserTouches: false,
    );
    expectConfig(
      MaskingConfig.privacyOn,
      mode: MaskingMode.custom,
      applicationText: true,
      userInputText: true,
      allImages: true,
      allUserTouches: false,
    );
  });

  test('values are read', () {
    expectConfig(
      MaskingConfig.fromMap(const <Object?, Object?>{
        'mode': 'default',
        'maskApplicationText': false,
        'maskUserInputText': false,
        'maskAllImages': false,
        'maskAllUserTouches': true,
      }),
      mode: MaskingMode.defaultMode,
      applicationText: false,
      userInputText: false,
      allImages: false,
      allUserTouches: true,
    );
    expect(MaskingConfig.fromMap(const <Object?, Object?>{'mode': 'custom'}).mode, MaskingMode.custom);
  });

  test('an unknown mode masks like default', () {
    expect(MaskingConfig.fromMap(const <Object?, Object?>{'mode': 'other'}).mode, MaskingMode.defaultMode);
    expect(MaskingConfig.fromMap(const <Object?, Object?>{'mode': 1}).mode, MaskingMode.defaultMode);
  });

  test('a flag that is not a bool takes its default', () {
    final config = MaskingConfig.fromMap(const <Object?, Object?>{'maskAllImages': 'no', 'maskAllUserTouches': 1});

    expect(config.maskAllImages, isTrue);
    expect(config.maskAllUserTouches, isFalse);
  });
}
