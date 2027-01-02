package com.capable.vibe_hub

import android.app.Activity
import android.content.Intent
import android.content.IntentFilter
import android.content.ContentUris
import android.content.ContentValues
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.AlarmClock
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.ExecutorService
import android.speech.RecognizerIntent
import android.view.KeyEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

class MainActivity : FlutterActivity() {
    private var voice: JarvisVoice? = null
    private var floatingBallChannel: MethodChannel? = null
    private var einkChannel: MethodChannel? = null
    private var appChannelRef: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var mediaObserver: ContentObserver? = null
    private var mediaNotifyRunnable: Runnable? = null
    private var einkVolumePaging: Boolean = false
    private val VOICE_CHANNEL = "com.capable.vibe_hub/voice"
    private val APP_CHANNEL = "com.capable.vibe_hub/app"
    private val FLOATING_BALL_CHANNEL = "vibe/floating_ball"
    private val EINK_CHANNEL = "vibe/eink"
    private val REQ_VOICE = 10912
    private val REQ_PHOTO_PERM = 10913
    private val REQ_JARVIS_PERM = 10914
    private val REQ_CAPTURE = 10915
    private val screenshotPattern = Regex("screen[ _-]?(shot|capture)|截图|截屏|螢幕截圖|屏幕快照", RegexOption.IGNORE_CASE)
    private val savedImagePattern = Regex("weixin|wechat|mmexport|\\bqq\\b|qq_images|\\btim\\b|telegram|download|browser|chrome|edge|quark|weibo|bilibili|xiaohongshu|\\bxhs\\b|rednote|zhihu|douyin|tiktok|taobao|pinduoduo|xianyu|coolapk|vibehub|saved|pictures", RegexOption.IGNORE_CASE)
    private val cameraPathPattern = Regex("^dcim/camera(/|$)", RegexOption.IGNORE_CASE)
    private var pendingVoiceResult: MethodChannel.Result? = null
    private var permissionResult: MethodChannel.Result? = null
    private var captureResult: MethodChannel.Result? = null
    private val mediaWorker = Executors.newSingleThreadExecutor()
    private val thumbnailWorker = Executors.newSingleThreadExecutor()
    private val images = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
    private val permissions get() = when {
        Build.VERSION.SDK_INT >= 34 -> arrayOf("android.permission.READ_MEDIA_IMAGES", "android.permission.READ_MEDIA_VISUAL_USER_SELECTED")
        Build.VERSION.SDK_INT >= 33 -> arrayOf("android.permission.READ_MEDIA_IMAGES")
        else -> arrayOf("android.permission.READ_EXTERNAL_STORAGE")
    }

