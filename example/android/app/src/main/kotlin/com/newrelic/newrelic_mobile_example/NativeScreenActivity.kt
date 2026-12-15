/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

package com.newrelic.newrelic_mobile_example

import android.app.Activity
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

/**
 * TEST-ONLY (2026-09-29, hybrid-app Option C PoC + detection probe — revert
 * before merge): a plain Android screen (no Flutter) launched over
 * MainActivity. A counter ticks every second; it finishes itself after the
 * requested number of seconds. [PartialNativeScreenActivity] is the same
 * screen with a dialog theme declared in the manifest, so MainActivity stays
 * visible behind it (Android reads translucency from the manifest theme, not
 * from setTheme at runtime).
 */
open class NativeScreenActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var counter: TextView
    private var ticks = 0
    private var seconds = 8

    private val tick = object : Runnable {
        override fun run() {
            ticks++
            counter.text = "Native tick $ticks"
            if (ticks >= seconds) close() else handler.postDelayed(this, 1000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        val partial = this is PartialNativeScreenActivity
        super.onCreate(savedInstanceState)
        seconds = intent.getIntExtra(HybridProbe.EXTRA_SECONDS, 8)

        val title = TextView(this).apply {
            text = if (partial) "Partial native screen (dialog)" else "Native screen (Android views, no Flutter)"
            textSize = 20f
            gravity = Gravity.CENTER
        }
        counter = TextView(this).apply {
            text = "Native tick 0"
            textSize = 36f
            gravity = Gravity.CENTER
        }
        val back = Button(this).apply {
            text = "Back to Flutter"
            setOnClickListener { close() }
        }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(48, 48, 48, 48)
            setBackgroundColor(Color.rgb(0x5A, 0xC8, 0xD8))
            addView(title)
            addView(counter)
            addView(back)
        })
        if (partial) {
            val metrics = resources.displayMetrics
            window.setLayout((metrics.widthPixels * 0.9).toInt(), ViewGroup.LayoutParams.WRAP_CONTENT)
        }
    }

    override fun onResume() {
        super.onResume()
        HybridProbe.resumed()
        handler.postDelayed(tick, 1000)
    }

    private fun close() {
        handler.removeCallbacks(tick)
        finish()
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }

    override fun onDestroy() {
        super.onDestroy()
        handler.removeCallbacks(tick)
        HybridProbe.finished()
    }
}

/** S2: [NativeScreenActivity] with a manifest dialog theme (MainActivity stays visible). */
class PartialNativeScreenActivity : NativeScreenActivity()
