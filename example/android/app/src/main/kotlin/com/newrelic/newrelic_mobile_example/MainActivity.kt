/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

package com.newrelic.newrelic_mobile_example

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.View
import android.widget.TextView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

class MainActivity : FlutterActivity() {
    // TEST-ONLY (2026-09-29, hybrid-app Option C PoC + detection probe — revert
    // before merge): launches native screens standing in for a hybrid/add-to-app
    // app, registers a native PlatformView, and logs activity lifecycle.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        HybridProbe.observeActivities(application)
        flutterEngine.platformViewsController.registry
            .registerViewFactory("hybrid_poc_native_view", ProbeNativeViewFactory())
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hybrid_poc")
            .setMethodCallHandler { call, result ->
                val seconds: Int = call.argument("seconds") ?: 8
                when (call.method) {
                    "presentNativeScreen" -> {
                        val partial = call.argument<String>("style") == "partial"
                        val screen = if (partial) PartialNativeScreenActivity::class.java
                            else NativeScreenActivity::class.java
                        launch(screen, seconds, result)
                    }
                    "presentEmbeddedFlutter" ->
                        launch(EmbeddedFlutterActivity::class.java, seconds, result)
                    "waitForNativeScreenDismissed" -> {
                        HybridProbe.onFinished = { result.success(true) }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun launch(screen: Class<*>, seconds: Int, result: MethodChannel.Result) {
        HybridProbe.onResumed = { result.success(true) }
        startActivity(
            Intent(this, screen)
                .putExtra(HybridProbe.EXTRA_SECONDS, seconds)
        )
        // No transition, so capture never sees a half-covered frame.
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }
}

/** TEST-ONLY (2026-09-29): shared probe state and lifecycle logging. */
object HybridProbe {
    const val EXTRA_SECONDS = "seconds"
    var onResumed: (() -> Unit)? = null
    var onFinished: (() -> Unit)? = null
    private var observing = false

    fun log(message: String) {
        Log.e("HybridProbe", "$message @${System.currentTimeMillis()}")
    }

    fun observeActivities(application: Application) {
        if (observing) return
        observing = true
        application.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            private fun log(activity: Activity, event: String) =
                log("android-activity ${activity.javaClass.simpleName} $event")
            override fun onActivityCreated(activity: Activity, state: Bundle?) = log(activity, "created")
            override fun onActivityStarted(activity: Activity) = log(activity, "started")
            override fun onActivityResumed(activity: Activity) = log(activity, "resumed")
            override fun onActivityPaused(activity: Activity) = log(activity, "paused")
            override fun onActivityStopped(activity: Activity) = log(activity, "stopped")
            override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) = log(activity, "destroyed")
        })
    }

    fun resumed() {
        onResumed?.invoke()
        onResumed = null
    }

    fun finished() {
        onFinished?.invoke()
        onFinished = null
    }
}

/** S3: a native Android view embedded in a Flutter screen as a PlatformView. */
private class ProbeNativeViewFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView = ProbeNativeView(context)
}

private class ProbeNativeView(context: Context) : PlatformView {
    private val handler = Handler(Looper.getMainLooper())
    private var ticks = 0
    private val label = TextView(context).apply {
        text = "PlatformView (Android) tick 0"
        textSize = 20f
        gravity = Gravity.CENTER
        setBackgroundColor(Color.rgb(0x5A, 0xC8, 0xD8))
    }
    private val tick = object : Runnable {
        override fun run() {
            ticks++
            label.text = "PlatformView (Android) tick $ticks"
            handler.postDelayed(this, 1000)
        }
    }

    init {
        handler.postDelayed(tick, 1000)
    }

    override fun getView(): View = label

    override fun dispose() {
        handler.removeCallbacks(tick)
    }
}
