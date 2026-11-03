/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import Flutter
import UIKit
import NewRelic
import NewRelic.NRLogger

@objc(NewrelicMobilePlugin)
public class NewrelicMobilePlugin: NSObject, FlutterPlugin {
    var channel: FlutterMethodChannel?

    // EXPERIMENTAL, test-only (2026-10-01): "native graft" PoC. Native session replay
    // keeps recording; this engine's FlutterView is recorded as an <iframe> and
    // Flutter's rrweb is grafted into it (needs the local poc/flutter-graft-v2 agent).
    // Revert before merge.
    static let srGraftPoC = false
    // Off while verifying the iOS startup race (2026-10-01).
    static let srGraftKickNative = false
    private weak var registrar: FlutterPluginRegistrar?
    private var graftCalls = 0
    private var lastGraftKick = Date.distantPast

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "newrelic_mobile", binaryMessenger: registrar.messenger())
        let instance = NewrelicMobilePlugin()
        instance.channel = channel
        instance.registrar = registrar
        registrar.addMethodCallDelegate(instance, channel: channel)
        instance.registerSessionReplaySessionObserver()
        instance.registerSessionReplayConfigObserver()
        if srGraftPoC {
            instance.registerGraftSnapshotObserver()
        }
    }

    /// The view this engine renders into, or nil while it has none.
    private var flutterView: UIView? {
        registrar?.viewController?.viewIfLoaded
    }

    // Native asks for a fresh FullSnapshot after each harvest, so every chunk
    // carries a current copy of the Flutter document.
    private func registerGraftSnapshotObserver() {
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("com.newrelic.sessionReplay.requestFullSnapshot"),
            object: nil, queue: .main) { [weak self] note in
            guard let self = self, let view = note.object as? UIView,
                  view === self.flutterView else { return }
            self.channel?.invokeMethod("onSessionReplayRequestFullSnapshot", arguments: nil)
        }
    }

    // Forward native session restarts to Dart so session replay re-emits a fresh
    // FullSnapshot for the new session. The agent posts "com.newrelic.sessionStart"
    // on session start/restart; invokeMethod must run on the main thread.
    private func registerSessionReplaySessionObserver() {
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("com.newrelic.sessionStart"),
            object: nil, queue: nil) { [weak self] _ in
            DispatchQueue.main.async {
                self?.channel?.invokeMethod("onSessionReplaySessionReset", arguments: nil)
            }
        }
    }

    // POC (2026-10-08, config push — not reviewed): forward the agent's "config
    // resolved" notification to Dart with the resolved config attached. Read the
    // getter on the main queue, after agent init has returned.
    private func registerSessionReplayConfigObserver() {
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("com.newrelic.sessionReplayConfigResolved"),
            object: nil, queue: nil) { [weak self] _ in
            DispatchQueue.main.async {
                self?.channel?.invokeMethod("onSessionReplayConfigResolved",
                                            arguments: NewRelic.sessionReplayConfiguration())
            }
        }
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult)  {
        let args = call.arguments as? [String : Any?]
        
        switch call.method {
        case "startAgent":
            let applicationToken = args?["applicationToken"] as? String
            let dartVersion = args?["dartVersion"] as? String
            var logLevel = NRLogLevelWarning.rawValue
            var collectorAddress: String? = nil
            var crashCollectorAddress: String? = nil
            
            if(args?["crashReportingEnabled"] as! Bool == false) {
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_CrashReporting)
            }
            if(args?["networkRequestEnabled"] as! Bool == false) {
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_NetworkRequestEvents)
            }
            if(args?["networkErrorRequestEnabled"] as! Bool == false) {
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_RequestErrorEvents)
            }
            if(args?["httpResponseBodyCaptureEnabled"] as! Bool == false) {
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_HttpResponseBodyCapture)
            }
            if(args?["webViewInstrumentation"] as! Bool == false) {
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_WebViewInstrumentation)
            }
            if(args?["interactionTracingEnabled"] as! Bool == false) {
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_DefaultInteractions)
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_InteractionTracing)
            }
            
            if(args?["fedRampEnabled"] as! Bool == true) {
                NewRelic.enableFeatures(NRMAFeatureFlags.NRFeatureFlag_FedRampEnabled)
            }
            
            if(args?["offlineStorageEnabled"] as! Bool == true) {
                NewRelic.enableFeatures(NRMAFeatureFlags.NRFeatureFlag_OfflineStorage)
            } else {
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_OfflineStorage)
            }

            if (args?["logLevel"] != nil) {
                
                let strToLogLevel = [
                    "ERROR": NRLogLevelError.rawValue,
                    "WARN": NRLogLevelWarning.rawValue,
                    "WARNING": NRLogLevelWarning.rawValue,
                    "INFO": NRLogLevelInfo.rawValue,
                    "VERBOSE": NRLogLevelVerbose.rawValue,
                    "AUDIT": NRLogLevelAudit.rawValue,
                    "DEBUG":NRLogLevelDebug.rawValue
                ]
                
                if let configLogLevel = args?["logLevel"] as? String, strToLogLevel[configLogLevel] != nil {
                    logLevel = strToLogLevel[configLogLevel] ?? logLevel
                }
            }
            
            if(args?["backgroundReportingEnabled"] as! Bool == true) {
                NewRelic.enableFeatures(NRMAFeatureFlags.NRFeatureFlag_BackgroundReporting)
            } else {
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_BackgroundReporting)
            }
            
            if(args?["distributedTracingEnabled"] as! Bool == true) {
                NewRelic.enableFeatures(NRMAFeatureFlags.NRFeatureFlag_DistributedTracing)
            } else {
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_DistributedTracing)
            }
            
            if(args?["newEventSystemEnabled"] as! Bool == true) {
                NewRelic.enableFeatures(NRMAFeatureFlags.NRFeatureFlag_NewEventSystem)
            } else {
                NewRelic.disableFeatures(NRMAFeatureFlags.NRFeatureFlag_NewEventSystem)
            }
            
            if(args?["loggingEnabled"] as! Bool == true) {
                NRLogger.setLogLevels(logLevel)
            }
            
            
            if args?["collectorAddress"] != nil {
                 if let configCollectorAddress = args?["collectorAddress"] as? String, !configCollectorAddress.isEmpty {
                             collectorAddress = configCollectorAddress
                 }
            }
                     
            if args?["crashCollectorAddress"] != nil {
                  if let configCrashCollectorAddress = args?["crashCollectorAddress"] as? String, !configCrashCollectorAddress.isEmpty {
                             crashCollectorAddress = configCrashCollectorAddress
                 }
            }
            
            NewRelic.setPlatform(NRMAApplicationPlatform.platform_Flutter)
            let selector = NSSelectorFromString("setPlatformVersion:")
            NewRelic.perform(selector, with:"1.2.6")
            
            if collectorAddress == nil && crashCollectorAddress == nil {
                NewRelic.start(withApplicationToken: applicationToken!)
            } else {
                NewRelic.start(withApplicationToken: applicationToken!,
                               andCollectorAddress: collectorAddress ?? "mobile-collector.newrelic.com",
                               andCrashCollectorAddress: crashCollectorAddress ?? "mobile-crash.newrelic.com")
            }
            // Flutter renders into a single opaque FlutterView, so the native
            // agent's own session-replay capture would only record blank frames.
            // Flutter forwards its own rrweb via recordSessionReplayEvents, so
            // suppress native capture (ingest-only). Set early, before /connect.
            if !NewrelicMobilePlugin.srGraftPoC {
                NewRelic.setSessionReplayExternalCaptureSource(true)
            }
            NewRelic.setAttribute("DartVersion", value:dartVersion!)
            
            result("Agent Started")
        case "getPlatformVersion":
            result("iOS " + UIDevice.current.systemVersion)
        case "setUserId":
            let userId = args?["userId"] as? String
            let userIsSet = NewRelic.setUserId(userId!)
            result(userIsSet)
        case "setAttribute":
            let name = args?["name"] as? String
            let value = args?["value"]

            let attributeIsSet = NewRelic.setAttribute(name!, value: value as Any)
            result(attributeIsSet)
        case "removeAttribute":
            let name = args?["name"] as? String

            let attributeIsRemoved = NewRelic.removeAttribute(name!)
            result(attributeIsRemoved)
        case "recordBreadcrumb":
            let name = args!["name"] as? String
            let eventAttributes = args?["eventAttributes"] as?[String : Any]

            let eventRecorded = NewRelic.recordBreadcrumb(name!, attributes: eventAttributes)
            result(eventRecorded)
        case "recordCustomEvent":
            let eventType = args!["eventType"] as? String
            let eventName = args!["eventName"] as? String
            let eventAttributes = args?["eventAttributes"] as? [String : Any]
            let eventRecorded = NewRelic.recordCustomEvent(eventType!, name: eventName!, attributes: eventAttributes)
            result(eventRecorded)
        case "startInteraction":
            let actionName = args!["actionName"] as? String
            
            let interactionId = NewRelic.startInteraction(withName: actionName)
            print("interactionId" + (interactionId ?? ""))
            result(interactionId)
        case "endInteraction":
            let interactionId = args!["interactionId"] as? String
            
            NewRelic.stopCurrentInteraction(interactionId)
            result("interaction Ended")
        case "setMaxEventBufferTime":
            let maxBufferTimeInSec = args!["maxBufferTimeInSec"] as? UInt32
            
            NewRelic.setMaxEventBufferTime(maxBufferTimeInSec ?? 60)
            result("maxBufferTimeInSec set")
        case "setMaxEventPoolSize":
            let maxSize = args!["maxSize"] as? UInt32
            
            NewRelic.setMaxEventPoolSize(maxSize ?? 1000)
            result("maxSize set")
        case "setMaxOfflineStorageSize":
            let megaBytes = args!["megaBytes"] as? UInt32
            
            NewRelic.setMaxOfflineStorageSize(megaBytes ?? 100)
            result("megaBytes set")
        case "recordError":
            let exceptionMessage = args!["exception"] as? String
            let reason = args!["reason"] as? String
            let fatal = args!["fatal"] as? Bool
            let stackTraceElements = args!["stackTraceElements"] as? [[String : Any]] ?? [[String : Any]]()
            let eventAttributes = args?["attributes"] as? [String : Any]
            
            var attributes: [String:Any] = [
                "name": exceptionMessage ?? "Exception name not found",
                "reason": reason ?? "Reason not found",
                "cause": reason ?? "Reason not found",
                "fatal": fatal ?? false,
                "stackTraceElements": stackTraceElements
            ]
            
            if let eventAttributes = eventAttributes {
                attributes.merge(eventAttributes) { (current, _) in current }
            }
            NewRelic.recordHandledException(withStackTrace: attributes)
            
            result("return")
            
        case "noticeDistributedTrace":
            
            result(NewRelic.generateDistributedTracingHeaders())
            
        case "addHTTPHeadersTrackingFor":
            
            let headers = args!["headers"] as! [String]
            NewRelic.addHTTPHeaderTracking(for: headers)
            result("headers added")
            
        case "getHTTPHeadersTrackingFor":

            result(NewRelic.httpHeadersAddedForTracking())
            
        case "noticeHttpTransaction":
            
            let url = args!["url"] as! String
            let httpMethod = args!["httpMethod"] as! String
            let statusCode = args!["statusCode"] as! Int
            let startTime = args!["startTime"] as! NSNumber
            let endTime = args!["endTime"] as! NSNumber
            let bytesSent = args!["bytesSent"] as! NSNumber
            let bytesReceived = args!["bytesReceived"] as! NSNumber
            let responseBody = args!["responseBody"] as! NSString
            let traceHeaders = args?["traceAttributes"] as? [String : Any] ?? [:]
            
            NewRelic.noticeNetworkRequest(for: URL.init(string: url), httpMethod: httpMethod, startTime: Double(truncating: startTime), endTime: Double(truncating: endTime), responseHeaders: nil, statusCode: statusCode, bytesSent: UInt(truncating: bytesSent), bytesReceived: UInt(truncating: bytesReceived), responseData: responseBody.data(using: String.Encoding.utf8.rawValue), traceHeaders: traceHeaders, andParams: nil)
            result(true)
            
        case "noticeNetworkFailure":
            
            let url = args!["url"] as! String
            let httpMethod = args!["httpMethod"] as! String
            let startTime = args!["startTime"] as! NSNumber
            let endTime = args!["endTime"] as! NSNumber
            let errorCode = args!["errorCode"] as! NSNumber
            
            
            
            NewRelic.noticeNetworkFailure(for: URL.init(string: url), httpMethod: httpMethod, startTime: Double(truncating: startTime), endTime: Double(truncating: endTime), andFailureCode: Int(truncating: errorCode))
            result(true)
            
        case "shutDown":
            
            NewRelic.shutdown();
            result("agent is shutDown")
        case "currentSessionId":
            result(NewRelic.currentSessionId())
        case "incrementAttribute":
            
            let name = args!["name"] as! String
            let value = args!["value"] as? NSNumber
            
            var isIncreased = false
            
            if(value == nil) {
                isIncreased = NewRelic.incrementAttribute(name)
            } else {
                isIncreased = NewRelic.incrementAttribute(name,value: value!)
            }
            
            result(isIncreased)
            
        case "recordMetric":
            
            let name = args!["name"] as! String
            let category = args!["category"] as! String
            let value = args!["value"] as! NSNumber?
            let countUnit = args!["countUnit"] as! String?
            let valueUnit = args!["valueUnit"] as! String?
            
            if(value != nil  && countUnit != nil && valueUnit != nil) {
                NewRelic.recordMetric(withName: name, category: category, value: value!, valueUnits: valueUnit,countUnits: countUnit)
            } else if (value != nil  && valueUnit != nil ) {
                NewRelic.recordMetric(withName: name, category: category, value: value!,valueUnits: valueUnit)
            }else if (value != nil  ) {
                NewRelic.recordMetric(withName: name, category: category, value: value!)
            } else {
                NewRelic.recordMetric(withName: name, category: category)
            }
            
            result("Recorded Metrics")
            
        case "logAttributes":
            let attributes = args?["attributes"] as? [String : Any] ?? [:]
            
            NewRelic.logAttributes(attributes)
            result("log recorded")

        case "crashNow":

           let name = args!["name"] as? String

            NewRelic.crashNow(name)
            result("Crash triggered")
        case "recordSessionReplayEvents":
            let eventsJSON = args?["eventsJSON"] as? String ?? ""
            if NewrelicMobilePlugin.srGraftPoC {
                graftCalls += 1
                guard let view = flutterView else {
                    if graftCalls <= 3 || graftCalls % 30 == 0 {
                        NSLog("🧪[GRAFT-POC] plugin: no FlutterView (viewController=\(String(describing: registrar?.viewController))) call #\(graftCalls)")
                    }
                    result(false)
                    return
                }
                // Looked up at runtime so the plugin also builds against agent branches
                // without the graft API (e.g. the native error-buffer PoC).
                var accepted = false
                let graftSelector = NSSelectorFromString("recordSessionReplayEvents:forView:")
                if let method = class_getClassMethod(NewRelic.self, graftSelector) {
                    typealias GraftFn = @convention(c) (AnyClass, Selector, NSString, UIView) -> Bool
                    let fn = unsafeBitCast(method_getImplementation(method), to: GraftFn.self)
                    accepted = fn(NewRelic.self, graftSelector, eventsJSON as NSString, view)
                }
                // Native capture normally starts on /connect. If it hasn't (seen on staging
                // when /connect returns no session-replay config), start it in the
                // config-derived mode via the Option C setter, at most every 10 s.
                if NewrelicMobilePlugin.srGraftKickNative, !accepted, Date().timeIntervalSince(lastGraftKick) > 10 {
                    lastGraftKick = Date()
                    NSLog("🧪[GRAFT-POC] plugin: native not recording — starting it")
                    NewRelic.setSessionReplayExternalCaptureSource(false)
                }
                if graftCalls <= 3 || graftCalls % 30 == 0 {
                    NSLog("🧪[GRAFT-POC] plugin: call #\(graftCalls) view=\(type(of: view)) accepted=\(accepted) bytes=\(eventsJSON.utf8.count)")
                }
                result(accepted)
            } else {
                result(NewRelic.recordSessionReplayEvents(eventsJSON))
            }
        case "getSessionReplayConfiguration":
            result(NewRelic.sessionReplayConfiguration())
        // EXPERIMENTAL, test-only (2026-09-29): Option C PoC for the hybrid-app
        // gap — see SESSION_REPLAY_NATIVE_ROADMAP.md §10. Exposes the existing
        // externalCaptureSource setter dynamically (normally set once, true, at
        // startAgent) plus the agent's public manual recordReplay/pauseReplay
        // APIs, so the example app's debug harness can drive the capture-source
        // handoff and observe what actually happens. Not documented/shipped.
        case "setSessionReplayExternalCaptureSource":
            let external = args?["external"] as? Bool ?? false
            NewRelic.setSessionReplayExternalCaptureSource(external)
            result(true)
        case "recordReplay":
            result(NewRelic.recordReplay())
        case "pauseReplay":
            result(NewRelic.pauseReplay())
        // EXPERIMENTAL, test-only (Option C Phase 2): lets Dart tell "a native
        // screen covers Flutter" (app still active) from "app backgrounded".
        case "isAppInForeground":
            result(UIApplication.shared.applicationState != .background)
        default:
            result(FlutterMethodNotImplemented)
            
            
            
        }
        
    }
}
