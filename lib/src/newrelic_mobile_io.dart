/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpOverrides, Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:newrelic_mobile/config.dart';
import 'package:newrelic_mobile/loglevel.dart';
import 'package:newrelic_mobile/network_failure.dart';
import 'package:newrelic_mobile/newrelic_dt_trace.dart';
import 'package:newrelic_mobile/newrelic_http_overrides.dart';
import 'package:newrelic_mobile/utils/platform_manager.dart';
import 'package:newrelic_mobile/version.dart';
import 'package:stack_trace/stack_trace.dart';

import '../metricunit.dart';
import 'session_replay/error_buffer.dart';
import 'session_replay/masking/config_source.dart';
import 'session_replay/masking/session_replay_local_config.dart';
import 'session_replay/rrweb/event.dart';
import 'session_replay/session_replay.dart';

/// How captured session-replay events are handled downstream: forwarded
/// immediately (full mode) or held in a rolling buffer until an error
/// (error mode). See the session-replay transport block below.
enum _SrUploadMode { fullImmediate, errorBuffering }

/// EXPERIMENTAL, test-only (Option C Phase 2): see
/// [NewrelicMobile.debugEnableHybridAutoHandoff]. Transitions are queued so
/// a quick paused → resumed can't interleave two handoffs.
class _HybridAutoHandoff with WidgetsBindingObserver {
  _HybridAutoHandoff(this._agent, this._onEvent);

  final NewrelicMobile _agent;
  final void Function(String)? _onEvent;
  bool _nativeRecording = false;
  Future<void> _queue = Future<void>.value();

  void start() => WidgetsBinding.instance.addObserver(this);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _queue = _queue.then((_) => _handle(state));
  }

  Future<void> _handle(AppLifecycleState state) async {
    if (state == AppLifecycleState.paused && !_nativeRecording) {
      if (!await _agent._isAppInForeground()) {
        _log('paused, app in background → no handoff');
        return;
      }
      _nativeRecording = true;
      final suspended = _agent.debugSuspendSessionReplayCapture();
      await _agent.debugSetSessionReplayExternalCaptureSource(false);
      _log('paused, app in foreground → native records (Flutter suspended: $suspended)');
    } else if (state == AppLifecycleState.resumed && _nativeRecording) {
      _nativeRecording = false;
      await _agent.debugSetSessionReplayExternalCaptureSource(true);
      final resumed = _agent.debugResumeSessionReplayCapture();
      _log('resumed → Flutter records (resumed with fresh base: $resumed)');
    }
  }

  void _log(String line) => _onEvent?.call(line);
}

class NewrelicMobile {
  static final NewrelicMobile instance = NewrelicMobile._();

  Config? config;

  NewrelicMobile._();

  static const MethodChannel _channel = MethodChannel('newrelic_mobile');

  static DebugPrintCallback? _originalDebugPrint;

  Future<String?> get platformVersion async {
    final String? version = await _channel.invokeMethod('getPlatformVersion');
    return version;
  }

  Future<void> start(Config config, Function runApp) async {
    runZonedGuarded(() async {
      WidgetsFlutterBinding.ensureInitialized();
      FlutterError.onError = NewrelicMobile.onError;
      await NewrelicMobile.instance.startAgent(config);
      runApp();
      await NewrelicMobile.instance
          .setAttribute("Flutter Agent Version", agentVersion);
    }, (Object error, StackTrace stackTrace) {
      NewrelicMobile.instance.recordError(error, stackTrace);
      FlutterError.presentError(
          FlutterErrorDetails(exception: error, stack: stackTrace));
    }, zoneSpecification: ZoneSpecification(print: (self, parent, zone, line) {
      if (config.printStatementAsEventsEnabled) {
        logInfo(line);
      }
      parent.print(zone, line);
    }));
  }

  @visibleForTesting
  void setAgentConfiguration(Config config) {
    this.config = config;
  }

  Config getAgentConfiguration() {
    return instance.config!;
  }

  static void onError(FlutterErrorDetails errorDetails) async {
    FlutterError.presentError(errorDetails);
    NewrelicMobile.instance
        .recordError(errorDetails.exception, errorDetails.stack, isFatal: true);
  }

