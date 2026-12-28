package com.capable.vibe_hub

import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.TextUtils
import android.view.*
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.hypot

/**
 * Companion draggable floating subtitle & info window for Jarvis.
 *
 * Uses FLAG_LAYOUT_NO_LIMITS so it can be dragged freely anywhere on screen,
 * including past screen edges, while keeping a small handle reachable.
 */
class JarvisCaptionOverlay(
    private val context: Context,
    private val onOpenJarvis: () -> Unit,
) {
    private val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
    private val handler = Handler(Looper.getMainLooper())
    private val prefs = context.getSharedPreferences("vibe_floating_ball", Context.MODE_PRIVATE)
    private val density = context.resources.displayMetrics.density
    private val touchSlop = (ViewConfiguration.get(context).scaledTouchSlop * 1.1f).coerceAtLeast(dp(8).toFloat())

    private var rootView: LinearLayout? = null
    private var dotView: View? = null
    private var statusTv: TextView? = null
    private var userTv: TextView? = null
    private var bodyTv: TextView? = null
    private var bgDrawable: GradientDrawable? = null

    private var windowEnabled = true
    private var windowPinned = false
    private var dismissedManually = false

    private var status = "待命"
    private var listening = false
    private var speaking = false
    private var busy = false
    private var partial = ""
    private var heard = ""
    private var reply = ""
    private var feedback = ""

    private val winWidth = dp(248)
    private val params = WindowManager.LayoutParams(
        winWidth,
        WindowManager.LayoutParams.WRAP_CONTENT,
        overlayType(),
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
        PixelFormat.TRANSLUCENT,
    ).apply {
        gravity = Gravity.TOP or Gravity.START
        x = dp(16)
        y = dp(120)
    }

    private val autoHideRunnable = Runnable {
        if (!windowPinned && !isCurrentlyActive()) {
            detach()
        }
    }

    fun applySettings() {
        windowEnabled = prefs.getBoolean("jarvisWindowEnabled", true)
        windowPinned = prefs.getBoolean("jarvisWindowPinned", false)
        if (!windowEnabled) {
            dismissedManually = false
            handler.removeCallbacks(autoHideRunnable)
            detach()
            return
        }
        if (windowPinned) {
            dismissedManually = false
            handler.removeCallbacks(autoHideRunnable)
            ensureAttached()
            render()
        } else if (!isCurrentlyActive()) {
            scheduleAutoHide(2500L)
        }
    }

    fun resetPosition() {
        prefs.edit().remove("jarvisWinX").remove("jarvisWinY").apply()
        restorePosition()
        rootView?.let { runCatching { wm.updateViewLayout(it, params) } }
    }

    fun updateState(state: Map<*, *>) {
        status = state["status"]?.toString().orEmpty().ifEmpty { "待命" }
        listening = state["listening"] == true
        speaking = state["speaking"] == true
        busy = state["busy"] == true
        partial = state["partial"]?.toString().orEmpty().trim()
        heard = state["heard"]?.toString().orEmpty().trim()
        reply = state["reply"]?.toString().orEmpty().trim()
        feedback = state["feedback"]?.toString().orEmpty().trim()

        if (!windowEnabled) {
            detach()
            return
        }

        val activeNow = isCurrentlyActive()
        if (activeNow) {
            dismissedManually = false
            handler.removeCallbacks(autoHideRunnable)
            ensureAttached()
            render()
        } else if (windowPinned && !dismissedManually) {
            handler.removeCallbacks(autoHideRunnable)
            ensureAttached()
            render()
        } else if (rootView != null) {
            render()
            scheduleAutoHide(5500L)
        }
    }

    fun show() {
        applySettings()
    }

    fun hide() {
        handler.removeCallbacks(autoHideRunnable)
        detach()
    }

    private fun isCurrentlyActive(): Boolean =
        listening || speaking || busy || partial.isNotEmpty()

    private fun scheduleAutoHide(delayMs: Long) {
        handler.removeCallbacks(autoHideRunnable)
        handler.postDelayed(autoHideRunnable, delayMs)
    }

    private fun ensureAttached() {
        if (!Settings.canDrawOverlays(context)) {
            detach()
            return
        }
        if (rootView != null) return
        restorePosition()

        val bg = GradientDrawable().apply {
            setColor(Color.argb(232, 14, 16, 22))
            cornerRadius = dp(14).toFloat()
            setStroke(dp(1), Color.rgb(45, 52, 66))
        }
        bgDrawable = bg

        val root = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            background = bg
            elevation = dp(12).toFloat()
            setPadding(dp(10), dp(7), dp(10), dp(9))
        }

        // Header
        val header = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val dot = View(context).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.rgb(45, 212, 191))
            }
        }
        dotView = dot
        header.addView(dot, LinearLayout.LayoutParams(dp(7), dp(7)).apply { marginEnd = dp(6) })

        val titleTv = TextView(context).apply {
            text = "Jarvis"
            textSize = 11.5f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
        }
        header.addView(titleTv)

        val statusView = TextView(context).apply {
            text = status
            textSize = 10.5f
            setTextColor(Color.rgb(153, 246, 228))
            setPadding(dp(6), 0, 0, 0)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        statusTv = statusView
        header.addView(statusView, LinearLayout.LayoutParams(0, -2, 1f))

        val closeTv = TextView(context).apply {
            text = "×"
            textSize = 15f
            setTextColor(Color.rgb(161, 161, 170))
            setPadding(dp(10), dp(4), dp(4), dp(4))
            setOnClickListener {
                dismissedManually = true
                handler.removeCallbacks(autoHideRunnable)
                detach()
            }
        }
        header.addView(closeTv)
        root.addView(header)

        // Live user transcript / heard line
        val uTv = TextView(context).apply {
            textSize = 11f
            setTextColor(Color.rgb(165, 180, 252))
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.START
            setPadding(0, dp(5), 0, 0)
            visibility = View.GONE
        }
        userTv = uTv
        root.addView(uTv)

        // Main subtitle / reply body
        val bTv = TextView(context).apply {
            textSize = 12f
            setTextColor(Color.rgb(244, 244, 245))
            maxLines = 4
            ellipsize = TextUtils.TruncateAt.END
            setPadding(0, dp(4), 0, 0)
            setLineSpacing(dp(2).toFloat(), 1f)
        }
        bodyTv = bTv
        root.addView(bTv)

        attachDragAndTap(root)

        runCatching {
            wm.addView(root, params)
            rootView = root
        }
        render()
    }

    private fun detach() {
        val old = rootView ?: return
        rootView = null
        dotView = null
        statusTv = null
        userTv = null
        bodyTv = null
        bgDrawable = null
        runCatching { wm.removeViewImmediate(old) }
    }

    private fun attachDragAndTap(view: View) {
        var downRawX = 0f
        var downRawY = 0f
        var startWinX = 0
        var startWinY = 0
        var dragging = false

        view.setOnTouchListener { _, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downRawX = e.rawX
                    downRawY = e.rawY
                    startWinX = params.x
                    startWinY = params.y
                    dragging = false
                    true
                }

                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downRawX
                    val dy = e.rawY - downRawY
                    if (!dragging && hypot(dx.toDouble(), dy.toDouble()) > touchSlop) {
                        dragging = true
                    }
                    if (dragging) {
                        val (sw, sh) = screenSize()
                        // Allow dragging well past all screen boundaries, keeping a 28dp handle reachable
                        val minX = -winWidth + dp(28)
                        val maxX = sw - dp(28)
                        val minY = -dp(24)
                        val maxY = sh - dp(28)
                        params.x = (startWinX + dx).toInt().coerceIn(minX, maxX)
                        params.y = (startWinY + dy).toInt().coerceIn(minY, maxY)
                        runCatching { wm.updateViewLayout(view, params) }
                    }
                    true
                }

                MotionEvent.ACTION_UP -> {
                    if (dragging) {
                        savePosition(params.x, params.y)
                    } else {
                        onOpenJarvis()
                    }
                    true
                }

                MotionEvent.ACTION_CANCEL -> {
                    if (dragging) savePosition(params.x, params.y)
                    true
                }

                else -> true
            }
        }
    }

    private fun render() {
        val dotColor = when {
            listening -> Color.rgb(45, 212, 191) // Teal: listening
            speaking -> Color.rgb(52, 211, 153)  // Emerald: speaking
            busy -> Color.rgb(251, 191, 36)      // Amber: thinking
            else -> Color.rgb(113, 113, 122)     // Slate: idle
        }
        (dotView?.background as? GradientDrawable)?.setColor(dotColor)
        bgDrawable?.setStroke(
            dp(1),
            if (listening || speaking) Color.argb(170, 45, 212, 191)
            else if (busy) Color.argb(170, 251, 191, 36)
            else Color.rgb(45, 52, 66),
        )

        statusTv?.text = when {
            listening -> "听写中…"
            speaking -> "播报中"
            busy -> "思考中…"
            status.isNotEmpty() -> status
            else -> "待命"
        }

        val userLine = partial.ifEmpty { heard }
        if (userLine.isNotEmpty()) {
            userTv?.visibility = View.VISIBLE
            userTv?.text = if (partial.isNotEmpty()) "你：$partial" else "已听：$heard"
        } else {
            userTv?.visibility = View.GONE
        }

        val subtitle = when {
            reply.isNotEmpty() -> reply
            feedback.isNotEmpty() -> feedback
            listening -> "正在收音，松开发送…"
            busy -> "正在思考回复…"
            else -> "待命中 · 可自由拖动到边缘，点击打开"
        }
        bodyTv?.text = subtitle
    }

    private fun savePosition(x: Int, y: Int) {
        prefs.edit().putInt("jarvisWinX", x).putInt("jarvisWinY", y).apply()
    }

    private fun restorePosition() {
        val (sw, sh) = screenSize()
        if (prefs.contains("jarvisWinX") && prefs.contains("jarvisWinY")) {
            val minX = -winWidth + dp(28)
            val maxX = sw - dp(28)
            val minY = -dp(24)
            val maxY = sh - dp(28)
            params.x = prefs.getInt("jarvisWinX", dp(16)).coerceIn(minX, maxX)
            params.y = prefs.getInt("jarvisWinY", dp(120)).coerceIn(minY, maxY)
        } else {
            params.x = ((sw - winWidth) / 2).coerceAtLeast(dp(12))
            params.y = dp(104)
        }
    }

    private fun screenSize(): Pair<Int, Int> {
        val dm = context.resources.displayMetrics
        return Pair(dm.widthPixels, dm.heightPixels)
    }

    private fun overlayType(): Int =
        if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE

    private fun dp(n: Int): Int = (n * density).toInt()
}
