package com.capable.vibe_hub

import android.app.*
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.provider.Settings

/** Foreground service keeping VibeHub's floating ball alive across apps. */
class FloatingBallService : Service() {
    companion object {
        private const val CHANNEL_ID = "vibehub_floating_ball"
        private const val NOTIF_ID = 532
        const val ACTION_TOGGLE_PANEL = "toggle_panel"
        const val ACTION_STOP = "stop"

        @Volatile var instance: FloatingBallService? = null
        @Volatile var onEvent: ((String, Map<String, Any?>?) -> Unit)? = null
        @Volatile var screenInteractive: Boolean = true
        @Volatile var lastSnapshot: Map<*, *> = emptyMap<Any, Any>()
        @Volatile var lastJarvisState: Map<*, *> = emptyMap<Any, Any>()
    }

    private var overlay: VibeFloatingBallOverlay? = null
    private var jarvisOverlay: JarvisCaptionOverlay? = null
    private var screenReceiver: BroadcastReceiver? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        overlay = VibeFloatingBallOverlay(this) { event, args ->
            when (event) {
                "onOpenApp" -> launchMain()
                "onOpenJarvis" -> launchMain(openJarvis = true)
                "onOpenThread" -> launchMain(
                    hostId = args?.get("hostId")?.toString(),
                    threadId = args?.get("threadId")?.toString(),
                )
                else -> onEvent?.invoke(event, args)
            }
        }
        jarvisOverlay = JarvisCaptionOverlay(this) {
            launchMain(openJarvis = true)
        }
        if (!startForegroundNotification()) {
            stopSelf()
            return
        }
        screenInteractive = getSystemService(PowerManager::class.java)?.isInteractive != false
        overlay?.setScreenInteractive(screenInteractive)
        registerScreenReceiver()
        if (Settings.canDrawOverlays(this)) {
            overlay?.show()
            jarvisOverlay?.show()
            if (lastSnapshot.isNotEmpty()) overlay?.updateSnapshot(lastSnapshot)
            if (lastJarvisState.isNotEmpty()) {
                overlay?.setJarvisState(lastJarvisState)
                jarvisOverlay?.updateState(lastJarvisState)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                getSharedPreferences("vibe_floating_ball", MODE_PRIVATE)
                    .edit().putBoolean("enabled", false).apply()
                lastSnapshot = emptyMap<Any, Any>()
                lastJarvisState = emptyMap<Any, Any>()
                onEvent?.invoke("onFloatingBallStopped", null)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_TOGGLE_PANEL -> {
                overlay?.togglePanel()
            }
            else -> {
                if (Settings.canDrawOverlays(this)) {
                    overlay?.show()
                    jarvisOverlay?.show()
                } else {
                    stopSelf()
                    return START_NOT_STICKY
                }
            }
        }
        return START_STICKY
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        overlay?.onConfigurationChanged()
        jarvisOverlay?.onConfigurationChanged()
    }

    fun updateSnapshot(snapshot: Map<*, *>) {
        lastSnapshot = snapshot
        overlay?.updateSnapshot(snapshot)
    }

    fun setJarvisState(state: Map<*, *>) {
        lastJarvisState = state
        overlay?.setJarvisState(state)
        jarvisOverlay?.updateState(state)
    }

    fun applySettings() {
        overlay?.applySettings()
        jarvisOverlay?.applySettings()
    }

    fun resetPosition() {
        overlay?.resetPosition()
        jarvisOverlay?.resetPosition()
    }

    override fun onDestroy() {
        screenReceiver?.let { runCatching { unregisterReceiver(it) } }
        screenReceiver = null
        jarvisOverlay?.hide()
        jarvisOverlay = null
        overlay?.hide()
        overlay = null
        if (instance === this) instance = null
        super.onDestroy()
    }

    private fun registerScreenReceiver() {
        if (screenReceiver != null) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                val interactive = intent?.action != Intent.ACTION_SCREEN_OFF
                if (screenInteractive == interactive) return
                screenInteractive = interactive
                overlay?.setScreenInteractive(interactive)
                onEvent?.invoke("onScreenInteractive", mapOf("interactive" to interactive))
            }
        }
        runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(receiver, filter)
            }
            screenReceiver = receiver
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun launchMain(openJarvis: Boolean = false, hostId: String? = null, threadId: String? = null) {
        val intent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            if (openJarvis) putExtra("jarvis_open", true)
            if (!hostId.isNullOrEmpty() && !threadId.isNullOrEmpty()) {
                putExtra("open_host_id", hostId)
                putExtra("open_thread_id", threadId)
            }
        }
        runCatching { startActivity(intent) }
    }

    private fun startForegroundNotification(): Boolean {
        if (Build.VERSION.SDK_INT >= 26) {
            val nm = getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "VibeHub 悬浮球",
                    NotificationManager.IMPORTANCE_MIN,
                ).apply { setShowBadge(false) },
            )
        }
        val openApp = PendingIntent.getActivity(
            this, 10,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val togglePi = PendingIntent.getService(
            this, 11,
            Intent(this, FloatingBallService::class.java).setAction(ACTION_TOGGLE_PANEL),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val stopPi = PendingIntent.getService(
            this, 12,
            Intent(this, FloatingBallService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL_ID)
        else @Suppress("DEPRECATION") Notification.Builder(this)
        val notif = b.setSmallIcon(android.R.drawable.ic_menu_compass)
            .setContentTitle("VibeHub 悬浮球运行中")
            .setContentText("点击展开仪表盘，长按悬浮球对 Jarvis 说话")
            .setOngoing(true)
            .setContentIntent(openApp)
            .addAction(android.R.drawable.ic_menu_view, "面板", togglePi)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "关闭", stopPi)
            .build()

        return try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(NOTIF_ID, notif)
            }
            true
        } catch (e: Exception) {
            android.util.Log.w("VibeHub", "FloatingBall startForeground failed", e)
            false
        }
    }
}
