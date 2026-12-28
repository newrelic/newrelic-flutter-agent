/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

/// rrweb event types. Fixed by the New Relic backend and player.
class RRWebEventType {
  static const int fullSnapshot = 2;
  static const int incrementalSnapshot = 3;
  static const int meta = 4;
}

class RRWebNodeType {
  static const int document = 0;
  static const int element = 2;
  static const int text = 3;
}

/// Sources of an incremental snapshot.
class RRWebSource {
  static const int mutation = 0;
  static const int mouseInteraction = 2;
  static const int touchMove = 6;
}

class RRWebMouseInteraction {
  static const int touchStart = 7;
  static const int touchEnd = 9;
}
