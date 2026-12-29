package com.capable.vibe_hub

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.*
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.os.*
import android.provider.Settings
import android.text.TextUtils
import android.view.*
import android.view.animation.DecelerateInterpolator
import android.view.animation.LinearInterpolator
import android.widget.*
import kotlin.math.abs
import kotlin.math.hypot

/**
 * Capclip-style floating ball + outer hold-progress ring + Level-1 dashboard panel.
 *
 * - Compact ball shows live concise telemetry (active turns / online hosts / RTT or unread).
 * - Tap toggles the Level-1 panel (gauges + host chips + top conversations + Jarvis status).
 * - Drag moves smoothly with magnetic edge snap (persisted across restarts).
 * - Stationary hold (520ms, outer ring fills from 180ms) activates Jarvis push-to-talk:
 *   release sends, slide up cancels, never conflicts with drag or tap.
 */
class VibeFloatingBallOverlay(
    private val context: Context,
    private val onEvent: (String, Map<String, Any?>?) -> Unit,
) {
    private val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
    private val handler = Handler(Looper.getMainLooper())
    private val prefs = context.getSharedPreferences("vibe_floating_ball", Context.MODE_PRIVATE)
    private var density = context.resources.displayMetrics.density
    private val touchSlop = (ViewConfiguration.get(context).scaledTouchSlop * 1.15f).coerceAtLeast(dp(10).toFloat())
    private val cancelSlidePx = dp(56).toFloat()

    private val gesture = FloatingBallPressGesture(tapWindowMs = 180L, holdActivationMs = 520L)

    // Windows
    private var ballView: FrameLayout? = null
    private var ballLine1: TextView? = null
    private var ballLine2: TextView? = null
    private var ballBg: GradientDrawable? = null

    private var ringView: ProgressRingView? = null
    private var panelView: LinearLayout? = null
    private var panelScroll: ScrollView? = null
    private var hostScroll: HorizontalScrollView? = null
    private enum class PanelFilter { ALL, ONLINE, ACTIVE, UNREAD, LATENCY }
    private var panelFilter = PanelFilter.ALL
    private var panelHost: String? = null
    private var panelRowLimit = 12

    private var snapAnimator: ValueAnimator? = null
    private var ballOrbit: TaskOrbit? = null
    private var panelOrbit: TaskOrbit? = null
    private var orbitRunning = false
    private var orbitAngle = 0f
    private val orbitTickRunnable = object : Runnable {
        override fun run() {
            if (!orbitRunning || !screenInteractive || ballView == null) {
                orbitRunning = false
                return
            }
            // ~15 FPS (66ms) instead of a 120Hz ValueAnimator firing VSync callbacks continuously
            orbitAngle = (orbitAngle + 8.5f) % 360f
            ballOrbit?.angle = orbitAngle
            panelOrbit?.angle = orbitAngle
            handler.postDelayed(this, 66L)
        }
    }
    private var holdCancelledBySlide = false
    private var panelExpanded = false
    private var jarvisRecording = false
    private var jarvisStateLabel = ""
    private var screenInteractive = true

    private var lastSnapshot: Map<*, *> = emptyMap<Any, Any>()

    // Dynamic settings (loaded from SharedPreferences and live-updatable)
    private var jarvisHoldEnabled = true
    private var holdActivationMs = 520L
    private var hapticEnabled = true
    private var edgeSnapEnabled = true
    private var ballSizeDp = 60
    private var ballOpacity = 0.92f
    private var panelFontScale = 1f

    private var ballSize = dp(60)
    private val panelWidth = dp(312)
    private var ringSize = dp(74)
    private val edgeMargin = dp(8)

    private val ballParams = WindowManager.LayoutParams(
        ballSize,
        ballSize,
        overlayType(),
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
        PixelFormat.TRANSLUCENT,
    ).apply {
        gravity = Gravity.TOP or Gravity.START
        x = edgeMargin
        y = dp(240)
    }

    private val ringParams = WindowManager.LayoutParams(
        ringSize,
        ringSize,
        overlayType(),
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
        PixelFormat.TRANSLUCENT,
    ).apply {
        gravity = Gravity.TOP or Gravity.START
    }

    private val panelParams = WindowManager.LayoutParams(
        panelWidth,
        WindowManager.LayoutParams.WRAP_CONTENT,
        overlayType(),
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
        PixelFormat.TRANSLUCENT,
    ).apply {
        gravity = Gravity.TOP or Gravity.START
    }

    private val ringShowRunnable = Runnable {
        if (gesture.onRingTick(SystemClock.uptimeMillis())) {
            showRing(0f, holding = false, cancelling = false)
            handler.post(ringFrameRunnable)
            performHaptic(weak = true)
        }
    }

    private val ringFrameRunnable = object : Runnable {
        override fun run() {
            if (gesture.state != FloatingBallPressGesture.State.RING_VISIBLE) return
            val p = gesture.ringProgress(SystemClock.uptimeMillis())
            ringView?.update(progress = p, active = false, cancelling = false)
            handler.postDelayed(this, 33L)
        }
    }

    private val holdActivateRunnable = Runnable {
        if (gesture.onHoldTick(SystemClock.uptimeMillis())) {
            jarvisRecording = true
            holdCancelledBySlide = false
            collapsePanel()
            ringView?.update(progress = 1f, active = true, cancelling = false)
            performHaptic(weak = false)
            renderBall()
            onEvent("onJarvisHoldStart", null)
        }
    }

    fun show() {
        if (!Settings.canDrawOverlays(context)) {
            hide()
            return
        }
        if (ballView != null) {
            renderBall()
            return
        }
        restorePosition()
        loadSettings()
        buildBall()
        renderBall()
    }

    fun applySettings() {
        loadSettings()
        val oldSize = ballSize
        ballSize = dp(ballSizeDp)
        ringSize = dp(ballSizeDp + 14)
        ballParams.width = ballSize
        ballParams.height = ballSize
        ringParams.width = ringSize
        ringParams.height = ringSize
        ballView?.let { v ->
            v.alpha = ballOpacity
            if (oldSize != ballSize) {
                val (sw, sh) = screenSize()
                val minX = -ballSize + dp(14)
                val maxX = sw - dp(14)
                val minY = -ballSize + dp(14)
                val maxY = sh - dp(14)
                val isTucked = ballParams.x < 0 || ballParams.x + oldSize > sw ||
                    ballParams.y < 0 || ballParams.y + oldSize > sh
                if (isTucked) {
                    ballParams.x = ballParams.x.coerceIn(minX, maxX)
                    ballParams.y = ballParams.y.coerceIn(minY, maxY)
                } else {
                    ballParams.x = ballParams.x.coerceIn(0, (sw - ballSize).coerceAtLeast(0))
                    ballParams.y = ballParams.y.coerceIn(dp(28), (sh - ballSize - dp(28)).coerceAtLeast(dp(28)))
                }
            }
            runCatching { wm.updateViewLayout(v, ballParams) }
        }
        ringView?.let { rv ->
            ringParams.x = ballParams.x + ballSize / 2 - ringSize / 2
            ringParams.y = ballParams.y + ballSize / 2 - ringSize / 2
            runCatching { wm.updateViewLayout(rv, ringParams) }
        }
        renderBall()
        if (panelExpanded) {
            positionPanel()
            renderPanelContent()
        }
    }

    fun onConfigurationChanged() {
        density = context.resources.displayMetrics.density
        restorePosition()
        ballView?.let { runCatching { wm.updateViewLayout(it, ballParams) } }
        if (panelExpanded) {
            positionPanel()
            renderPanelContent()
        }
    }

    fun resetPosition() {
        prefs.edit().remove("onRight").remove("yRatio").remove("xRatio").remove("ballFreeX").remove("ballFreeY").apply()
        restorePosition()
        ballView?.let { runCatching { wm.updateViewLayout(it, ballParams) } }
        if (panelExpanded) positionPanel()
    }

    private fun loadSettings() {
        jarvisHoldEnabled = prefs.getBoolean("jarvisHoldEnabled", true)
        holdActivationMs = prefs.getInt("holdActivationMs", 520).coerceIn(350, 900).toLong()
        gesture.holdActivationMs = holdActivationMs
        hapticEnabled = prefs.getBoolean("hapticEnabled", true)
        edgeSnapEnabled = prefs.getBoolean("edgeSnapEnabled", true)
        ballSizeDp = prefs.getInt("ballSizeDp", 60).coerceIn(48, 76)
        ballOpacity = prefs.getFloat("ballOpacity", 0.92f).coerceIn(0.45f, 1.0f)
        panelFontScale = prefs.getInt("panelFontPercent", 100).coerceIn(85, 125) / 100f
        ballSize = dp(ballSizeDp)
        ringSize = dp(ballSizeDp + 14)
        ballParams.width = ballSize
        ballParams.height = ballSize
        ringParams.width = ringSize
        ringParams.height = ringSize
    }

    fun hide() {
        cancelTimers()
        gesture.reset()
        jarvisRecording = false
        holdCancelledBySlide = false
        snapAnimator?.cancel()
        stopOrbitLoop()
        collapsePanel()
        dismissRing()
        ballView?.let { runCatching { wm.removeViewImmediate(it) } }
        ballView = null
        ballLine1 = null
        ballLine2 = null
        ballBg = null
        ballOrbit = null
    }

    fun togglePanel() {
        if (ballView == null) return
        if (panelExpanded) collapsePanel() else expandPanel()
    }

    fun setScreenInteractive(interactive: Boolean) {
        if (screenInteractive == interactive) return
        screenInteractive = interactive
        if (!interactive) {
            stopOrbitLoop()
            snapAnimator?.cancel()
            cancelTimers()
            val wasHold = gesture.state == FloatingBallPressGesture.State.HOLD_ACTIVE || jarvisRecording
            gesture.reset()
            dismissRing()
            if (wasHold) {
                jarvisRecording = false
                holdCancelledBySlide = false
                onEvent("onJarvisHoldCancel", null)
            }
            return
        }
        if (ballView == null) return
        renderBall()
        if (panelExpanded) {
            positionPanel()
            renderPanelContent()
        }
    }

    fun updateSnapshot(snapshot: Map<*, *>) {
        if (lastSnapshot == snapshot) return
        lastSnapshot = snapshot
        if (ballView == null || !screenInteractive) return
        renderBall()
        if (panelExpanded) {
            positionPanel()
            renderPanelContent()
        }
    }

    fun setJarvisState(state: Map<*, *>) {
        val label = state["status"]?.toString().orEmpty()
        val labelChanged = jarvisStateLabel != label
        val listening = state["listening"] == true
        jarvisStateLabel = label
        if (!listening && jarvisRecording && gesture.state != FloatingBallPressGesture.State.HOLD_ACTIVE) {
            jarvisRecording = false
            dismissRing()
        }
        if (ballView == null || !screenInteractive) return
        renderBall()
        if (panelExpanded && labelChanged) {
            renderPanelContent()
        }
    }

    private fun buildBall() {
        val bg = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(Color.argb(232, 17, 19, 24))
            setStroke(dp(2), Color.rgb(52, 211, 153))
        }
        ballBg = bg

        val col = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(4), dp(4), dp(4), dp(4))
        }
        val line1 = TextView(context).apply {
            textSize = 11.5f
            setTextColor(Color.WHITE)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            maxLines = 1
            includeFontPadding = false
        }
        val line2 = TextView(context).apply {
            textSize = 9.5f
            setTextColor(Color.rgb(161, 161, 170))
            gravity = Gravity.CENTER
            maxLines = 1
            includeFontPadding = false
            setPadding(0, dp(1), 0, 0)
        }
        col.addView(line1, LinearLayout.LayoutParams(-1, -2))
        col.addView(line2, LinearLayout.LayoutParams(-1, -2))

        val container = FrameLayout(context).apply {
            background = bg
            foreground = TaskOrbit(null).also { ballOrbit = it }
            alpha = ballOpacity
            elevation = dp(10).toFloat()
            addView(col, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
        }

        ballLine1 = line1
        ballLine2 = line2
        attachBallTouch(container)

        runCatching {
            wm.addView(container, ballParams)
            ballView = container
        }
    }

    private fun attachBallTouch(view: View) {
        var downRawX = 0f
        var downRawY = 0f
        var startWinX = 0
        var startWinY = 0

        view.setOnTouchListener { _, e ->
            val now = SystemClock.uptimeMillis()
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    snapAnimator?.cancel()
                    downRawX = e.rawX
                    downRawY = e.rawY
                    startWinX = ballParams.x
                    startWinY = ballParams.y
                    holdCancelledBySlide = false
                    gesture.onDown(now)
                    if (jarvisHoldEnabled) {
                        handler.postDelayed(ringShowRunnable, gesture.tapWindowMs)
                        handler.postDelayed(holdActivateRunnable, gesture.holdActivationMs)
                    }
                    true
                }

                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downRawX
                    val dy = e.rawY - downRawY
                    if (gesture.state == FloatingBallPressGesture.State.HOLD_ACTIVE) {
                        val shouldCancel = dy < -cancelSlidePx
                        if (shouldCancel != holdCancelledBySlide) {
                            holdCancelledBySlide = shouldCancel
                            ringView?.update(progress = 1f, active = true, cancelling = shouldCancel)
                            performHaptic(weak = true)
                            renderBall()
                        }
                        return@setOnTouchListener true
                    }
                    if (hypot(dx.toDouble(), dy.toDouble()) > touchSlop) {
                        if (gesture.onMovePastSlop()) {
                            cancelTimers()
                            dismissRing()
                            collapsePanel()
                        }
                    }
                    if (gesture.state == FloatingBallPressGesture.State.DRAGGING) {
                        val (sw, sh) = screenSize()
                        val minX = -ballSize + dp(14)
                        val maxX = sw - dp(14)
                        val minY = -ballSize + dp(14)
                        val maxY = sh - dp(14)
                        ballParams.x = (startWinX + dx).toInt().coerceIn(minX, maxX)
                        ballParams.y = (startWinY + dy).toInt().coerceIn(minY, maxY)
                        runCatching { wm.updateViewLayout(view, ballParams) }
                    }
                    true
                }

                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    cancelTimers()
                    val isCancelEvent = e.actionMasked == MotionEvent.ACTION_CANCEL
                    val action = if (isCancelEvent) {
                        val wasHold = gesture.state == FloatingBallPressGesture.State.HOLD_ACTIVE
                        gesture.reset()
                        if (wasHold) FloatingBallPressGesture.ReleaseAction.HOLD_CANCEL
                        else FloatingBallPressGesture.ReleaseAction.NONE
                    } else if (!jarvisHoldEnabled && gesture.state == FloatingBallPressGesture.State.WAITING) {
                        gesture.reset()
                        FloatingBallPressGesture.ReleaseAction.TAP
                    } else {
                        gesture.onUp(now, cancelledBySlide = holdCancelledBySlide)
                    }
                    when (action) {
                        FloatingBallPressGesture.ReleaseAction.TAP -> {
                            dismissRing()
                            togglePanel()
                        }
                        FloatingBallPressGesture.ReleaseAction.DRAG_END -> {
                            dismissRing()
                            if (edgeSnapEnabled) {
                                snapToEdge()
                            } else {
                                saveFreePosition(ballParams.x, ballParams.y)
                            }
                        }
                        FloatingBallPressGesture.ReleaseAction.HOLD_COMMIT -> {
                            jarvisRecording = false
                            holdCancelledBySlide = false
                            dismissRing()
                            performHaptic(weak = true)
                            renderBall()
                            onEvent("onJarvisHoldRelease", null)
                        }
                        FloatingBallPressGesture.ReleaseAction.HOLD_CANCEL -> {
                            jarvisRecording = false
                            holdCancelledBySlide = false
                            dismissRing()
                            renderBall()
                            onEvent("onJarvisHoldCancel", null)
                        }
                        FloatingBallPressGesture.ReleaseAction.NONE -> {
                            dismissRing()
                            renderBall()
                        }
                    }
                    true
                }

                else -> true
            }
        }
    }

    private fun renderBall() {
        val l1 = ballLine1 ?: return
        val l2 = ballLine2 ?: return
        val bg = ballBg ?: return
        val active = (lastSnapshot["activeCount"] as? Number)?.toInt() ?: 0
        updateTaskOrbit(active > 0 && !jarvisRecording)

        if (jarvisRecording) {
            if (holdCancelledBySlide) {
                bg.setColor(Color.argb(242, 62, 18, 26))
                bg.setStroke(dp(2), Color.rgb(251, 113, 133))
                l1.text = "↑取消"
                l1.setTextColor(Color.rgb(253, 164, 175))
                l2.text = "松开"
                l2.setTextColor(Color.rgb(251, 113, 133))
            } else {
                bg.setColor(Color.argb(242, 10, 42, 46))
                bg.setStroke(dp(2), Color.rgb(45, 212, 191))
                l1.text = "🎙"
                l1.setTextColor(Color.WHITE)
                l2.text = "说话中"
                l2.setTextColor(Color.rgb(94, 234, 212))
            }
            return
        }

        val online = (lastSnapshot["onlineHosts"] as? Number)?.toInt() ?: 0
        val total = (lastSnapshot["totalHosts"] as? Number)?.toInt() ?: 0
        val unread = (lastSnapshot["unreadCount"] as? Number)?.toInt() ?: 0
        val bestRtt = (lastSnapshot["bestRttMs"] as? Number)?.toInt()

        val strokeColor = when {
            active > 0 -> Color.argb(150, 251, 191, 36) // The orbit highlights this track.
            online == 0 && total > 0 -> Color.rgb(251, 113, 133) // Rose: all offline
            online > 0 -> Color.rgb(52, 211, 153)       // Emerald: healthy
            else -> Color.rgb(129, 140, 248)            // Indigo: initializing
        }
        bg.setColor(Color.argb(232, 17, 19, 24))
        bg.setStroke(dp(2), strokeColor)

        l1.setTextColor(Color.WHITE)
        l1.text = when {
            active > 0 -> "▶ $active"
            total > 0 -> "$online/$total"
            else -> "VH"
        }

        if (unread > 0) {
            l2.text = "未读$unread"
            l2.setTextColor(Color.rgb(165, 180, 252))
        } else if (bestRtt != null && bestRtt >= 0) {
            l2.text = "${bestRtt}ms"
            l2.setTextColor(Color.rgb(110, 231, 183))
        } else if (online == 0 && total > 0) {
            l2.text = "离线"
            l2.setTextColor(Color.rgb(253, 164, 175))
        } else {
            l2.text = "待命"
            l2.setTextColor(Color.rgb(161, 161, 170))
        }
    }

    // ────────────────────────── Progress Ring ──────────────────────────

    private fun showRing(progress: Float, holding: Boolean, cancelling: Boolean) {
        if (ballView == null) return
        dismissRing()
        val view = ProgressRingView(context).apply {
            update(progress, holding, cancelling)
        }
        ringParams.x = ballParams.x + ballSize / 2 - ringSize / 2
        ringParams.y = ballParams.y + ballSize / 2 - ringSize / 2
        runCatching {
            wm.addView(view, ringParams)
            ringView = view
        }
    }

    private fun dismissRing() {
        val old = ringView ?: return
        ringView = null
        runCatching { wm.removeViewImmediate(old) }
    }

    // ────────────────────────── Level-1 Panel ──────────────────────────

    private fun expandPanel() {
        if (panelExpanded) return
        val panel = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(12), dp(14), dp(12))
            background = GradientDrawable().apply {
                setColor(Color.argb(244, 16, 17, 22))
                cornerRadius = dp(18).toFloat()
                setStroke(dp(1), Color.rgb(48, 50, 60))
            }
            elevation = dp(16).toFloat()
        }
        panel.foreground = TaskOrbit(dp(18).toFloat()).also { panelOrbit = it }
        positionPanel()
        runCatching {
            wm.addView(panel, panelParams)
        }.onSuccess {
            panelExpanded = true
            panelView = panel
            renderBall()
            renderPanelContent()
            positionPanel()
        }.onFailure {
            panelOrbit = null
        }
    }

    private fun collapsePanel() {
        panelExpanded = false
        val old = panelView ?: return
        panelView = null
        panelOrbit = null
        panelScroll = null
        hostScroll = null
        panelFilter = PanelFilter.ALL
        panelHost = null
        panelRowLimit = 12
        runCatching { wm.removeViewImmediate(old) }
    }

    private fun positionPanel() {
        val (sw, sh) = screenSize()
        panelParams.width = panelWidth.coerceAtMost((sw - dp(24)).coerceAtLeast(1))
        val estimatedH = dp(390 + ((panelFontScale - 1f) * 175).toInt()).coerceAtMost((sh - dp(60)).coerceAtLeast(dp(100)))
        // Prefer placing horizontally centered, clamped strictly on screen even if ball is out-of-bounds
        panelParams.x = ((sw - panelParams.width) / 2).coerceAtLeast(0)
        val belowY = ballParams.y + ballSize + dp(10)
        val aboveY = ballParams.y - estimatedH - dp(10)
        val rawY = when {
            belowY + estimatedH <= sh - dp(24) -> belowY
            aboveY >= dp(36) -> aboveY
            else -> dp(72)
        }
        val maxY = (sh - estimatedH - dp(24)).coerceAtLeast(dp(36))
        panelParams.y = rawY.coerceIn(dp(36), maxY)
        panelView?.let { runCatching { wm.updateViewLayout(it, panelParams) } }
    }

    private fun renderPanelContent() {
        val panel = panelView ?: return
        val scrollY = panelScroll?.scrollY ?: 0
        val scrollX = hostScroll?.scrollX ?: 0
        panel.removeAllViews()

        val online = (lastSnapshot["onlineHosts"] as? Number)?.toInt() ?: 0
        val total = (lastSnapshot["totalHosts"] as? Number)?.toInt() ?: 0
        val active = (lastSnapshot["activeCount"] as? Number)?.toInt() ?: 0
        val unread = (lastSnapshot["unreadCount"] as? Number)?.toInt() ?: 0
        val bestRtt = (lastSnapshot["bestRttMs"] as? Number)?.toInt()
        val jarvisStatus = lastSnapshot["jarvisStatus"]?.toString().orEmpty().ifEmpty { jarvisStateLabel }
        val jarvisReply = lastSnapshot["jarvisReply"]?.toString().orEmpty()

        // Header
        val header = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val title = TextView(context).apply {
            text = "VibeHub 仪表"
            textSize = 14f * panelFontScale
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
        }
        header.addView(title, LinearLayout.LayoutParams(0, -2, 1f))
        header.addView(pillButton("打开", Color.rgb(165, 180, 252)) {
            collapsePanel()
            onEvent("onOpenApp", null)
        })
        header.addView(
            pillButton("关闭", Color.rgb(161, 161, 170)) {
                collapsePanel()
            },
            LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(6) },
        )
        panel.addView(header)

        // Gauges Row
        val gauges = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, dp(10), 0, dp(8))
        }
        gauges.addView(gaugeCard(PanelFilter.ONLINE, "在线主机", "$online/$total",
            if (online > 0) Color.rgb(52, 211, 153) else Color.rgb(251, 113, 133)),
            LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(5) })
        gauges.addView(gaugeCard(PanelFilter.ACTIVE, "运行中", "$active",
            if (active > 0) Color.rgb(251, 191, 36) else Color.rgb(161, 161, 170)),
            LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(5) })
        gauges.addView(gaugeCard(PanelFilter.UNREAD, "未读", "$unread",
            if (unread > 0) Color.rgb(129, 140, 248) else Color.rgb(161, 161, 170)),
            LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(5) })
        gauges.addView(gaugeCard(PanelFilter.LATENCY, "最快延迟", bestRtt?.let { "${it}ms" } ?: "—",
            when {
                bestRtt == null -> Color.rgb(161, 161, 170)
                bestRtt < 80 -> Color.rgb(52, 211, 153)
                else -> Color.rgb(251, 191, 36)
            }),
            LinearLayout.LayoutParams(0, -2, 1f))
        panel.addView(gauges)

        // Host chips
        val hosts = (lastSnapshot["hosts"] as? List<*>)?.filterIsInstance<Map<*, *>>().orEmpty()
        val showHostDetails = panelFilter == PanelFilter.ONLINE || panelFilter == PanelFilter.LATENCY
        if (hosts.isNotEmpty() && !showHostDetails) {
            val hostRow = LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
                setPadding(0, 0, 0, dp(8))
            }
            for (h in hosts) {
                val hostId = h["id"]?.toString().orEmpty()
                val hName = h["label"]?.toString().orEmpty()
                val hOnline = h["online"] == true
                val hRtt = (h["rttMs"] as? Number)?.toInt()
                val hMode = h["mode"]?.toString().orEmpty()
                val chip = TextView(context).apply {
                    text = if (hOnline) "$hName · ${hMode.ifEmpty { "在线" }}${hRtt?.let { " ${it}ms" } ?: ""}" else "$hName · 离线"
                    textSize = 10.5f * panelFontScale
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    minHeight = dp(30)
                    gravity = Gravity.CENTER_VERTICAL
                    setTextColor(if (hOnline) Color.rgb(209, 250, 229) else Color.rgb(254, 205, 211))
                    setPadding(dp(8), dp(4), dp(8), dp(4))
                    background = GradientDrawable().apply {
                        setColor(if (hOnline) Color.argb(46, 52, 211, 153) else Color.argb(46, 251, 113, 133))
                        cornerRadius = dp(8).toFloat()
                        if (panelHost == hostId) setStroke(dp(1), Color.rgb(94, 234, 212))
                    }
                    if (hostId.isNotEmpty()) setOnClickListener { selectHost(hostId) }
                }
                hostRow.addView(chip, LinearLayout.LayoutParams(-2, -2).apply { marginEnd = dp(6) })
            }
            val strip = HorizontalScrollView(context).apply {
                isHorizontalScrollBarEnabled = false
                addView(hostRow)
            }
            hostScroll = strip
            panel.addView(strip, LinearLayout.LayoutParams(-1, -2))
            strip.post { strip.scrollTo(scrollX, 0) }
        }

        // Divider
        panel.addView(View(context).apply {
            setBackgroundColor(Color.rgb(38, 40, 48))
        }, LinearLayout.LayoutParams(-1, dp(1)))

        // Conversations list
        val threads = (lastSnapshot["threads"] as? List<*>)?.filterIsInstance<Map<*, *>>().orEmpty()
            .filter { t ->
                (panelHost == null || t["hostId"] == panelHost) &&
                    when (panelFilter) {
                        PanelFilter.ACTIVE -> t["active"] == true
                        PanelFilter.UNREAD -> t["unread"] == true
                        else -> true
                    }
            }
        val secLabel = TextView(context).apply {
            val section = when (panelFilter) {
                PanelFilter.ONLINE -> "主机连接"
                PanelFilter.LATENCY -> "各主机延迟 · 从低到高"
                PanelFilter.ACTIVE -> "运行中对话"
                PanelFilter.UNREAD -> "未读对话"
                else -> "最近对话"
            }
            val hostLabel = hosts.firstOrNull { it["id"] == panelHost }?.get("label")
            text = if (hostLabel == null) section else "$hostLabel · $section"
            textSize = 11f * panelFontScale
            setTextColor(Color.rgb(174, 174, 184))
            setPadding(0, dp(8), 0, dp(4))
        }
        panel.addView(secLabel)

        val rows = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val listHeight = dp(185).coerceAtMost((screenSize().second - dp(240)).coerceAtLeast(dp(80)))
        val scroller = object : ScrollView(context) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                super.onMeasure(widthMeasureSpec, View.MeasureSpec.makeMeasureSpec(listHeight, View.MeasureSpec.AT_MOST))
            }
        }.apply { addView(rows) }
        panelScroll = scroller
        panel.addView(scroller, LinearLayout.LayoutParams(-1, -2))
        scroller.post { scroller.scrollTo(0, scrollY) }

        if (showHostDetails && hosts.isNotEmpty()) {
            val ordered = if (panelFilter == PanelFilter.LATENCY) {
                hosts.sortedBy { h ->
                    (h["rttMs"] as? Number)?.toInt()
                        ?.takeIf { h["online"] == true && it >= 0 } ?: Int.MAX_VALUE
                }
            } else hosts
            for (h in ordered) {
                val id = h["id"]?.toString().orEmpty()
                val name = h["name"]?.toString().orEmpty()
                val label = h["label"]?.toString().orEmpty()
                val rtt = (h["rttMs"] as? Number)?.toInt()?.takeIf { it >= 0 && h["online"] == true }
                val detail = listOfNotNull(h["mode"]?.toString(), rtt?.let { "${it}ms" }).filter { it.isNotBlank() }.joinToString(" · ")
                val title = if (label == name || name.isBlank()) label else "$label · $name"
                val pillText = if (detail.isNotEmpty()) "$title\n$detail  ›" else "$title  ›"
                rows.addView(pillButton(pillText, Color.rgb(209, 250, 229)) {
                    panelFilter = PanelFilter.ALL
                    selectHost(id)
                }, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(5) })
            }
        } else if (threads.isEmpty() || showHostDetails) {
            rows.addView(TextView(context).apply {
                text = when (panelFilter) {
                    PanelFilter.ACTIVE -> "当前没有运行中的对话"
                    PanelFilter.UNREAD -> "没有未读对话"
                    PanelFilter.ONLINE, PanelFilter.LATENCY -> "暂无主机数据"
                    else -> "暂无对话数据"
                }
                textSize = 12f * panelFontScale
                setTextColor(Color.rgb(174, 174, 184))
                setPadding(0, dp(6), 0, dp(6))
            })
        } else {
            for (t in threads.take(panelRowLimit)) {
                val tTitle = t["title"]?.toString().orEmpty().ifEmpty { "未命名对话" }
                val tHost = t["hostLabel"]?.toString().orEmpty()
                val tHostId = t["hostId"]?.toString().orEmpty()
                val tId = t["threadId"]?.toString().orEmpty()
                val tActive = t["active"] == true
                val tUnread = t["unread"] == true
                val tElapsed = t["elapsed"]?.toString().orEmpty()
                val current = t["current"] == true

                val row = LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    minimumHeight = dp(38)
                    setPadding(dp(8), dp(7), dp(8), dp(7))
                    background = GradientDrawable().apply {
                        setColor(if (tActive) Color.argb(38, 251, 191, 36) else Color.argb(26, 255, 255, 255))
                        cornerRadius = dp(10).toFloat()
                        if (current) setStroke(dp(1), Color.rgb(129, 140, 248))
                    }
                    if (!current && tHostId.isNotEmpty() && tId.isNotEmpty()) setOnClickListener {
                        collapsePanel()
                        onEvent("onOpenThread", mapOf("hostId" to tHostId, "threadId" to tId))
                    }
                }
                val dot = View(context).apply {
                    background = GradientDrawable().apply {
                        shape = GradientDrawable.OVAL
                        setColor(when {
                            tActive -> Color.rgb(251, 191, 36)
                            tUnread -> Color.rgb(129, 140, 248)
                            else -> Color.rgb(82, 82, 91)
                        })
                    }
                }
                row.addView(dot, LinearLayout.LayoutParams(dp(7), dp(7)).apply { marginEnd = dp(8) })
                val titleTv = TextView(context).apply {
                    text = tTitle
                    textSize = 12.5f * panelFontScale
                    setTextColor(Color.WHITE)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                }
                row.addView(titleTv, LinearLayout.LayoutParams(0, -2, 1f))
                val metaText = when {
                    current && tElapsed.isNotEmpty() -> "当前 · $tElapsed"
                    current -> "当前对话"
                    tActive && tElapsed.isNotEmpty() -> "$tHost · $tElapsed"
                    tActive -> "$tHost · 运行中"
                    else -> tHost
                }
                val metaTv = TextView(context).apply {
                    text = metaText
                    textSize = 10.5f * panelFontScale
                    setTextColor(if (tActive) Color.rgb(252, 211, 77) else Color.rgb(161, 161, 170))
                    setPadding(dp(8), 0, 0, 0)
                    maxLines = 1
                }
                row.addView(metaTv)
                rows.addView(row, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(5) })
            }
            if (threads.size > panelRowLimit) {
                val more = (threads.size - panelRowLimit).coerceAtMost(12)
                rows.addView(pillButton("再显示 $more 条", Color.rgb(165, 180, 252)) {
                    panelRowLimit += more
                    renderPanelContent()
                })
            }
        }

        // Jarvis status strip
        val jarvisBar = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(9), dp(7), dp(9), dp(7))
            background = GradientDrawable().apply {
                setColor(Color.argb(38, 45, 212, 191))
                cornerRadius = dp(10).toFloat()
            }
            setOnClickListener {
                collapsePanel()
                onEvent("onOpenJarvis", null)
            }
        }
        val jText = TextView(context).apply {
            text = when {
                jarvisReply.isNotEmpty() -> "Jarvis · $jarvisReply"
                jarvisStatus.isNotEmpty() -> "Jarvis · $jarvisStatus  ›"
                else -> "Jarvis 语音待命  ›"
            }
            textSize = 11.5f * panelFontScale
            setTextColor(Color.rgb(153, 246, 228))
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
        }
        jarvisBar.addView(jText, LinearLayout.LayoutParams(0, -2, 1f))
        panel.addView(jarvisBar, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })

        // Hint footer
        panel.addView(TextView(context).apply {
            text = if (jarvisHoldEnabled) {
                "长按悬浮球对 Jarvis 说话 · 松开发送 · 上滑取消"
            } else {
                "已关闭长按 Jarvis 语音 · 可在设置中重新开启"
            }
            textSize = 10f * panelFontScale
            setTextColor(Color.rgb(174, 174, 184))
            gravity = Gravity.CENTER
            setPadding(0, dp(7), 0, 0)
        })
    }

    private fun selectHost(id: String) {
        panelHost = if (panelHost == id) null else id
        panelRowLimit = 12
        panelScroll?.scrollTo(0, 0)
        renderPanelContent()
    }

    private fun stopOrbitLoop() {
        orbitRunning = false
        handler.removeCallbacks(orbitTickRunnable)
    }

    private fun updateTaskOrbit(running: Boolean) {
        ballOrbit?.running = running
        panelOrbit?.running = running
        val animate = running && screenInteractive && ballView != null &&
            (Build.VERSION.SDK_INT < 26 || ValueAnimator.areAnimatorsEnabled())
        if (animate && !orbitRunning) {
            orbitRunning = true
            handler.removeCallbacks(orbitTickRunnable)
            handler.post(orbitTickRunnable)
        } else if (!animate && orbitRunning) {
            stopOrbitLoop()
        }
    }

    private inner class TaskOrbit(private val corner: Float?) : Drawable() {
        private val rect = RectF()
        private val matrix = Matrix()
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
        }
        var running = false
            set(value) {
                if (field == value) return
                field = value
                invalidateSelf()
            }
        var angle = 0f
            set(value) {
                if (field == value) return
                field = value
                if (running) invalidateSelf()
            }

        override fun onBoundsChange(bounds: Rect) {
            rect.set(bounds)
            val inset = density * 1.7f
            rect.inset(inset, inset)
            paint.shader = SweepGradient(
                rect.centerX(), rect.centerY(),
                intArrayOf(0x00FBBF24, 0x00FBBF24, 0x4DFBBF24, 0xD9FBBF24.toInt(), 0xFFFFEDAA.toInt(), 0x00FBBF24),
                floatArrayOf(0f, 0.68f, 0.78f, 0.9f, 0.96f, 1f),
            )
        }

        override fun draw(canvas: Canvas) {
            if (!running || !isVisible || rect.isEmpty) return
            matrix.setRotate(angle, rect.centerX(), rect.centerY())
            paint.shader?.setLocalMatrix(matrix)
            paint.strokeWidth = density * 2f
            if (corner == null) canvas.drawOval(rect, paint)
            else canvas.drawRoundRect(rect, corner, corner, paint)
        }

        override fun setAlpha(alpha: Int) { paint.alpha = alpha }
        override fun setColorFilter(filter: ColorFilter?) { paint.colorFilter = filter }
        @Deprecated("Deprecated in Android")
        override fun getOpacity(): Int = PixelFormat.TRANSLUCENT
    }

    private fun gaugeCard(filter: PanelFilter, label: String, value: String, color: Int): LinearLayout {
        return LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            isSelected = panelFilter == filter
            contentDescription = "$label $value"
            setOnClickListener {
                panelFilter = if (panelFilter == filter) PanelFilter.ALL else filter
                if (panelFilter == PanelFilter.ONLINE || panelFilter == PanelFilter.LATENCY) panelHost = null
                panelRowLimit = 12
                panelScroll?.scrollTo(0, 0)
                renderPanelContent()
            }
            setPadding(dp(4), dp(7), dp(4), dp(7))
            background = GradientDrawable().apply {
                setColor(Color.argb(26, 255, 255, 255))
                cornerRadius = dp(10).toFloat()
                if (panelFilter == filter) setStroke(dp(1), color)
            }
            addView(TextView(context).apply {
                text = value
                textSize = 14f * panelFontScale
                typeface = Typeface.DEFAULT_BOLD
                setTextColor(color)
                maxLines = 1
                gravity = Gravity.CENTER
            })
            addView(TextView(context).apply {
                text = label
                textSize = 9.5f * panelFontScale
                setTextColor(Color.rgb(161, 161, 170))
                maxLines = 1
                gravity = Gravity.CENTER
            })
        }
    }

    private fun pillButton(text: String, color: Int, onClick: () -> Unit): TextView {
        return TextView(context).apply {
            this.text = text
            textSize = 11.5f * panelFontScale
            setTextColor(color)
            setPadding(dp(10), dp(4), dp(10), dp(4))
            background = GradientDrawable().apply {
                setColor(Color.argb(36, 255, 255, 255))
                cornerRadius = dp(8).toFloat()
            }
            setOnClickListener { onClick() }
        }
    }

    // ────────────────────────── Drag & Edge Snap ──────────────────────────

    private fun snapToEdge() {
        val view = ballView ?: return
        val (sw, sh) = screenSize()
        // If user intentionally tucked the ball past any screen boundary, preserve that tucked position!
        val isTucked = ballParams.x < 0 ||
            ballParams.x + ballSize > sw ||
            ballParams.y < 0 ||
            ballParams.y + ballSize > sh
        if (isTucked) {
            saveFreePosition(ballParams.x, ballParams.y)
            return
        }
        val targetX = if (ballParams.x + ballSize / 2 < sw / 2) edgeMargin else (sw - ballSize - edgeMargin).coerceAtLeast(edgeMargin)
        val startX = ballParams.x
        snapAnimator?.cancel()
        snapAnimator = ValueAnimator.ofInt(startX, targetX).apply {
            duration = 180L
            interpolator = DecelerateInterpolator()
            addUpdateListener { anim ->
                ballParams.x = anim.animatedValue as Int
                runCatching { wm.updateViewLayout(view, ballParams) }
            }
            start()
        }
        savePosition(onRight = targetX > sw / 2, y = ballParams.y)
    }

    private fun savePosition(onRight: Boolean, y: Int) {
        val (_, sh) = screenSize()
        val yRatio = (y.toFloat() / sh.coerceAtLeast(1).toFloat()).coerceIn(0.08f, 0.85f)
        prefs.edit()
            .putBoolean("onRight", onRight)
            .putFloat("yRatio", yRatio)
            .remove("xRatio")
            .remove("ballFreeX")
            .remove("ballFreeY")
            .apply()
    }

    private fun saveFreePosition(x: Int, y: Int) {
        val (sw, _) = screenSize()
        prefs.edit()
            .putBoolean("onRight", x + ballSize / 2 > sw / 2)
            .putInt("ballFreeX", x)
            .putInt("ballFreeY", y)
            .apply()
    }

    private fun restorePosition() {
        val (sw, sh) = screenSize()
        val minX = -ballSize + dp(14)
        val maxX = sw - dp(14)
        val minY = -ballSize + dp(14)
        val maxY = sh - dp(14)
        if (prefs.contains("ballFreeX") && prefs.contains("ballFreeY")) {
            ballParams.x = prefs.getInt("ballFreeX", sw - ballSize - edgeMargin).coerceIn(minX, maxX)
            ballParams.y = prefs.getInt("ballFreeY", (sh * 0.34f).toInt()).coerceIn(minY, maxY)
        } else {
            val onRight = prefs.getBoolean("onRight", true)
            val yRatio = prefs.getFloat("yRatio", 0.34f).coerceIn(0.08f, 0.85f)
            ballParams.x = if (onRight) (sw - ballSize - edgeMargin).coerceAtLeast(edgeMargin) else edgeMargin
            ballParams.y = (sh * yRatio).toInt().coerceIn(dp(48), (sh - ballSize - dp(48)).coerceAtLeast(dp(48)))
        }
    }

    private fun cancelTimers() {
        handler.removeCallbacks(ringShowRunnable)
        handler.removeCallbacks(ringFrameRunnable)
        handler.removeCallbacks(holdActivateRunnable)
    }

    private fun performHaptic(weak: Boolean) {
        if (!hapticEnabled) return
        try {
            val vib = if (Build.VERSION.SDK_INT >= 31) {
                (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            } ?: return
            if (!vib.hasVibrator()) return
            if (Build.VERSION.SDK_INT >= 26) {
                vib.vibrate(
                    VibrationEffect.createOneShot(
                        if (weak) 18L else 38L,
                        if (weak) 90 else 180,
                    ),
                )
            } else {
                @Suppress("DEPRECATION")
                vib.vibrate(if (weak) 18L else 38L)
            }
        } catch (_: Exception) {}
    }

    private fun screenSize(): Pair<Int, Int> {
        val dm = context.resources.displayMetrics
        return Pair(dm.widthPixels, dm.heightPixels)
    }

    private fun overlayType(): Int =
        if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE

    private fun dp(n: Int): Int = (n * density).toInt()

    private class ProgressRingView(context: Context) : View(context) {
        private val d = resources.displayMetrics.density
        private val trackPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0x5571717A
            style = Paint.Style.STROKE
            strokeWidth = 3f * d
        }
        private val arcPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFF2DD4BF.toInt()
            style = Paint.Style.STROKE
            strokeWidth = 3.5f * d
            strokeCap = Paint.Cap.ROUND
        }
        private var progress = 0f
        private var active = false
        private var cancelling = false

        fun update(progress: Float, active: Boolean, cancelling: Boolean) {
            this.progress = progress.coerceIn(0f, 1f)
            this.active = active
            this.cancelling = cancelling
            arcPaint.color = when {
                cancelling -> 0xFFFB7185.toInt()
                active -> 0xFF2DD4BF.toInt()
                else -> 0xFFE6E2FF.toInt()
            }
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val stroke = arcPaint.strokeWidth
            val r = (minOf(width, height) / 2f - stroke).coerceAtLeast(1f)
            val cx = width / 2f
            val cy = height / 2f
            val rect = RectF(cx - r, cy - r, cx + r, cy + r)
            canvas.drawArc(rect, 0f, 360f, false, trackPaint)
            if (active || progress > 0f) {
                canvas.drawArc(rect, -90f, if (active) 360f else 360f * progress, false, arcPaint)
            }
        }
    }
}
