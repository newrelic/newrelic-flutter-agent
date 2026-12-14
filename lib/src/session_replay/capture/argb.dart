/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:ui';

/// [color] as a 32-bit ARGB int. `Color.value` is deprecated from Flutter 3.27, and its
/// replacement `toARGB32()` doesn't exist in 3.22.
// ignore: deprecated_member_use
int argb(Color color) => color.value;