    private fun allowed() = Build.VERSION.SDK_INT < 23 ||
        permissions.any { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    private fun background(result: MethodChannel.Result, worker: ExecutorService = mediaWorker, work: () -> Any?) {
        if (worker.isShutdown || isDestroyed || isFinishing) {
            runCatching { result.error("CANCELLED", "Activity unavailable", null) }
            return
        }
        try {
            worker.execute {
                try {
                    val value = work()
                    runOnUiThread {
                        if (!isDestroyed && !isFinishing) runCatching { result.success(value) }
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        if (!isDestroyed && !isFinishing) runCatching { result.error("MEDIA", e.message, null) }
                    }
                }
            }
        } catch (_: Exception) {
            runCatching { result.error("CANCELLED", "Worker unavailable", null) }
        }
    }

    private fun videoThumbnail(url: String?, path: String?): ByteArray? {
        if (Build.VERSION.SDK_INT < 27) return null
        val retriever = MediaMetadataRetriever()
        try {
            if (url != null && Uri.parse(url).scheme in listOf("http", "https")) {
                retriever.setDataSource(url, emptyMap())
            } else if (path != null) {
                val clip = File(path).canonicalFile
                if (clip.parentFile?.parentFile != cacheDir.canonicalFile ||
                    clip.parentFile?.name?.startsWith("vibe_video_thumb_") != true ||
                    clip.name != "clip") return null
                clip.inputStream().use { retriever.setDataSource(it.fd) }
            } else return null

            val frame = retriever.getScaledFrameAtTime(
                0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 200, 140
            ) ?: return null
            return try {
                ByteArrayOutputStream().use { output ->
                    frame.compress(Bitmap.CompressFormat.JPEG, 78, output)
                    output.toByteArray()
                }
            } finally {
                frame.recycle()
            }
        } catch (_: Exception) {
            return null
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun sanitizeImageName(raw: String?): String {
        val cleaned = (raw ?: "").replace(Regex("[\\\\/:*?\"<>|]"), "_").trim()
        return if (cleaned.isEmpty()) "image_${System.currentTimeMillis()}.png" else cleaned.take(120)
    }

    private fun resolveImageMime(rawMime: String?, fileName: String): String {
        val m = rawMime?.trim()?.lowercase(Locale.ROOT)
        if (!m.isNullOrEmpty() && m.startsWith("image/")) return m
        val ext = fileName.substringAfterLast('.', "").lowercase(Locale.ROOT)
        val guessed = if (ext.isNotEmpty()) MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) else null
        return if (guessed != null && guessed.startsWith("image/")) guessed else "image/png"
    }

    private fun saveImageToGallery(name: String?, mime: String?, bytes: ByteArray): String {
        if (Build.VERSION.SDK_INT < 29) error("API < 29 fallback")
        val safeName = sanitizeImageName(name)
        val resolvedMime = resolveImageMime(mime, safeName)
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, safeName)
            put(MediaStore.Images.Media.MIME_TYPE, resolvedMime)
            put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/VibeHub")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(images, values) ?: error("无法创建相册条目")
        try {
            contentResolver.openOutputStream(uri)?.use { it.write(bytes) } ?: error("无法写入相册文件")
            val done = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
            contentResolver.update(uri, done, null, null)
            return "相册 Pictures/VibeHub/$safeName"
        } catch (e: Exception) {
            runCatching { contentResolver.delete(uri, null, null) }
            throw e
        }
    }

    private fun prepareSharedImage(name: String?, mime: String?, bytes: ByteArray): Pair<Uri, String> {
        val safeName = sanitizeImageName(name)
        val resolvedMime = resolveImageMime(mime, safeName)
        val dir = File(cacheDir, "shared_images").apply { mkdirs() }
        val now = System.currentTimeMillis()
        dir.listFiles()?.forEach { f ->
            if (f.isFile && now - f.lastModified() > 3600_000L) runCatching { f.delete() }
        }
        val outFile = File(dir, safeName)
        outFile.writeBytes(bytes)
        val uri = FileProvider.getUriForFile(this, "${packageName}.fileprovider", outFile)
        return Pair(uri, resolvedMime)
    }

    private fun queryMediaMaxId(): Long {
        val cols = arrayOf("_id")
        val cursor = if (Build.VERSION.SDK_INT >= 30) {
            runCatching {
                val args = Bundle().apply {
                    putString(android.content.ContentResolver.QUERY_ARG_SQL_SORT_ORDER, "_id DESC")
                    putInt(android.content.ContentResolver.QUERY_ARG_LIMIT, 1)
                }
                contentResolver.query(images, cols, args, null)
            }.getOrNull()
        } else null
        val c = cursor ?: contentResolver.query(images, cols, null, null, "_id DESC")
        c?.use {
            if (it.moveToNext()) return it.getLong(0)
        }
        return 0L
    }

    private fun recentSince(sinceSec: Long, afterId: Long, limit: Int): Map<String, Any> {
        val rows = mutableListOf<Map<String, Any>>()
        if (!allowed()) return mapOf("maxId" to afterId, "items" to rows)
        val safeLimit = limit.coerceIn(1, 50)
        val hasRel = Build.VERSION.SDK_INT >= 29
        val columns = if (hasRel) {
            arrayOf("_id", "_display_name", "date_added", "bucket_display_name", "mime_type", "relative_path")
        } else {
            arrayOf("_id", "_display_name", "date_added", "bucket_display_name", "mime_type")
        }
        val parts = mutableListOf("_size > 0")
        if (Build.VERSION.SDK_INT >= 29) parts.add("is_pending = 0")
        if (Build.VERSION.SDK_INT >= 30) parts.add("is_trashed = 0")
        val selectionArgs = if (afterId > 0) {
            parts.add("(date_added >= ? OR _id > ?)")
            arrayOf(sinceSec.coerceAtLeast(0L).toString(), afterId.toString())
        } else {
            parts.add("date_added >= ?")
            arrayOf(sinceSec.coerceAtLeast(0L).toString())
        }
        val selection = parts.joinToString(" AND ")
        var maxId = afterId
        val cursor = if (Build.VERSION.SDK_INT >= 30) {
            runCatching {
                val args = Bundle().apply {
                    putString(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
                    putStringArray(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, selectionArgs)
                    putString(android.content.ContentResolver.QUERY_ARG_SQL_SORT_ORDER, "date_added DESC, _id DESC")
                    putInt(android.content.ContentResolver.QUERY_ARG_LIMIT, safeLimit)
                }
                contentResolver.query(images, columns, args, null)
            }.getOrNull()
        } else null
        val c = cursor ?: contentResolver.query(images, columns, selection, selectionArgs, "date_added DESC, _id DESC")
        c?.use { cur ->
            var scanned = 0
            while (cur.moveToNext() && rows.size < safeLimit && scanned < safeLimit * 3) {
                scanned++
                val id = cur.getLong(0)
                if (id > maxId) maxId = id
                val name = cur.getString(1) ?: continue
                if (name.startsWith(".")) continue
                val bucket = cur.getString(3).orEmpty()
                val relPath = if (hasRel) cur.getString(5).orEmpty() else ""
                val lowerRel = relPath.lowercase(Locale.ROOT).replace('\\', '/')
                if (lowerRel.contains(".thumbnails") || lowerRel.contains(".trashed") ||
                    bucket.startsWith(".")) continue
                val combined = "$name $bucket $relPath"
                val shot = screenshotPattern.containsMatchIn(combined)
                val isCamera = cameraPathPattern.containsMatchIn(lowerRel)
                val isSavedFolder = !shot && !isCamera && (
                    savedImagePattern.containsMatchIn(combined) ||
                        lowerRel.startsWith("pictures/") ||
                        lowerRel.startsWith("download/") ||
                        lowerRel.startsWith("downloads/") ||
                        (lowerRel.startsWith("dcim/") && lowerRel.isNotEmpty())
                    )
                if (!shot && !isSavedFolder) continue
                rows.add(
                    mapOf(
                        "id" to id,
                        "name" to name,
                        "time" to cur.getLong(2),
                        "mime" to (cur.getString(4) ?: "image/jpeg"),
                        "shot" to shot,
                        "saved" to !shot,
                        "source" to if (shot) "screenshot" else "saved",
                        "bucket" to bucket,
                    )
                )
            }
        }
        if (maxId <= 0L) maxId = queryMediaMaxId()
        return mapOf("maxId" to maxId, "items" to rows)
    }

    private fun registerMediaObserver() {
        if (mediaObserver != null || !allowed()) return
        val observer = object : ContentObserver(mainHandler) {
            override fun onChange(selfChange: Boolean, uri: Uri?) {
                mediaNotifyRunnable?.let { mainHandler.removeCallbacks(it) }
                val runnable = Runnable {
                    if (!isDestroyed && !isFinishing) {
                        appChannelRef?.invokeMethod("mediaChanged", null)
                    }
                }
                mediaNotifyRunnable = runnable
                mainHandler.postDelayed(runnable, 350L)
            }
        }
        runCatching {
            contentResolver.registerContentObserver(images, true, observer)
            mediaObserver = observer
        }
    }

    private fun unregisterMediaObserver() {
        mediaNotifyRunnable?.let { mainHandler.removeCallbacks(it) }
        mediaNotifyRunnable = null
        mediaObserver?.let {
            runCatching { contentResolver.unregisterContentObserver(it) }
        }
        mediaObserver = null
    }

    private fun recent(onlyScreenshots: Boolean): List<Map<String, Any>> {
        val rows = mutableListOf<Map<String, Any>>()
        if (!allowed()) return rows
        val columns = arrayOf("_id", "_display_name", "date_added", "bucket_display_name", "mime_type")
        val since = if (onlyScreenshots) System.currentTimeMillis()/1000 - 120 else 0L
        contentResolver.query(images, columns, "date_added >= ? AND _size > 0",
            arrayOf(since.toString()), "date_added DESC, _id DESC")?.use { c ->
            while (c.moveToNext() && rows.size < 90) {
                val name = c.getString(1) ?: continue
                val bucket = c.getString(3).orEmpty()
                val shot = screenshotPattern.containsMatchIn("$name $bucket")
                if (onlyScreenshots && !shot) continue
                rows.add(mapOf("id" to c.getLong(0), "name" to name, "time" to c.getLong(2),
                    "mime" to (c.getString(4) ?: "image/jpeg"), "shot" to shot))
                if (onlyScreenshots) break
            }
        }
        return rows
    }

    private fun readBytes(uri: Uri): ByteArray {
        val input = contentResolver.openInputStream(uri) ?: error("无法读取附件")
        val out = ByteArrayOutputStream()
        input.use { stream ->
            val buffer = ByteArray(65536)
            while (true) {
                val n = stream.read(buffer)
                if (n < 0) break
                require(out.size() + n <= 15 * 1024 * 1024) { "附件超过 15MB" }
                out.write(buffer, 0, n)
            }
        }
        return out.toByteArray()
    }

    override fun onRequestPermissionsResult(code: Int, names: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, names, grants)
        if (code == REQ_JARVIS_PERM) voice?.permissionResult()
        if (code == REQ_PHOTO_PERM) {
            val granted = allowed()
            if (granted) registerMediaObserver()
            permissionResult?.success(granted)
            permissionResult = null
        }
    }

    override fun onDestroy() {
        unregisterMediaObserver()
        runCatching { permissionResult?.success(false) }
        permissionResult = null
        runCatching { pendingVoiceResult?.success("") }
        pendingVoiceResult = null
        runCatching { captureResult?.success(null) }
        captureResult = null
        FloatingBallService.onEvent = null
        floatingBallChannel = null
        einkChannel = null
        appChannelRef = null
        voice?.close()
        mediaWorker.shutdown()
        thumbnailWorker.shutdownNow()
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        voice?.foreground(true)
        registerMediaObserver()
        val prefs = getSharedPreferences("vibe_floating_ball", MODE_PRIVATE)
        if (prefs.getBoolean("enabled", false) && Settings.canDrawOverlays(this) &&
            FloatingBallService.instance == null
        ) {
            runCatching { startFloatingBall() }.onFailure {
                android.util.Log.w("VibeHub", "Could not restore floating ball", it)
            }
        }
        floatingBallChannel?.invokeMethod("onPermissionChanged", Settings.canDrawOverlays(this))
    }

    private fun startFloatingBall() {
        val intent = Intent(this, FloatingBallService::class.java)
        if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent) else startService(intent)
    }

