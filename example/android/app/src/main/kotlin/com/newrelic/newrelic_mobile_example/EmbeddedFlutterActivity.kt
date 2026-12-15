/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

package com.newrelic.newrelic_mobile_example

import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.fragment.app.FragmentActivity
import io.flutter.embedding.android.FlutterFragment

/**
 * TEST-ONLY (2026-09-29, hybrid-app detection probe — revert before merge):
 * a native screen whose bottom half is a FlutterFragment on a second engine
 * (running `embeddedMain`), standing in for Flutter embedded inside part of a
 * native screen. Finishes itself after the requested number of seconds.
 */
class EmbeddedFlutterActivity : FragmentActivity() {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var counter: TextView
    private var ticks = 0
    private var seconds = 8

    private val tick = object : Runnable {
        override fun run() {
            ticks++
            counter.text = "Native tick $ticks"
            if (ticks >= seconds) finish() else handler.postDelayed(this, 1000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        seconds = intent.getIntExtra(HybridProbe.EXTRA_SECONDS, 8)

        counter = TextView(this).apply {
            text = "Native tick 0"
            textSize = 30f
            gravity = Gravity.CENTER
        }
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.rgb(0x5A, 0xC8, 0xD8))
            addView(TextView(this@EmbeddedFlutterActivity).apply {
                text = "Native screen + embedded Flutter"
                textSize = 20f
                gravity = Gravity.CENTER
            })
            addView(counter)
        }
        val flutterContainer = FrameLayout(this).apply { id = View.generateViewId() }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(header, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
            addView(flutterContainer, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        })

        if (savedInstanceState == null) {
            supportFragmentManager.beginTransaction()
                .add(flutterContainer.id, FlutterFragment.withNewEngine().dartEntrypoint("embeddedMain").build<FlutterFragment>())
                .commit()
        }
    }

    override fun onResume() {
        super.onResume()
        HybridProbe.resumed()
        handler.postDelayed(tick, 1000)
    }

    override fun onDestroy() {
        super.onDestroy()
        handler.removeCallbacks(tick)
        HybridProbe.finished()
    }
}
