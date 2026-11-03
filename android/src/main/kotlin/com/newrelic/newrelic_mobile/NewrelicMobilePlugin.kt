/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

package com.newrelic.newrelic_mobile

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.NonNull
import com.newrelic.agent.android.AgentConfiguration
import com.newrelic.agent.android.ApplicationFramework
import com.newrelic.agent.android.FeatureFlag
import com.newrelic.agent.android.HttpHeaders
import com.newrelic.agent.android.NewRelic
import com.newrelic.agent.android.harvest.Harvest
import com.newrelic.agent.android.harvest.HarvestLifecycleAware
import com.newrelic.agent.android.sessionReplay.SessionReplay
import com.newrelic.agent.android.sessionReplay.SessionReplayMode
import com.newrelic.agent.android.sessionReplay.SessionReplayModeManager
import com.newrelic.agent.android.logging.AgentLog
import com.newrelic.agent.android.logging.LogLevel
import com.newrelic.agent.android.metric.MetricUnit
import com.newrelic.agent.android.stats.StatsEngine
import com.newrelic.agent.android.util.NetworkFailure
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result


/** NewrelicMobilePlugin */
class NewrelicMobilePlugin : FlutterPlugin, MethodCallHandler {
    /// The MethodChannel that will the communication between Flutter and native Android
    ///
    /// This local reference serves to register the plugin with the Flutter Engine and unregister it
    /// when the Flutter Engine is detached from the Activity
    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private var sessionReplayListenerRegistered = false
    companion object {
        private const val AGENT_VERSION = "1.2.6"

        // EXPERIMENTAL, test-only (Option C Phase 2): started-activity count, kept
        // synchronously (the agent's ApplicationStateMonitor updates on an
        // executor, so it can lag Flutter's lifecycle). Registered once per
        // process, since every Flutter engine attaches its own plugin instance.
        private val startedActivities = java.util.concurrent.atomic.AtomicInteger(0)
        private var activityCounterRegistered = false

        private fun registerActivityCounter(context: Context) {
            val application = context as? android.app.Application ?: return
            if (activityCounterRegistered) return
            activityCounterRegistered = true
            application.registerActivityLifecycleCallbacks(object : android.app.Application.ActivityLifecycleCallbacks {
                override fun onActivityStarted(activity: android.app.Activity) {
                    startedActivities.incrementAndGet()
                }
                override fun onActivityStopped(activity: android.app.Activity) {
                    startedActivities.decrementAndGet()
                }
                override fun onActivityCreated(activity: android.app.Activity, state: android.os.Bundle?) {}
                override fun onActivityResumed(activity: android.app.Activity) {}
                override fun onActivityPaused(activity: android.app.Activity) {}
                override fun onActivitySaveInstanceState(activity: android.app.Activity, state: android.os.Bundle) {}
                override fun onActivityDestroyed(activity: android.app.Activity) {}
            })
        }
    }
    override fun onAttachedToEngine(@NonNull flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "newrelic_mobile")
        channel.setMethodCallHandler(this)
        context = flutterPluginBinding.applicationContext
        registerActivityCounter(context)
    }

    override fun onMethodCall(@NonNull call: MethodCall, @NonNull result: Result) =
        when (call.method) {
            "getPlatformVersion" -> {
                result.success("Android ${Build.VERSION.RELEASE}")
            }

            "startAgent" -> {

                val applicationToken: String? = call.argument("applicationToken")
                val dartVersion: String? = call.argument("dartVersion")
                val loggingEnabled: Boolean? = call.argument("loggingEnabled")
                val logLevel: String? = call.argument("logLevel")



                if (call.argument<Boolean>("analyticsEventEnabled") as Boolean) {
                    NewRelic.enableFeature(FeatureFlag.AnalyticsEvents)
                } else {
                    NewRelic.disableFeature(FeatureFlag.AnalyticsEvents)
                }

                if (call.argument<Boolean>("networkRequestEnabled") as Boolean) {
                    NewRelic.enableFeature(FeatureFlag.NetworkRequests)
                } else {
                    NewRelic.disableFeature(FeatureFlag.NetworkRequests)
                }
                if (call.argument<Boolean>("networkErrorRequestEnabled") as Boolean) {
                    NewRelic.enableFeature(FeatureFlag.NetworkErrorRequests)
                } else {
                    NewRelic.disableFeature(FeatureFlag.NetworkErrorRequests)
                }

                if (call.argument<Boolean>("httpResponseBodyCaptureEnabled") as Boolean) {
                    NewRelic.enableFeature(FeatureFlag.HttpResponseBodyCapture)
                } else {
                    NewRelic.disableFeature(FeatureFlag.HttpResponseBodyCapture)
                }

                if (call.argument<Boolean>("crashReportingEnabled") as Boolean) {
                    NewRelic.enableFeature(FeatureFlag.CrashReporting)
                } else {
                    NewRelic.disableFeature(FeatureFlag.CrashReporting)
                }

                if (call.argument<Boolean>("interactionTracingEnabled") as Boolean) {
                    NewRelic.enableFeature(FeatureFlag.InteractionTracing)
                    NewRelic.enableFeature(FeatureFlag.DefaultInteractions)

                } else {
                    NewRelic.disableFeature(FeatureFlag.InteractionTracing)
                    NewRelic.disableFeature(FeatureFlag.DefaultInteractions)

                }

                if (call.argument<Boolean>("fedRampEnabled") as Boolean) {
                    NewRelic.enableFeature(FeatureFlag.FedRampEnabled)
                } else {
                    NewRelic.disableFeature(FeatureFlag.FedRampEnabled)
                }

                if (call.argument<Boolean>("backgroundReportingEnabled") as Boolean) {
                    NewRelic.enableFeature(FeatureFlag.BackgroundReporting)
                } else {
                    NewRelic.disableFeature(FeatureFlag.BackgroundReporting)
                }

                if (call.argument<Boolean>("offlineStorageEnabled") as Boolean) {
                    NewRelic.enableFeature(FeatureFlag.OfflineStorage)
                } else {
                    NewRelic.disableFeature(FeatureFlag.OfflineStorage)
                }

                // Flutter renders into a single opaque view, so the native agent's own
                // session-replay capture would only record blank frames. Flutter forwards
                // its own rrweb via recordSessionReplayEvents; suppress native capture.
                // Set before start() so native capture never initializes.
                NewRelic.setSessionReplayExternalCaptureSource(true)

                val useDefaultCollectorAddress =
                    call.argument<String>("collectorAddress") == null ||
                            (call.argument<String>("collectorAddress") as String).isEmpty()
                val useDefaultCrashCollectorAddress =
                    call.argument<String>("crashCollectorAddress") == null ||
                            (call.argument<String>("crashCollectorAddress") as String).isEmpty()

                if (useDefaultCollectorAddress && useDefaultCrashCollectorAddress) {
                    NewRelic.withApplicationToken(
                        applicationToken
                    ).withLoggingEnabled(loggingEnabled!!)
                        .withLogLevel(LogLevel.valueOf(logLevel ?: "WARN").ordinal)
                        .withApplicationFramework(ApplicationFramework.Flutter, AGENT_VERSION)
                        .start(context)
                } else {

                    val collectorAddress =
                        if (useDefaultCollectorAddress) "mobile-collector.newrelic.com" else (call.argument<String>(
                            "collectorAddress"
                        ) as String);
                    val crashCollectorAddress =
                        if (useDefaultCrashCollectorAddress) "mobile-crash.newrelic.com" else (call.argument<String>(
                            "crashCollectorAddress"
                        ) as String);
                    NewRelic.withApplicationToken(applicationToken)
                        .withApplicationFramework(ApplicationFramework.Flutter, AGENT_VERSION)
                        .withLoggingEnabled(loggingEnabled!!)
                        .withLogLevel(LogLevel.valueOf(logLevel!!).ordinal)
                        .usingCollectorAddress(collectorAddress)
                        .usingCrashCollectorAddress(crashCollectorAddress)
                        .start(context)

                }


                NewRelic.setAttribute("DartVersion", dartVersion)
                StatsEngine.get().inc("Supportability/Mobile/Android/Flutter/Agent/$AGENT_VERSION")

                // Forward native session restarts to Dart so session replay can re-emit
                // a fresh FullSnapshot for the new session. HarvestLifecycleAware fires on
                // the harvest thread; hop to the main thread for the method channel.
                if (!sessionReplayListenerRegistered) {
                    sessionReplayListenerRegistered = true
                    val mainHandler = Handler(Looper.getMainLooper())
                    Harvest.addHarvestListener(object : HarvestLifecycleAware {
                        override fun onSessionRestarted() {
                            mainHandler.post {
                                channel.invokeMethod("onSessionReplaySessionReset", null)
                            }
                        }
                    })
                    // POC (2026-10-08, config push): forward every native SR config/mode change
                    // to Dart with the resolved config attached. Not reviewed.
                    SessionReplay.addConfigListener {
                        mainHandler.post {
                            channel.invokeMethod(
                                "onSessionReplayConfigResolved",
                                buildSessionReplayConfiguration()
                            )
                        }
                    }
                }

                result.success("Agent Started")
            }

            "setUserId" -> {
                val userId: String? = call.argument("userId")
                val userIsSet = NewRelic.setUserId(userId)
                result.success(userIsSet)
            }

            "setAttribute" -> {
                val name: String? = call.argument("name")
                val value: Any? = call.argument("value")

                var attributeIsSet = false
                when (value) {
                    is String -> {
                        attributeIsSet = NewRelic.setAttribute(name, value)
                    }

                    is Double -> {
                        attributeIsSet = NewRelic.setAttribute(name, value)
                    }

                    is Boolean -> {
                        attributeIsSet = NewRelic.setAttribute(name, value)
                    }
                }
                result.success(attributeIsSet)
            }

            "removeAttribute" -> {
                val name: String? = call.argument("name")
                val attributeIsRemoved = NewRelic.removeAttribute(name)
                result.success(attributeIsRemoved)
            }

            "recordBreadcrumb" -> {
                val name: String? = call.argument("name")
                val eventAttributes: HashMap<String, Any>? = call.argument("eventAttributes")

                val eventRecorded = NewRelic.recordBreadcrumb(name, eventAttributes)
                result.success(eventRecorded)
            }

            "recordCustomEvent" -> {
                val eventType: String? = call.argument("eventType")
                val eventName: String? = call.argument("eventName")
                val eventAttributes: HashMap<String, Any>? = call.argument("eventAttributes")

                if (eventAttributes == null) {
                    val eventRecorded = NewRelic.recordCustomEvent(eventType, eventName, null)
                    result.success(eventRecorded)
                } else {
                    val copyOfEventAttributes = eventAttributes.clone() as HashMap<*, *>
                    for (key in copyOfEventAttributes.keys) {
                        val value = copyOfEventAttributes[key]
                        if (value is HashMap<*, *>) {
                            for (k in value.keys) {
                                value[k]?.let { eventAttributes.put(k as String, it) }
                            }
                            eventAttributes.remove(key)
                        }
                    }
                    val eventRecorded =
                        NewRelic.recordCustomEvent(eventType, eventName, eventAttributes)
                    result.success(eventRecorded)
                }
            }

            "startInteraction" -> {
                val actionName: String? = call.argument("actionName")

                val interactionId = NewRelic.startInteraction(actionName)
                result.success(interactionId)
            }

            "endInteraction" -> {
                val interactionId: String? = call.argument("interactionId")

                NewRelic.endInteraction(interactionId)
                result.success("interaction Ended")
            }

            "setInteractionName" -> {
                val interactionName: String? = call.argument("interactionName")

                NewRelic.setInteractionName(interactionName)
                result.success("interaction Recorded")
            }

            "recordError" -> {

                val exceptionMessage: String? = call.argument("exception")
                val reason: String? = call.argument("reason")
                val fatal: Boolean? = call.argument("fatal")
                val attributes: HashMap<String, Any>? = call.argument("attributes")

                val exceptionAttributes: MutableMap<String, Any?> = mutableMapOf()
                exceptionAttributes["reason"] = reason
                exceptionAttributes["isFatal"] = fatal
                if (attributes != null) {
                    exceptionAttributes.putAll(attributes)
                }

                val exception = FlutterError(exceptionMessage)

                val elements: MutableList<StackTraceElement> = ArrayList()
                val errorElements: List<Map<String, String>>? =
                    call.argument("stackTraceElements")

                if (errorElements != null) {
                    for (errorElement in errorElements) {
                        val stackTraceElement = generateStackTraceElement(errorElement)
                        if (stackTraceElement != null) {
                            elements.add(stackTraceElement)
                        }
                    }
                }
                exception.stackTrace = elements.toTypedArray()
                val bool = NewRelic.recordHandledException(exception, exceptionAttributes)
                result.success(bool)
            }

            "noticeHttpTransaction" -> {

                val url: String = call.argument("url")!!
                val httpMethod: String = call.argument("httpMethod")!!
                val statusCode: Int = call.argument("statusCode")!!
                val startTime: Long = call.argument("startTime")!!
                val endTime: Long = call.argument("endTime")!!
                val bytesSent: Long = call.argument("bytesSent")!!
                val bytesReceived: Long = call.argument("bytesReceived")!!
                val responseBody: String? = call.argument("responseBody")!!
                val traceAttributes: HashMap<String, Any>? = call.argument("traceAttributes")
                val params: HashMap<String, String>? = call.argument("params")


                NewRelic.noticeHttpTransaction(
                    url,
                    httpMethod,
                    statusCode,
                    startTime,
                    endTime,
                    bytesSent,
                    bytesReceived,
                    responseBody,
                    params,
                    null,
                    traceAttributes
                )
                result.success("Http Transaction Recorded")

            }

            "noticeNetworkFailure" -> {

                val url: String = call.argument("url")!!
                val httpMethod: String = call.argument("httpMethod")!!
                val startTime: Long = call.argument("startTime")!!
                val endTime: Long = call.argument("endTime")!!
                val errorCode: Int = call.argument("errorCode")!!

                val nf = NetworkFailure.fromErrorCode(errorCode)

                NewRelic.noticeNetworkFailure(
                    url,
                    httpMethod,
                    startTime,
                    endTime,
                    nf
                )
                result.success("Network Failure Recorded")

            }

            "noticeDistributedTrace" -> {

                val traceContext = NewRelic.noticeDistributedTrace(null)

                val traceAttributes = HashMap<String, Any>()

                traceAttributes.putAll(traceContext.asTraceAttributes())

                for (header in traceContext.headers) {
                    traceAttributes[header.headerName] = header.headerValue
                }
                result.success(traceAttributes)
            }

            "setMaxEventBufferTime" -> {
                val maxBufferTimeInSec: Int? = call.argument("maxBufferTimeInSec")

                if (maxBufferTimeInSec != null) {
                    NewRelic.setMaxEventBufferTime(maxBufferTimeInSec)
                }
                result.success("MaxEvent BufferTime set")
            }

            "setMaxEventPoolSize" -> {
                val maxSize: Int? = call.argument("maxSize")

                if (maxSize != null) {
                    NewRelic.setMaxEventPoolSize(maxSize)
                }
                result.success("maxSize set")

            }

            "setMaxOfflineStorageSize" -> {
                val megaBytes: Int? = call.argument("megaBytes")

                if (megaBytes != null) {
                    NewRelic.setMaxOfflineStorageSize(megaBytes)
                }
                result.success("megaBytes set")

            }

            "incrementAttribute" -> {
                val name: String = call.argument("name")!!
                val value: Double? = call.argument("value")

                val isIncreased: Boolean = if (value != null) {
                    NewRelic.incrementAttribute(name, value)
                } else {
                    NewRelic.incrementAttribute(name)
                }
                result.success(isIncreased)

            }

            "recordMetric" -> {
                val name: String = call.argument("name")!!
                val category: String = call.argument("category")!!
                val value: Double? = call.argument("value") as Double?
                val countUnit: String? = call.argument("countUnit") as String?
                val valueUnit: String? = call.argument("valueUnit") as String?


                value?.let {
                    NewRelic.recordMetric(name, category,
                        1, it, 0.0,
                        countUnit?.let { it2 -> MetricUnit.valueOf(it2) },
                        valueUnit?.let { it3 -> MetricUnit.valueOf(it3) })
                } ?: run {
                    NewRelic.recordMetric(name, category)
                }
                result.success("Recorded Metric")

            }

            "shutDown" -> {
                NewRelic.shutdown()
                result.success("agent is shutDown")
            }

            "currentSessionId" -> {
                result.success(NewRelic.currentSessionId())
            }

            "addHTTPHeadersTrackingFor" -> {
                val headers: ArrayList<String>? = call.argument("headers") as ArrayList<String>?
                result.success(NewRelic.addHTTPHeadersTrackingFor(headers))
            }

            "getHTTPHeadersTrackingFor" -> {
                result.success(HttpHeaders.getInstance().httpHeaders.toList())
            }
            "logAttributes" -> {
                val attributes: HashMap<String, Any>? = call.argument("attributes")
                NewRelic.logAttributes(attributes)
                result.success("Recorded Log")
            }
            "crashNow" -> {
                val name: String? = call.argument("name")
                Looper.myLooper()?.let {
                    Handler(it)
                        .postDelayed(
                            {
                                throw RuntimeException(name)
                            },
                            50
                        )
                }
                result.success("Crash Recorded")
            }

            "recordSessionReplayEvents" -> {
                val eventsJSON: String? = call.argument("eventsJSON")
                result.success(NewRelic.recordSessionReplayEvents(eventsJSON ?: ""))
            }

            "getSessionReplayConfiguration" -> {
                result.success(buildSessionReplayConfiguration())
            }

            // EXPERIMENTAL, test-only (2026-09-29): Option C PoC for the
            // hybrid-app gap — see SESSION_REPLAY_NATIVE_ROADMAP.md §10.
            // Exposes the existing externalCaptureSource setter dynamically
            // (normally set once, true, at startAgent) plus the agent's
            // public manual recordReplay/pauseReplay APIs, so the example
            // app's debug harness can drive the capture-source handoff and
            // observe what actually happens. Not documented/shipped.
            "setSessionReplayExternalCaptureSource" -> {
                val external: Boolean = call.argument("external") ?: false
                NewRelic.setSessionReplayExternalCaptureSource(external)
                result.success(true)
            }

            "recordReplay" -> {
                result.success(NewRelic.recordReplay())
            }

            "pauseReplay" -> {
                result.success(NewRelic.pauseReplay())
            }

            // EXPERIMENTAL, test-only (Option C Phase 2): lets Dart tell "a native
            // screen covers Flutter" (an activity is still started) from "app
            // backgrounded" (none are).
            "isAppInForeground" -> {
                result.success(startedActivities.get() > 0)
            }

            else -> {
                result.notImplemented()
            }
        }

    /**
     * Builds the resolved session-replay configuration map the Dart side consumes
     * (see config_source.dart `fromNative`). recordingMode is gated on `enabled`
     * first, then the effective mode from SessionReplayModeManager (off/error/full).
     * Fail-closed to {enabled=false, recordingMode="off"} pre-/connect or on error.
     */
    private fun buildSessionReplayConfiguration(): Map<String, Any> {
        return try {
            val config = AgentConfiguration.getInstance().sessionReplayConfiguration
            val modeManager = SessionReplayModeManager.getInstance()
            val recordingMode = when {
                config == null || !config.isEnabled -> "off"
                modeManager == null -> "off"
                else -> when (modeManager.currentMode) {
                    SessionReplayMode.FULL -> "full"
                    SessionReplayMode.ERROR -> "error"
                    else -> "off"
                }
            }
            val modeStr = if ((config?.mode ?: "").lowercase() == "default") "default" else "custom"
            mapOf(
                "enabled" to (config?.isEnabled ?: false),
                "mode" to modeStr,
                "recordingMode" to recordingMode,
                "samplingRate" to (config?.samplingRate ?: 0.0),
                "errorSamplingRate" to (config?.errorSamplingRate ?: 0.0),
                "maskApplicationText" to (config?.isMaskApplicationText ?: true),
                "maskUserInputText" to (config?.isMaskUserInputText ?: true),
                "maskAllImages" to (config?.isMaskAllImages ?: true),
                "maskAllUserTouches" to (config?.isMaskAllUserTouches ?: false),
                "maskedClasses" to (config?.maskedViewClasses?.toList() ?: emptyList<String>()),
                "unmaskedClasses" to (config?.unmaskedViewClasses?.toList() ?: emptyList<String>()),
                "maskedKeys" to (config?.maskedViewTags?.toList() ?: emptyList<String>()),
                "unmaskedKeys" to (config?.unmaskedViewTags?.toList() ?: emptyList<String>())
            )
        } catch (e: Exception) {
            NewRelic.recordHandledException(e)
            mapOf("enabled" to false, "recordingMode" to "off")
        }
    }

    private fun generateStackTraceElement(errorElement: Map<String, String>): StackTraceElement? {
        return try {
            val fileName = errorElement["file"]
            val lineNumber: String? = errorElement["line"]
            val className = errorElement["class"]
            val methodName = errorElement["method"]
            lineNumber?.let {
                StackTraceElement(
                    className ?: "",
                    methodName,
                    fileName, it.toInt()
                )
            }
        } catch (e: Exception) {
            NewRelic.recordHandledException(e)
            null
        }
    }


    override fun onDetachedFromEngine(@NonNull binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }
}