    override fun onPause() {
        unregisterMediaObserver()
        voice?.foreground(false)
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLaunchExtras(intent)
    }

    private fun handleLaunchExtras(intent: Intent?) {
        if (intent == null) return
        if (intent.getBooleanExtra("jarvis_open", false)) {
            intent.removeExtra("jarvis_open")
            voice?.open()
        }
        val openHostId = intent.getStringExtra("open_host_id")
        val openThreadId = intent.getStringExtra("open_thread_id")
        if (!openHostId.isNullOrEmpty() && !openThreadId.isNullOrEmpty()) {
            intent.removeExtra("open_host_id")
            intent.removeExtra("open_thread_id")
            floatingBallChannel?.invokeMethod(
                "onOpenThread",
                mapOf("hostId" to openHostId, "threadId" to openThreadId),
            )
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (einkVolumePaging &&
            (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)
        ) {
            val dir = if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) "up" else "down"
            einkChannel?.invokeMethod("onVolumePage", dir)
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val eChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, EINK_CHANNEL)
        einkChannel = eChannel
        eChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "setEinkVolumePaging" -> {
                    einkVolumePaging = call.arguments == true
                    result.success(null)
                }
                "setDeskDashboard" -> {
                    val map = call.arguments as? Map<*, *>
                    val showOverLock = map?.get("showOverLock") == true
                    val keepScreenOn = map?.get("keepScreenOn") == true
                    runOnUiThread {
                        if (keepScreenOn) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        if (Build.VERSION.SDK_INT >= 27) {
                            setShowWhenLocked(showOverLock)
                            setTurnScreenOn(showOverLock)
                        } else {
                            @Suppress("DEPRECATION")
                            if (showOverLock) {
                                window.addFlags(
                                    WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                                        WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON,
                                )
                            } else {
                                window.clearFlags(
                                    WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                                        WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON,
                                )
                            }
                        }
                    }
                    result.success(null)
                }
                "getBatteryInfo" -> {
                    val intent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                    val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
                    val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
                    val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
                    val pct = if (level >= 0 && scale > 0) (level * 100 / scale) else -1
                    val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                        status == BatteryManager.BATTERY_STATUS_FULL
                    result.success(mapOf("level" to pct, "charging" to charging))
                }
                "openSystemAction" -> {
                    val target = (call.arguments as? String)?.trim()?.lowercase(Locale.ROOT) ?: ""
                    val candidates: List<Intent> = when (target) {
                        "battery" -> listOf(
                            Intent(Intent.ACTION_POWER_USAGE_SUMMARY),
                            Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS),
                            Intent(Settings.ACTION_SETTINGS),
                        )
                        "clock" -> listOfNotNull(
                            packageManager.getLaunchIntentForPackage("com.android.deskclock"),
                            packageManager.getLaunchIntentForPackage("com.google.android.deskclock"),
                            Intent(AlarmClock.ACTION_SHOW_ALARMS),
                            Intent(AlarmClock.ACTION_SHOW_TIMERS),
                        )
                        "calendar" -> listOf(
                            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_APP_CALENDAR),
                            Intent(Intent.ACTION_VIEW, Uri.parse("content://com.android.calendar/time")),
                        )
                        else -> emptyList()
                    }
                    var launched = false
                    for (intent in candidates) {
                        try {
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            if (intent.resolveActivity(packageManager) != null) {
                                startActivity(intent)
                                launched = true
                                break
                            }
                        } catch (_: Throwable) {
                        }
                    }
                    result.success(launched)
                }
                else -> result.notImplemented()
            }
        }
        voice = JarvisVoice(this, flutterEngine.dartExecutor.binaryMessenger)
        val fbChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FLOATING_BALL_CHANNEL)
        floatingBallChannel = fbChannel
        FloatingBallService.onEvent = { event, args ->
            runOnUiThread {
                if (event == "onJarvisHoldStart" || event == "onJarvisHoldRelease" ||
                    event == "onJarvisHoldCancel" || event == "onOpenJarvis" ||
                    event == "onOpenThread" || event == "onScreenInteractive" ||
                    event == "onFloatingBallStopped"
                ) {
                    fbChannel.invokeMethod(event, args)
                }
            }
        }
        fbChannel.setMethodCallHandler { call, result ->
            val prefs = getSharedPreferences("vibe_floating_ball", MODE_PRIVATE)
            when (call.method) {
                "isAllowed" -> result.success(Settings.canDrawOverlays(this))
                "isScreenInteractive" -> result.success(
                    getSystemService(android.os.PowerManager::class.java)?.isInteractive != false,
                )
                "requestPermission" -> {
                    runCatching {
                        startActivity(
                            Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                    }
                    result.success(null)
                }
                "isEnabled" -> result.success(
                    prefs.getBoolean("enabled", false) && Settings.canDrawOverlays(this),
                )
                "setEnabled" -> {
                    val enable = call.arguments == true
                    if (enable && !Settings.canDrawOverlays(this)) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    prefs.edit().putBoolean("enabled", enable).apply()
                    if (enable) {
                        val started = runCatching { startFloatingBall() }.isSuccess
                        if (!started) prefs.edit().putBoolean("enabled", false).apply()
                        result.success(started)
                    } else {
                        runCatching { stopService(Intent(this, FloatingBallService::class.java)) }
                        result.success(false)
                    }
                }
                "updateSnapshot" -> {
                    val data = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    FloatingBallService.lastSnapshot = data
                    FloatingBallService.instance?.updateSnapshot(data)
                    result.success(null)
                }
                "setJarvisState" -> {
                    val data = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    FloatingBallService.lastJarvisState = data
                    FloatingBallService.instance?.setJarvisState(data)
                    result.success(null)
                }
                "togglePanel" -> {
                    FloatingBallService.instance?.let {
                        val i = Intent(this, FloatingBallService::class.java)
                            .setAction(FloatingBallService.ACTION_TOGGLE_PANEL)
                        startService(i)
                    }
                    result.success(null)
                }
                "consumePendingLaunch" -> {
                    handleLaunchExtras(intent)
                    result.success(null)
                }
                "getSettings" -> {
                    result.success(
                        mapOf(
                            "jarvisHoldEnabled" to prefs.getBoolean("jarvisHoldEnabled", true),
                            "holdActivationMs" to prefs.getInt("holdActivationMs", 520).coerceIn(350, 900),
                            "hapticEnabled" to prefs.getBoolean("hapticEnabled", true),
                            "edgeSnapEnabled" to prefs.getBoolean("edgeSnapEnabled", true),
                            "ballSizeDp" to prefs.getInt("ballSizeDp", 60).coerceIn(48, 76),
                            "ballOpacity" to prefs.getFloat("ballOpacity", 0.92f).coerceIn(0.45f, 1.0f).toDouble(),
                            "panelFontPercent" to prefs.getInt("panelFontPercent", 100).coerceIn(85, 125),
                            "jarvisWindowEnabled" to prefs.getBoolean("jarvisWindowEnabled", true),
                            "jarvisWindowPinned" to prefs.getBoolean("jarvisWindowPinned", false),
                        ),
                    )
                }
                "updateSettings" -> {
                    val map = call.arguments as? Map<*, *>
                    if (map != null) {
                        val ed = prefs.edit()
                        (map["jarvisHoldEnabled"] as? Boolean)?.let { ed.putBoolean("jarvisHoldEnabled", it) }
                        (map["holdActivationMs"] as? Number)?.let { ed.putInt("holdActivationMs", it.toInt().coerceIn(350, 900)) }
                        (map["hapticEnabled"] as? Boolean)?.let { ed.putBoolean("hapticEnabled", it) }
                        (map["edgeSnapEnabled"] as? Boolean)?.let { ed.putBoolean("edgeSnapEnabled", it) }
                        (map["ballSizeDp"] as? Number)?.let { ed.putInt("ballSizeDp", it.toInt().coerceIn(48, 76)) }
                        (map["ballOpacity"] as? Number)?.let { ed.putFloat("ballOpacity", it.toFloat().coerceIn(0.45f, 1.0f)) }
                        (map["panelFontPercent"] as? Number)?.let { ed.putInt("panelFontPercent", it.toInt().coerceIn(85, 125)) }
                        (map["jarvisWindowEnabled"] as? Boolean)?.let { ed.putBoolean("jarvisWindowEnabled", it) }
                        (map["jarvisWindowPinned"] as? Boolean)?.let { ed.putBoolean("jarvisWindowPinned", it) }
                        ed.apply()
                        FloatingBallService.instance?.applySettings()
                    }
                    result.success(null)
                }
                "resetPosition" -> {
                    prefs.edit()
                        .remove("onRight").remove("yRatio").remove("xRatio")
                        .remove("ballFreeX").remove("ballFreeY")
                        .remove("jarvisWinX").remove("jarvisWinY")
                        .apply()
                    FloatingBallService.instance?.resetPosition()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vibe/updater")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canInstallPackages" -> {
                        val ok = if (Build.VERSION.SDK_INT >= 26) {
                            packageManager.canRequestPackageInstalls()
                        } else true
                        result.success(ok)
                    }
                    "openInstallPermissionSettings" -> {
                        if (Build.VERSION.SDK_INT >= 26) {
                            val i = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName"),
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            runCatching { startActivity(i) }
                        }
                        result.success(null)
                    }
                    "installApk" -> {
                        val path = call.arguments?.toString().orEmpty()
                        val file = File(path)
                        if (!file.exists()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val ok = runCatching {
                            val uri = if (Build.VERSION.SDK_INT >= 24) {
                                FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                            } else {
                                Uri.fromFile(file)
                            }
                            val i = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            startActivity(i)
                        }.isSuccess
                        result.success(ok)
                    }
                    else -> result.notImplemented()
                }
            }
        val appChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, APP_CHANNEL)
        appChannelRef = appChannel
        appChannel.setMethodCallHandler { call, result ->
                if (call.method == "draftDir") {
                    result.success(noBackupFilesDir.absolutePath)
                } else if (call.method == "photoPermission") {
                    if (allowed() || Build.VERSION.SDK_INT < 23) result.success(true)
                    else if (permissionResult != null) result.success(false)
                    else {
                        permissionResult = result
                        requestPermissions(permissions, REQ_PHOTO_PERM)
                    }
                } else if (call.method == "recent") {
                    background(result) { recent(call.arguments == true) }
                } else if (call.method == "recentSince") {
                    val since = (call.argument<Number>("since")?.toLong()) ?: (System.currentTimeMillis() / 1000 - 120)
                    val afterId = (call.argument<Number>("afterId")?.toLong()) ?: 0L
                    val limit = (call.argument<Number>("limit")?.toInt()) ?: 20
                    background(result) { recentSince(since, afterId, limit) }
                } else if (call.method == "videoThumb") {
                    background(result, thumbnailWorker) {
                        videoThumbnail(call.argument<String>("url"), call.argument<String>("path"))
                    }
                } else if (call.method == "thumb" || call.method == "imageBytes") {
                    val id = (call.arguments as Number).toLong()
                    background(result) {
                        val uri = ContentUris.withAppendedId(images, id)
                        if (call.method == "imageBytes") readBytes(uri) else {
                            val bmp = if (Build.VERSION.SDK_INT >= 29)
                                contentResolver.loadThumbnail(uri, android.util.Size(240,240), null)
                            else @Suppress("DEPRECATION") MediaStore.Images.Thumbnails.getThumbnail(contentResolver, id, 1, null)
                            if (bmp == null) error("无法生成缩略图")
                            try {
                                val out = ByteArrayOutputStream()
                                bmp.compress(Bitmap.CompressFormat.JPEG, 80, out)
                                out.toByteArray()
                            } finally {
                                bmp.recycle()
                            }
                        }
                    }
                } else if (call.method == "capture") {
                    if (captureResult != null) return@setMethodCallHandler result.error("BUSY","正在录制",null)
                    val audio = call.arguments == "audio"
                    val intent = Intent(if (audio) MediaStore.Audio.Media.RECORD_SOUND_ACTION else MediaStore.ACTION_VIDEO_CAPTURE)
                        .putExtra(MediaStore.EXTRA_SIZE_LIMIT, 15L * 1024 * 1024)
                        .putExtra(MediaStore.EXTRA_VIDEO_QUALITY, 0)
                    try {
                        captureResult = result
                        startActivityForResult(intent, REQ_CAPTURE)
                    } catch (e: Exception) {
                        captureResult = null
                        result.error("UNAVAILABLE", "未安装对应录制应用", null)
                    }
                } else if (call.method == "saveImage") {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("INVALID", "图片内容为空", null)
                    } else {
                        val name = call.argument<String>("name")
                        val mime = call.argument<String>("mime")
                        background(result) { saveImageToGallery(name, mime, bytes) }
                    }
                } else if (call.method == "shareImage") {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("INVALID", "图片内容为空", null)
                    } else {
                        val name = call.argument<String>("name")
                        val mime = call.argument<String>("mime")
                        mediaWorker.execute {
                            try {
                                val (uri, resolvedMime) = prepareSharedImage(name, mime, bytes)
                                runOnUiThread {
                                    if (isDestroyed || isFinishing) return@runOnUiThread
                                    try {
                                        val sendIntent = Intent(Intent.ACTION_SEND).apply {
                                            type = resolvedMime
                                            putExtra(Intent.EXTRA_STREAM, uri)
                                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                        }
                                        val chooser = Intent.createChooser(sendIntent, "分享图片")
                                        startActivity(chooser)
                                        runCatching { result.success(true) }
                                    } catch (e: Exception) {
                                        runCatching { result.error("SHARE", e.message, null) }
                                    }
                                }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    if (!isDestroyed && !isFinishing) {
                                        runCatching { result.error("SHARE", e.message, null) }
                                    }
                                }
                            }
                        }
                    }
                } else if (call.method == "moveToBackground") {
                    moveTaskToBack(true)
                    result.success(true)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, VOICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "startVoiceInput") {
                    if (pendingVoiceResult != null) {
                        result.error("BUSY", "Voice input already active", null)
                        return@setMethodCallHandler
                    }
                    val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                        putExtra(
                            RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                            RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
                        )
                        putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault().toLanguageTag())
                        putExtra(RecognizerIntent.EXTRA_PROMPT, "请说话，识别后自动填入输入框…")
                    }
                    try {
                        pendingVoiceResult = result
                        startActivityForResult(intent, REQ_VOICE)
                    } catch (e: Exception) {
                        pendingVoiceResult = null
                        result.error("UNAVAILABLE", "系统未安装语音识别服务", null)
                    }
                } else {
                    result.notImplemented()
                }
            }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_CAPTURE) {
            val cb = captureResult ?: return
            captureResult = null
            val uri = data?.data
            if (resultCode != Activity.RESULT_OK || uri == null) cb.success(null)
            else background(cb) {
                require(uri.scheme == "content") { "录制应用未返回可读文件" }
                val mime = contentResolver.getType(uri) ?: "application/octet-stream"
                val ext = android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(mime) ?: "bin"
                mapOf("name" to "capture_${System.currentTimeMillis()}.$ext", "mime" to mime, "bytes" to readBytes(uri))
            }
            return
        }
        if (requestCode == REQ_VOICE) {
            val cb = pendingVoiceResult
            pendingVoiceResult = null
            if (resultCode == Activity.RESULT_OK && data != null) {
                val matches = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                cb?.success(matches?.firstOrNull() ?: "")
            } else {
                cb?.success("")
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }
}
