/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:newrelic_mobile/loglevel.dart';
import 'package:newrelic_mobile/src/session_replay/masking/session_replay_masking_config.dart';

class Config {
  final String accessToken;
  final bool analyticsEventEnabled;
  final bool crashReportingEnabled;
  final bool interactionTracingEnabled;
  final bool networkRequestEnabled;
  final bool networkErrorRequestEnabled;
  final bool httpResponseBodyCaptureEnabled;
  final bool loggingEnabled;
  final bool webViewInstrumentation;
  final bool printStatementAsEventsEnabled;
  final bool httpInstrumentationEnabled;
  final bool fedRampEnabled;
  final bool offlineStorageEnabled;
  final bool backgroundReportingEnabled;
  final bool newEventSystemEnabled;
  final bool distributedTracingEnabled;
  final String collectorAddress;
  final String crashCollectorAddress;
  final LogLevel logLevel;

  // --- Session replay masking (startup hints for the Dart masking engine) ---
  // Defaults are privacy-on and follow the cross-platform standard from
  // SESSION_REPLAY_DECISIONS.md §F: custom mode, touches not masked.
  final SessionReplayMaskingMode sessionReplayMaskingMode;
  final bool maskApplicationText;
  final bool maskUserInputText;
  final bool maskAllImages;
  final bool maskAllUserTouches;

  Config(
      {required this.accessToken,
      this.analyticsEventEnabled = true,
      this.crashReportingEnabled = true,
      this.httpResponseBodyCaptureEnabled = true,
      this.interactionTracingEnabled = true,
      this.loggingEnabled = true,
      this.networkErrorRequestEnabled = true,
      this.networkRequestEnabled = true,
      this.webViewInstrumentation = true,
      this.printStatementAsEventsEnabled = true,
      this.httpInstrumentationEnabled = true,
      this.fedRampEnabled = false,
      this.offlineStorageEnabled = true,
      this.backgroundReportingEnabled = false,
      this.distributedTracingEnabled = true,
      this.newEventSystemEnabled = false,
      this.collectorAddress = "",
      this.crashCollectorAddress = "",
      this.logLevel = LogLevel.WARN,
      this.sessionReplayMaskingMode = SessionReplayMaskingMode.custom,
      this.maskApplicationText = true,
      this.maskUserInputText = true,
      this.maskAllImages = true,
      this.maskAllUserTouches = false});
}
