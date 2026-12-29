package com.capable.vibe_hub

import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.provider.Settings
import android.view.*
import android.widget.*
import kotlin.math.abs

/** Small system window owned by the microphone foreground service. */
class JarvisOverlay(private val context: Context, private val action: (String) -> Unit) {
    private val manager = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
    private var root: LinearLayout? = null
    private var title: TextView? = null
    private var transcript: TextView? = null
    private var details: TextView? = null
    private var answer: TextView? = null
    private var controls: LinearLayout? = null
    private var confirm: TextView? = null
    private var cancel: TextView? = null
    private var meter: ProgressBar? = null
    private var expanded = true
    private var last: Map<*, *> = emptyMap<Any, Any>()
    private val background = Color.rgb(24, 25, 27)
    private val accent = Color.rgb(101, 220, 186)
    private fun dp(n: Int) = (n * context.resources.displayMetrics.density).toInt()
    private fun statusBarHeight(): Int {
        val id = context.resources.getIdentifier("status_bar_height", "dimen", "android")
        return if (id > 0) context.resources.getDimensionPixelSize(id) else dp(24)
    }
    @Suppress("DEPRECATION")
    private val params = WindowManager.LayoutParams(
        dp(284), WindowManager.LayoutParams.WRAP_CONTENT,
        if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY else WindowManager.LayoutParams.TYPE_PHONE,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
        PixelFormat.TRANSLUCENT
    ).apply { gravity = Gravity.TOP or Gravity.START; x = dp(12); y = dp(112) }

    private fun text(size: Float, color: Int, lines: Int) = TextView(context).apply {
        textSize = size
        setTextColor(color)
        maxLines = lines
        ellipsize = android.text.TextUtils.TruncateAt.END
    }
    private fun button(caption: String, command: String) = text(13f, accent, 1).apply {
        text = caption
        gravity = Gravity.CENTER
        minimumHeight = dp(40)
        setPadding(dp(6), 0, dp(6), 0)
        setOnClickListener { action(command) }
    }

    fun show(value: Map<*, *>) {
        last = value
        if (!Settings.canDrawOverlays(context)) { hide(); return }
        if (root == null) {
            val panel = LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(12), dp(8), dp(12), dp(5))
                background = GradientDrawable().apply {
                    setColor(this@JarvisOverlay.background)
                    cornerRadius = dp(8).toFloat()
                    setStroke(dp(1), Color.rgb(55, 58, 61))
                }
                elevation = dp(6).toFloat()
            }
            title = text(14f, accent, 2).apply { setTypeface(null, Typeface.BOLD); minimumHeight = dp(32) }
            panel.addView(title)
            var x = 0f; var y = 0f; var px = 0; var py = 0; var dragging = false
            val touchSlop = ViewConfiguration.get(context).scaledTouchSlop
            title!!.setOnTouchListener { v, e ->
                when (e.actionMasked) {
                    MotionEvent.ACTION_DOWN -> { x=e.rawX; y=e.rawY; px=params.x; py=params.y; dragging=false; true }
                    MotionEvent.ACTION_MOVE -> {
                        val dx = e.rawX - x
                        val dy = e.rawY - y
                        if (!dragging && (abs(dx) > touchSlop || abs(dy) > touchSlop)) dragging = true
                        if (dragging) {
                            val minY = statusBarHeight()
                            val dm = context.resources.displayMetrics
                            params.x=(px+dx).toInt().coerceIn(0, (dm.widthPixels-panel.width).coerceAtLeast(0))
                            params.y=(py+dy).toInt().coerceIn(minY, (dm.heightPixels-panel.height).coerceAtLeast(minY))
                            runCatching { manager.updateViewLayout(panel,params) }
                        }
                        true
                    }
                    MotionEvent.ACTION_UP -> {
                        if (!dragging) { v.performClick(); expanded=!expanded; render() }
                        dragging = false
                        true
                    }
                    MotionEvent.ACTION_CANCEL -> {
                        dragging = false
                        true
                    }
                    else -> true
                }
            }
            meter = ProgressBar(context, null, android.R.attr.progressBarStyleHorizontal).apply { max=100; progressTintList=android.content.res.ColorStateList.valueOf(accent) }
            panel.addView(meter,LinearLayout.LayoutParams(-1,dp(4)))
            transcript=text(14f,Color.WHITE,3)
            details=text(12f,Color.LTGRAY,2)
            answer=text(14f,Color.rgb(217,219,222),5)
            panel.addView(transcript); panel.addView(details); panel.addView(answer)
            controls=LinearLayout(context).apply { orientation=LinearLayout.HORIZONTAL }
            confirm=button("确认","confirm")
            cancel=button("取消","cancel")
            for (view in listOf(button("打开","open"),confirm!!,cancel!!,button("停止","stop"))) {
                controls!!.addView(view,LinearLayout.LayoutParams(0,dp(40),1f))
            }
            panel.addView(controls)
            try { manager.addView(panel,params); root=panel }
            catch (_: Exception) { return }
        }
        render()
    }

    private fun render() {
        val p=root ?: return
        val status=last["status"]?.toString().orEmpty()
        title?.text = "Jarvis · $status"
        meter?.progress = (((last["level"] as? Number)?.toDouble() ?: 0.0)*100).toInt().coerceIn(0, 100)
        transcript?.text = last["heard"]?.toString().orEmpty()
        details?.text = last["feedback"]?.toString().orEmpty()
        answer?.text = last["reply"]?.toString().orEmpty()
        val pending = last["pending"] == true
        val bodyVis = if (expanded || pending) View.VISIBLE else View.GONE
        val actionVis = if (pending) View.VISIBLE else View.GONE
        for (view in listOf(meter,transcript,details,answer,controls)) {
            if (view != null && view.visibility != bodyVis) view.visibility = bodyVis
        }
        if (confirm != null && confirm!!.visibility != actionVis) confirm!!.visibility = actionVis
        if (cancel != null && cancel!!.visibility != actionVis) cancel!!.visibility = actionVis
        val newWidth = if(expanded||pending)dp(284) else dp(176)
        val newX = params.x.coerceIn(0,(context.resources.displayMetrics.widthPixels-newWidth).coerceAtLeast(0))
        if (params.width != newWidth || params.x != newX) {
            params.width = newWidth
            params.x = newX
            runCatching { manager.updateViewLayout(p,params) }
        }
    }

    fun hide() {
        root?.let { runCatching { manager.removeViewImmediate(it) } }
        root=null
        title=null
        transcript=null
        details=null
        answer=null
        controls=null
        confirm=null
        cancel=null
        meter=null
    }
}