  void recordError(Object error, StackTrace? stackTrace,
      {Map<String, dynamic>? attributes, bool isFatal = false}) async {
    String stackTraceStr = '';
    if (stackTrace != null) {
      if (stackTrace.toString().length > 4096) {
        stackTraceStr = stackTrace.toString().substring(0, 4094);
      } else {
        stackTraceStr = stackTrace.toString();
      }
    }

    final Map<String, dynamic> params = <String, dynamic>{
      'exception': error.toString(),
      'reason': error.toString(),
      'stackTrace': stackTraceStr,
      'stackTraceElements':
          stackTrace != null ? getStackTraceElements(stackTrace) : null,
      'fatal': isFatal
    };

    if (attributes != null) {
      params['attributes'] = attributes;
    }

    final Map<String, dynamic> eventParams = Map<String, dynamic>.from(params);
    if (attributes != null) {
      for (final String key in attributes.keys) {
        if (key == 'attributes') {
          continue;
        }
        eventParams[key] = attributes[key];
      }
    }
    eventParams.remove('stackTraceElements');
    eventParams.remove('attributes');

    // In error mode, upload the buffered session-replay window before reporting
    // the error, so the problem session's lead-up is associated with it.
    _maybeFlushSessionReplayOnError();

    await _channel.invokeMethod('recordError', params);
  }

  redirectDebugPrint() {
    if (_originalDebugPrint != null) return;
    _originalDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (_originalDebugPrint != null) {
        if (message != null) logDebug(message);
        _originalDebugPrint!(message, wrapWidth: wrapWidth);
      }
    };
  }

  Future<void> startAgent(Config config) async {
    final Map<String, dynamic> params = <String, dynamic>{
      'applicationToken': config.accessToken,
      'dartVersion': Platform.version,
      'webViewInstrumentation': config.webViewInstrumentation,
      'analyticsEventEnabled': config.analyticsEventEnabled,
      'crashReportingEnabled': config.crashReportingEnabled,
      'interactionTracingEnabled': config.interactionTracingEnabled,
      'networkRequestEnabled': config.networkRequestEnabled,
      'networkErrorRequestEnabled': config.networkErrorRequestEnabled,
      'httpResponseBodyCaptureEnabled': config.httpResponseBodyCaptureEnabled,
      'loggingEnabled': config.loggingEnabled,
      'fedRampEnabled': config.fedRampEnabled,
      'offlineStorageEnabled': config.offlineStorageEnabled,
      'backgroundReportingEnabled': config.backgroundReportingEnabled,
      'newEventSystemEnabled': config.newEventSystemEnabled,
      'distributedTracingEnabled': config.distributedTracingEnabled,
      'collectorAddress': config.collectorAddress,
      'crashCollectorAddress': config.crashCollectorAddress,
      'logLevel': config.logLevel.name,
    };

    redirectDebugPrint();
    this.config = config;
    // Install the Dart-side session-replay masking config from startup hints.
    // (Programmatic add* lists are unioned in per-frame at capture time.)
    SessionReplay.maskingConfig = SessionReplayConfigSource.fromHints(
      mode: config.sessionReplayMaskingMode,
      maskApplicationText: config.maskApplicationText,
      maskUserInputText: config.maskUserInputText,
      maskAllImages: config.maskAllImages,
      maskAllUserTouches: config.maskAllUserTouches,
    );
    if (config.httpInstrumentationEnabled) {
      HttpOverrides.global =
          NewRelicHttpOverrides(current: HttpOverrides.current);
    }
    await _channel.invokeMethod('startAgent', params);

    // Receive native->Dart callbacks (e.g. session-replay session reset).
    _channel.setMethodCallHandler(_handleNativeCall);

    // Session replay: resolve the native recording mode (which requires the
    // /connect config) and start capture only once it is not "off", installing
    // the native-resolved masking config. Fire-and-forget; fail-closed until
    // the mode resolves so nothing is captured before /connect.
    unawaited(debugSrConfigPush
        ? _readSessionReplayConfigOnce()
        : _initSessionReplayFromNativeConfig());
  }

  // --- POC (2026-10-08): native config push + native error buffer. Not reviewed. ---

  /// When true, the native agent pushes every session replay config/mode change
  /// (`onSessionReplayConfigResolved`), and Dart reads the getter once at
  /// startup instead of polling.
  bool debugSrConfigPush = false;

  /// When true, error mode forwards events immediately and the native agent
  /// buffers them (and flushes on error) instead of the Dart-side buffer.
  bool debugSrNativeErrorBuffer = false;

  /// The recording mode capture is currently running in: 'off', 'full' or 'error'.
  String _srActiveMode = 'off';

  /// Reads the native config once (it may have resolved before Dart was
  /// listening); later changes arrive through the push.
  Future<void> _readSessionReplayConfigOnce() async {
    try {
      final dynamic r =
          await _channel.invokeMethod('getSessionReplayConfiguration');
      if (r is Map) _applySessionReplayConfig(r, source: 'startup');
    } on MissingPluginException {
      // Older native agent without the getter — stay off.
    } on PlatformException {
      // Transient — the push will deliver the config.
    }
  }

  /// Starts, stops or re-modes capture to match a native config. Idempotent, so
  /// a duplicate push (or the startup read racing the first push) is harmless.
  void _applySessionReplayConfig(Map<dynamic, dynamic> cfg,
      {required String source}) {
    final mode = (cfg['recordingMode'] as String?) ?? 'off';
    debugPrint('[SR-PUSH] $source: recordingMode=$mode active=$_srActiveMode');
    if (mode != 'full' && mode != 'error') {
      if (_srFlushTimer != null) _stopSessionReplayCapture();
      return;
    }
    SessionReplay.maskingConfig = SessionReplayConfigSource.fromNative(cfg);
    if (_srFlushTimer == null) {
      _startSessionReplayCapture(errorMode: mode == 'error');
    } else if (mode != _srActiveMode) {
      // e.g. error → full after an error: restart in the new mode (fresh Meta +
      // FullSnapshot, no forced periodic snapshots in full mode).
      _flushSessionReplayBatch();
      _startSessionReplayCapture(errorMode: mode == 'error');
    }
  }

  /// Dispatches native->Dart method-channel calls. Currently only the
  /// session-replay session-reset signal, but keyed by method so more can be
  /// added without changing the handler wiring.
  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onSessionReplaySessionReset') {
      _handleSessionReplaySessionReset();
    } else if (call.method == 'onSessionReplayConfigResolved') {
      if (debugSrConfigPush && call.arguments is Map) {
        _applySessionReplayConfig(call.arguments as Map, source: 'push');
      }
    } else if (call.method == 'onSessionReplayRequestFullSnapshot') {
      // EXPERIMENTAL, test-only (2026-10-01): "native graft" PoC. Native grafts
      // our document into its replay and asks for a fresh one after each
      // harvest so every chunk carries a current copy. Revert before merge.
      debugResyncSessionReplayCapture();
    }
    return null;
  }

  /// The native session rolled over (background timeout / 4-hour restart /
  /// setUserId), so the native agent started a new replay session and reset
  /// isFirstChunk. Restart Dart capture so the new session begins with a fresh
  /// Meta + FullSnapshot — otherwise incrementals diffed against the old
  /// snapshot are orphaned and the new session's replay won't render. Drop any
  /// pending (pre-reset) batch. No-op if capture isn't running.
  void _handleSessionReplaySessionReset() {
    if (_srFlushTimer == null) return; // capture not running — nothing to reset
    _srBatch.clear();
    _srBatchBytes = 0;
    _srErrorBuffer = null;
    // A new native session may sample differently (error <-> full <-> off), so
    // re-resolve the mode and restart capture in lockstep with the native
    // isFirstChunk reset.
    unawaited(_reResolveSessionReplayModeAfterReset());
  }

  /// Re-fetch the recording mode once (config is already resolved post-connect)
  /// and restart capture in the resolved mode, or stop if the new session is
  /// sampled off.
  Future<void> _reResolveSessionReplayModeAfterReset() async {
    String mode = 'off';
    try {
      final dynamic r =
          await _channel.invokeMethod('getSessionReplayConfiguration');
      if (r is Map) {
        SessionReplay.maskingConfig = SessionReplayConfigSource.fromNative(r);
        mode = (r['recordingMode'] as String?) ?? 'off';
      }
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
    if (mode == 'full' || mode == 'error') {
      _startSessionReplayCapture(errorMode: mode == 'error');
    } else {
      _stopSessionReplayCapture();
    }
  }

  /// Polls the native agent for the resolved session-replay configuration until
  /// it reports `full` or `error` recording mode (which only happens after
  /// `/connect`), then installs the native masking config and starts capture.
  /// Stays off if the native agent lacks the getter (older agent) or if the
  /// session never reaches a recording mode within the polling window.
  ///
  /// `full` forwards events immediately; `error` buffers a rolling window
  /// Dart-side and uploads it only when an error occurs (then forwards for the
  /// rest of the session). `off` does not start capture.
  Future<void> _initSessionReplayFromNativeConfig() async {
    const maxAttempts = 30; // ~30s: enough for /connect to land the SR config
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      Map<dynamic, dynamic>? cfg;
      try {
        final dynamic r =
            await _channel.invokeMethod('getSessionReplayConfiguration');
        cfg = r is Map ? r : null;
      } on MissingPluginException {
        return; // native agent has no getter — stay fail-closed, stop polling
      } on PlatformException {
        cfg = null; // transient — retry
      }
      final mode = (cfg?['recordingMode'] as String?) ?? 'off';
      if (mode == 'full' || mode == 'error') {
        SessionReplay.maskingConfig = SessionReplayConfigSource.fromNative(cfg!);
        _startSessionReplayCapture(errorMode: mode == 'error');
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  Future<bool?> setUserId(String userId) async {
    final Map<String, dynamic> params = <String, dynamic>{
      'userId': userId,
    };
    final bool? userIdWasSet = await _channel.invokeMethod('setUserId', params);
    return userIdWasSet;
  }

  Future<bool> setAttribute(String name, dynamic value) async {
    final Map<String, dynamic> params = <String, dynamic>{
      'name': name,
      'value': value
    };
    final bool result = await _channel.invokeMethod('setAttribute', params);
    return result;
  }

  Future<bool> removeAttribute(String name) async {
    final Map<String, dynamic> params = <String, dynamic>{'name': name};
    final bool attributeIsRemoved =
        await _channel.invokeMethod('removeAttribute', params);
    return attributeIsRemoved;
  }

  Future<bool> incrementAttribute(String name, {double? value}) async {
    final Map<String, dynamic> params = <String, dynamic>{
      'name': name,
      'value': value
    };
    final bool attributeIsIncreased =
        await _channel.invokeMethod('incrementAttribute', params);
    return attributeIsIncreased;
  }

  Future<bool> recordBreadcrumb(String name,
      {Map<String, dynamic>? eventAttributes}) async {
    final Map<String, dynamic> params = <String, dynamic>{
      'name': name,
      'eventAttributes': eventAttributes
    };
    final bool eventRecorded =
        await _channel.invokeMethod('recordBreadcrumb', params);
    return eventRecorded;
  }

  Future<void> recordMetric(String name, String category,
      {double? value, MetricUnit? countUnit, MetricUnit? valueUnit}) async {
    final Map<String, dynamic> params = <String, dynamic>{
      'name': name,
      'category': category,
      'value': value,
      'countUnit': countUnit != null ? countUnit.label : countUnit,
      'valueUnit': valueUnit != null ? valueUnit.label : valueUnit,
    };

    return await _channel.invokeMethod('recordMetric', params);
  }

  Future<void> shutDown() async {
    return await _channel.invokeMethod('shutDown');
  }

  Future<String> currentSessionId() async {
    return await _channel.invokeMethod('currentSessionId');
  }

  Future<bool> recordCustomEvent(String eventType,
      {String eventName = "", Map<String, dynamic>? eventAttributes}) async {
    final Map<String, dynamic> params = <String, dynamic>{
      'eventType': eventType,
      'eventName': eventName,
      'eventAttributes': eventAttributes
    };
    final bool eventRecorded =
        await _channel.invokeMethod('recordCustomEvent', params);
    return eventRecorded;
  }

  // --- Session replay masking (programmatic) ---
  // These populate the Dart-side masking lists immediately (consumed by the
  // render-tree walker), and forward to native best-effort. The native
  // handlers do not exist yet (the native-backed config/ingest bridge is a
  // separate effort), so forwarding must never throw on an agent that lacks
  // them — the Dart-side masking is already in effect either way.

  Future<void> addSessionReplayMaskViewClass(String className) async {
    SessionReplayLocalConfig.instance.addMaskClass(className);
    await _forwardSessionReplayMasking(
        'addSessionReplayMaskViewClass', {'className': className});
  }

  Future<void> addSessionReplayUnmaskViewClass(String className) async {
    SessionReplayLocalConfig.instance.addUnmaskClass(className);
    await _forwardSessionReplayMasking(
        'addSessionReplayUnmaskViewClass', {'className': className});
  }

  /// Masks every widget of [type] and its subtree. Matches by Dart type, so
  /// unlike [addSessionReplayMaskViewClass] it still works in `--obfuscate`
  /// builds. Dart-only; nothing to forward to native.
  void addSessionReplayMaskViewType(Type type) =>
      SessionReplayLocalConfig.instance.addMaskType(type);

  /// Unmasks every widget of [type] and its subtree (see
  /// [addSessionReplayMaskViewType]).
  void addSessionReplayUnmaskViewType(Type type) =>
      SessionReplayLocalConfig.instance.addUnmaskType(type);

  Future<void> addSessionReplayMaskViewKey(String key) async {
    SessionReplayLocalConfig.instance.addMaskKey(key);
    await _forwardSessionReplayMasking(
        'addSessionReplayMaskViewKey', {'key': key});
  }

  Future<void> addSessionReplayUnmaskViewKey(String key) async {
    SessionReplayLocalConfig.instance.addUnmaskKey(key);
    await _forwardSessionReplayMasking(
        'addSessionReplayUnmaskViewKey', {'key': key});
  }

  Future<void> _forwardSessionReplayMasking(
      String method, Map<String, dynamic> params) async {
    try {
      await _channel.invokeMethod(method, params);
    } on MissingPluginException {
      // Native handler not present yet — Dart-side masking already applied.
    } on PlatformException {
      // Native rejected/unknown — ignore; Dart-side masking already applied.
    }
  }

  // --- Session replay transport ---
  // Batches rrweb events from the capture loop and forwards them to the native
  // uploader via `recordSessionReplayEvents`. Fire-and-forget so the UI isolate
  // is never blocked; batched under the native ~1MB compressed cap.
  //
  // Two upload modes, resolved from the native recording mode:
  //  - fullImmediate: forward events as they arrive (batched) — full mode.
  //  - errorBuffering: hold a rolling window in [_srErrorBuffer] and upload it
  //    only when an error occurs ([_maybeFlushSessionReplayOnError]), then
  //    switch to fullImmediate for the rest of the session — error mode.
  final List<Map<String, dynamic>> _srBatch = <Map<String, dynamic>>[];
  int _srBatchBytes = 0;
  static const int _srMaxBatchBytes = 600 * 1024; // conservative pre-gzip cap
  Timer? _srFlushTimer;
  // True from capture start until the run's first Meta is enqueued. The rrweb
  // player rejects a chunk that doesn't start with Meta, and touch capture can
  // emit before the first tick, so anything earlier is dropped.
  bool _srAwaitingMeta = false;

  _SrUploadMode _srUploadMode = _SrUploadMode.fullImmediate;
  SessionReplayErrorBuffer? _srErrorBuffer;
  static const int _srErrorWindowMs = 15000; // match the native 15 s buffer
  static const int _srErrorFullSnapshotIntervalMs = 10000; // < window
  static const int _rrwebTypeMeta = 4;

  /// Capture sink: enqueue one rrweb event. Wire as the `onEvent` of
  /// `SessionReplay.startSessionReplay` / `startTouchCapture`.
  void enqueueSessionReplayEvent(RrwebEvent event) =>
      _enqueueSessionReplayJson(event.toJson());

  void _enqueueSessionReplayJson(Map<String, dynamic> json) {
    if (_srUploadMode == _SrUploadMode.errorBuffering) {
      final buf = _srErrorBuffer;
      if (buf == null) return;
      buf.add(json);
      buf.prune((json['timestamp'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch);
      return;
    }
    // fullImmediate: batch + size-capped flush.
    if (_srAwaitingMeta) {
      if ((json['type'] as num?)?.toInt() != _rrwebTypeMeta) return;
      _srAwaitingMeta = false;
    }
    final int approxBytes = jsonEncode(json).length;
    if (_srBatch.isNotEmpty && _srBatchBytes + approxBytes > _srMaxBatchBytes) {
      _flushSessionReplayBatch();
    }
    _srBatch.add(json);
    _srBatchBytes += approxBytes;
  }

  void _flushSessionReplayBatch() {
    if (_srBatch.isEmpty) return;
    final String payload = jsonEncode(_srBatch);
    _srBatch.clear();
    _srBatchBytes = 0;
    unawaited(_recordSessionReplayEvents(payload));
  }

  /// On an error, if buffering (error mode), upload the buffered window (which
  /// begins with a renderable Meta+FullSnapshot base) and switch to immediate
  /// forwarding for the rest of the session. No-op in full mode or once already
  /// transitioned, so a second error doesn't re-drain.
  void _maybeFlushSessionReplayOnError() {
    if (_srUploadMode != _SrUploadMode.errorBuffering) return;
    final buf = _srErrorBuffer;
    if (buf != null && !buf.isEmpty) {
      unawaited(_recordSessionReplayEvents(jsonEncode(buf.drain())));
    }
    _srUploadMode = _SrUploadMode.fullImmediate;
    _srErrorBuffer = null;
  }

  Future<void> _recordSessionReplayEvents(String eventsJSON) async {
    try {
      await _channel
          .invokeMethod('recordSessionReplayEvents', {'eventsJSON': eventsJSON});
    } on MissingPluginException {
      // Older native agent without the ingest handler — no-op.
    } on PlatformException {
      // Transient bridge error — drop this batch rather than block the UI.
    }
  }

  // --- Hybrid-app capture-source toggle experiment (2026-09-29, EXPERIMENTAL) ---
  // Exploring "Option C" for the hybrid/add-to-app gap: can native capture be
  // dynamically resumed for native-only screens instead of staying off for the
  // rest of the process once Flutter has run once? See
  // SESSION_REPLAY_NATIVE_ROADMAP.md §10 for the design writeup this backs.
  // Test-only: not documented as public API, exercised from the example app's
  // debug harness, not shipped behavior.

  /// Dynamically flips native-capture suppression. Normally set once (`true`)
  /// at `startAgent` and never again; this exposes it so the PoC can toggle it
  /// back to `false` and observe whether native capture actually resumes.
  Future<bool?> debugSetSessionReplayExternalCaptureSource(bool external) =>
      _channel.invokeMethod<bool>(
          'setSessionReplayExternalCaptureSource', {'external': external});

  /// Calls the native agent's public `recordReplay()` API — forces FULL mode
  /// and (re)starts native's own capture+upload if not already running.
  Future<bool?> debugRecordReplay() =>
      _channel.invokeMethod<bool>('recordReplay');

  /// Calls the native agent's public `pauseReplay()` API.
  Future<bool?> debugPauseReplay() => _channel.invokeMethod<bool>('pauseReplay');

  /// Restarts Dart capture in the current upload mode, so the next tick emits
  /// a fresh Meta + FullSnapshot. Used after a native capture segment so the
  /// player gets a Flutter base again instead of stale incrementals.
  /// Stops Dart capture (after flushing the pending batch) while a native-only
  /// screen covers Flutter, remembering the upload mode for
  /// [debugResumeSessionReplayCapture]. Returns false if capture isn't running.
  bool debugSuspendSessionReplayCapture() {
    if (_srFlushTimer == null) return false;
    _flushSessionReplayBatch();
    _srSuspendedErrorMode = _srActiveMode == 'error';
    _stopSessionReplayCapture();
    return true;
  }

  /// Restarts Dart capture after [debugSuspendSessionReplayCapture]; the first
  /// tick emits a fresh Meta + FullSnapshot. Returns false if not suspended.
  bool debugResumeSessionReplayCapture() {
    final errorMode = _srSuspendedErrorMode;
    if (errorMode == null) return false;
    _srSuspendedErrorMode = null;
    _startSessionReplayCapture(errorMode: errorMode);
    return true;
  }

  bool? _srSuspendedErrorMode;

  _HybridAutoHandoff? _hybridAutoHandoff;

  /// EXPERIMENTAL, test-only (Option C Phase 2, 2026-09-29): hands capture to
  /// the native agent automatically while a full-screen native screen covers
  /// Flutter, and back when Flutter returns. The signal is this engine's
  /// lifecycle: `paused` while the app is still in the foreground means a
  /// native screen is on top; `paused` with the app in the background is a
  /// session boundary, handled by the session-reset callback instead.
  /// [onEvent] receives a line per decision, for logging.
  void debugEnableHybridAutoHandoff({void Function(String)? onEvent}) {
    _hybridAutoHandoff ??= _HybridAutoHandoff(this, onEvent)..start();
  }

  Future<bool> _isAppInForeground() async {
    try {
      return await _channel.invokeMethod<bool>('isAppInForeground') ?? true;
    } on MissingPluginException {
      return true;
    }
  }

  /// EXPERIMENTAL, test-only (2026-10-01): "native graft" PoC. Starts session
  /// replay capture in an engine that did not call [startAgent], such as a
  /// second engine embedded in a native screen; the agent is already running.
  /// This engine's plugin sends its events for its own FlutterView. Revert
  /// before merge.
  void debugStartSessionReplayCaptureInThisEngine() {
    _channel.setMethodCallHandler(_handleNativeCall);
    unawaited(_initSessionReplayFromNativeConfig());
  }

  /// Returns false if capture isn't running.
  bool debugResyncSessionReplayCapture() {
    if (_srFlushTimer == null) return false;
    _flushSessionReplayBatch();
    _startSessionReplayCapture(errorMode: _srActiveMode == 'error');
    return true;
  }

  /// Starts Dart-side session-replay capture in the given mode. In [errorMode]
  /// events are held in a rolling buffer and uploaded only on error, and
  /// capture forces periodic FullSnapshots below the buffer window so the
  /// buffered slice is always renderable; otherwise events forward immediately.
  void _startSessionReplayCapture({required bool errorMode}) {
    _srActiveMode = errorMode ? 'error' : 'full';
    // POC: with the native error buffer, error mode forwards immediately (the
    // agent buffers and flushes on error); only the periodic snapshots differ.
    final bool dartBuffers = errorMode && !debugSrNativeErrorBuffer;
    if (dartBuffers) {
      _srUploadMode = _SrUploadMode.errorBuffering;
      _srErrorBuffer = SessionReplayErrorBuffer(windowMs: _srErrorWindowMs);
    } else {
      _srUploadMode = _SrUploadMode.fullImmediate;
      _srErrorBuffer = null;
    }
    _srAwaitingMeta = !dartBuffers;
    _srBatch.clear();
    _srBatchBytes = 0;
    SessionReplay.startSessionReplay(
      onEvent: enqueueSessionReplayEvent,
      maxFullSnapshotInterval: errorMode
          ? const Duration(milliseconds: _srErrorFullSnapshotIntervalMs)
          : Duration.zero,
    );
    SessionReplay.startTouchCapture(onEvent: enqueueSessionReplayEvent);
    _srFlushTimer?.cancel();
    _srFlushTimer = Timer.periodic(
        const Duration(seconds: 1), (_) => _flushSessionReplayBatch());
  }

  void _stopSessionReplayCapture() {
    SessionReplay.stopSessionReplay();
    SessionReplay.stopTouchCapture();
    _srFlushTimer?.cancel();
    _srFlushTimer = null;
    _srBatch.clear();
    _srBatchBytes = 0;
    _srErrorBuffer = null;
    _srUploadMode = _SrUploadMode.fullImmediate;
    _srAwaitingMeta = false;
    _srActiveMode = 'off';
  }

  @visibleForTesting
  void debugStartSessionReplayErrorBuffering() {
    _srUploadMode = _SrUploadMode.errorBuffering;
    _srErrorBuffer = SessionReplayErrorBuffer(windowMs: _srErrorWindowMs);
    _srAwaitingMeta = false;
    _srBatch.clear();
    _srBatchBytes = 0;
  }

  @visibleForTesting
  void debugSetSessionReplayFullImmediate() {
    _srUploadMode = _SrUploadMode.fullImmediate;
    _srErrorBuffer = null;
    _srAwaitingMeta = true;
    _srBatch.clear();
    _srBatchBytes = 0;
  }

  @visibleForTesting
  void debugEnqueueSessionReplayJson(Map<String, dynamic> json) =>
      _enqueueSessionReplayJson(json);

  @visibleForTesting
  void debugFlushSessionReplayBatch() => _flushSessionReplayBatch();

  @visibleForTesting
  String get debugSrUploadMode =>
      _srUploadMode == _SrUploadMode.errorBuffering ? 'errorBuffering' : 'full';

  Future<String> startInteraction(String actionName) async {
    Config con = getAgentConfiguration();

    if (con.interactionTracingEnabled) {
      final Map<String, String> params = <String, String>{
        'actionName': actionName
      };
      final String interactionId =
          await _channel.invokeMethod('startInteraction', params);
      return interactionId;
    } else {
      return "";
    }
  }

  void addHTTPHeadersTrackingFor(List<String> headers) async {
    final Map<String, List<String>> params = <String, List<String>>{
      'headers': headers
    };

    await _channel.invokeMethod('addHTTPHeadersTrackingFor', params);
  }

  Future<dynamic> getHTTPHeadersTrackingFor() async {
    return await _channel.invokeMethod('getHTTPHeadersTrackingFor');
  }

  Future<Map<String, dynamic>> noticeDistributedTrace(
      Map<String, dynamic> requestAttributes) async {
    final dynamic traceAttributes =
        await _channel.invokeMethod('noticeDistributedTrace');

    return Map<String, dynamic>.from(traceAttributes);
  }

  Future<void> setInteractionName(String interactionName) async {
    final Map<String, String> params = <String, String>{
      'interactionName': interactionName
    };
    if (PlatformManager.instance.isAndroid()) {
      await _channel.invokeMethod('setInteractionName', params);
      return;
    } else {
      return;
    }
  }

  Future<void> setMaxEventPoolSize(int maxSize) async {
    final Map<String, int> params = <String, int>{'maxSize': maxSize};
    await _channel.invokeMethod('setMaxEventPoolSize', params);
    return;
  }

  Future<void> setMaxOfflineStorageSize(int megaBytes) async {
    final Map<String, int> params = <String, int>{'megaBytes': megaBytes};
    await _channel.invokeMethod('setMaxOfflineStorageSize', params);
    return;
  }

  Future<void> setMaxEventBufferTime(int maxBufferTimeInSec) async {
    final Map<String, int> params = <String, int>{
      'maxBufferTimeInSec': maxBufferTimeInSec
    };
    await _channel.invokeMethod('setMaxEventBufferTime', params);
    return;
  }

  void endInteraction(String interactionId) async {
    final Map<String, String> params = <String, String>{
      'interactionId': interactionId
    };

    await _channel.invokeMethod('endInteraction', params);
    return;
  }

  Future<void> noticeHttpTransaction(
      String url,
      String httpMethod,
      int statusCode,
      int startTime,
      int endTime,
      int bytesSent,
      int bytesReceived,
      Map<String, dynamic>? traceData,
      {Map<String, dynamic>? httpParams,
      String responseBody = ""}) async {
    Map<String, dynamic>? traceAttributes;
    if (config!.distributedTracingEnabled) {
      if (traceData != null && traceData.isNotEmpty) {
        if (PlatformManager.instance.isAndroid()) {
          traceAttributes = {
            DTTraceTags.id: traceData[DTTraceTags.id],
            DTTraceTags.guid: traceData[DTTraceTags.guid],
            DTTraceTags.traceId: traceData[DTTraceTags.traceId]
          };
        } else if (PlatformManager.instance.isIOS()) {
          traceAttributes = {
            DTTraceTags.traceParent: traceData[DTTraceTags.traceParent],
            DTTraceTags.traceState: traceData[DTTraceTags.traceState],
            DTTraceTags.newrelic: traceData[DTTraceTags.newrelic]
          };
        }
      }
    }
    final Map<String, dynamic> params = <String, dynamic>{
      'url': url,
      'httpMethod': httpMethod,
      'statusCode': statusCode,
      'startTime': startTime,
      'endTime': endTime,
      'bytesSent': bytesSent != -1 ? bytesSent : 0,
      'bytesReceived': bytesReceived != -1 ? bytesReceived : 0,
      'responseBody': responseBody,
      'traceAttributes': traceAttributes,
      'params': httpParams
    };
    return await _channel.invokeMethod('noticeHttpTransaction', params);
  }

  Future<void> noticeNetworkFailure(String url, String httpMethod,
      int startTime, int endTime, NetworkFailure errorCode) async {
    final Map<String, dynamic> params = <String, dynamic>{
      'url': url,
      'httpMethod': httpMethod,
      'startTime': startTime,
      'endTime': endTime,
      'errorCode': errorCode.code
    };
    return await _channel.invokeMethod('noticeNetworkFailure', params);
  }

  void log(LogLevel logLevel, String message) async {
    if (message.isEmpty) {
      print("Log message is empty.");
      return;
    }
    Map<String, dynamic> attributes = <String, dynamic>{
      Platform.isAndroid ? "level" : "logLevel": logLevel.name,
      "message": message
    };

    logAttributes(attributes);
    return;
  }

  void logAll(Exception exception, Map<String, dynamic>? attributes) async {
    Map<String, dynamic> allAttributes = <String, dynamic>{
      "message": exception.toString(),
    };
    allAttributes.addAll(attributes!);
    logAttributes(allAttributes);
  }

  void logError(String message) async {
    log(LogLevel.ERROR, message);
  }

  void logDebug(String message) async {
    log(LogLevel.DEBUG, message);
  }

  void logInfo(String message) async {
    log(LogLevel.INFO, message);
  }

  void logVerbose(String message) async {
    log(LogLevel.VERBOSE, message);
  }

  void logWarning(String message) async {
    log(LogLevel.WARN, message);
  }

  void logAttributes(Map<String, dynamic>? attributes) async {
    if (attributes!.isEmpty) {
      print("Attributes are empty.");
      return;
    }

    // attributes["sessionId"] = await currentSessionId();

    final Map<String, dynamic> params = <String, dynamic>{
      'attributes': attributes,
    };
    await _channel.invokeMethod('logAttributes', params);
    return;
  }

  void crashNow({String? name}) async {
    final Map<String, String> params = <String, String>{
      'name': name ?? 'NewRelic Demo Crash',
    };

    await _channel.invokeMethod('crashNow', params);
  }

  static List<Map<String, String>> getStackTraceElements(
      StackTrace stackTrace) {
    final Trace trace = Trace.parseVM(stackTrace.toString());
    final List<Map<String, String>> elements = <Map<String, String>>[];

    for (final Frame frame in trace.frames) {
      final Map<String, String> element = <String, String>{
        'file': frame.library,
        'line': frame.line?.toString() ?? '0',
      };
      final String member = frame.member ?? '<fn>';
      final List<String> members = member.split('.');
      if (members.length > 1) {
        element['method'] = members.sublist(1).join('.');
        element['class'] = members.first;
      } else {
        element['method'] = member;
      }
      elements.add(element);
    }

    return elements;
  }
}
