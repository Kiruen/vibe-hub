package com.capable.vibe_hub

import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.*
import android.net.Uri
import android.provider.Settings
import android.util.Log
import android.media.*
import android.speech.*
import android.speech.tts.*
import io.flutter.plugin.common.*
import java.util.Locale
import java.util.concurrent.Executors

class JarvisService : Service() {
    companion object {
        @Volatile var onStop: (() -> Unit)? = null
        @Volatile var instance: JarvisService? = null
        @Volatile var onAction: ((String) -> Unit)? = null
        @Volatile var onReady: (() -> Unit)? = null
        @Volatile var activeSessionToken: Long = 0L
    }
    private var wake: PowerManager.WakeLock? = null
    private var overlay: JarvisOverlay? = null
    private var sessionToken: Long = 0L
    @Volatile var intentionalStop = false
    override fun onCreate() {
        super.onCreate()
        instance = this
        sessionToken = activeSessionToken
        overlay = JarvisOverlay(this) { command ->
            if (command == "open") {
                runCatching {
                    startActivity(Intent(this, MainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                        .putExtra("jarvis_open", true))
                }
            } else if (command == "stop") onStop?.invoke()
            else onAction?.invoke(command)
        }
    }
    fun display(value: Map<*, *>, show: Boolean) {
        if (show) overlay?.show(value) else overlay?.hide()
    }
    override fun onDestroy() {
        overlay?.hide()
        overlay = null
        if (wake?.isHeld == true) runCatching { wake?.release() }
        wake = null
        val isCurrent = instance === this
        if (isCurrent) instance = null
        if (!intentionalStop && sessionToken == activeSessionToken && isCurrent) onStop?.invoke()
        super.onDestroy()
    }
    override fun onBind(intent: Intent?) = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "stop") {
            intentionalStop = true
            onStop?.invoke()
            stopSelf()
            return START_NOT_STICKY
        }
        val incomingToken = intent?.getLongExtra("session_token", activeSessionToken) ?: activeSessionToken
        if (incomingToken != 0L) sessionToken = incomingToken
        val id = "jarvis"
        if (Build.VERSION.SDK_INT >= 26) getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(id, "Jarvis", NotificationManager.IMPORTANCE_LOW))
        val stop = PendingIntent.getService(this, 0, Intent(this, JarvisService::class.java).setAction("stop"), PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, id) else @Suppress("DEPRECATION") Notification.Builder(this)
        val open = PendingIntent.getActivity(this, 1, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            .putExtra("jarvis_open",true), PendingIntent.FLAG_IMMUTABLE)
        val notif = builder.setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("Jarvis 语音待命中").setOngoing(true).setContentIntent(open)
            .addAction(android.R.drawable.ic_media_pause, "停止", stop).build()
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(531, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(531, notif)
            }
            if (wake?.isHeld != true) {
                wake = getSystemService(PowerManager::class.java)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "VibeHub:Jarvis")
                    .apply { setReferenceCounted(false) }
                wake?.acquire(15L * 60L * 1000L)
            }
            onReady?.invoke()
        } catch (e: Exception) {
            Log.w("Jarvis","Foreground service failed: "+e.javaClass.simpleName)
            intentionalStop = true
            onStop?.invoke()
            stopSelf()
        }
        return START_NOT_STICKY
    }
}

class JarvisVoice(private val a: Activity, messenger: BinaryMessenger) {
    private val ch = MethodChannel(messenger, "vibe/jarvis")
    private val main = Handler(Looper.getMainLooper())
    private val keyWorker = Executors.newSingleThreadExecutor()
    private var rec: SpeechRecognizer? = null
    private var tts: TextToSpeech? = null
    private var readyTts = false
    private var ttsEngine: String? = null
    private var listenTimeoutRunnable: Runnable? = null
    private var speechTimeoutRunnable: Runnable? = null
    private var permission: MethodChannel.Result? = null
    private var active = false
    private var foreground = true
    private var display: Map<*, *> = emptyMap<Any, Any>()
    private val route: JarvisAudioRoute by lazy { JarvisAudioRoute(a.applicationContext, main) { pcm.updateRoute() } }
    private val pcm: JarvisPcm = JarvisPcm({ route.preferredInput() }, { device ->
        val type=device?.type ?: -1
        val label=when(type) {
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_BLE_HEADSET -> "蓝牙耳机麦克风"
            AudioDeviceInfo.TYPE_WIRED_HEADSET -> "有线耳机麦克风"
            AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_DEVICE -> "USB 麦克风"
            AudioDeviceInfo.TYPE_BUILTIN_MIC -> "手机麦克风"
            else -> "音频路由切换中"
        }
        main.post {
            if(active) {
                Log.i("Jarvis","actual microphone route type=$type")
                ch.invokeMethod("microphone",label)
            }
        }
    }) { bytes, error ->
        main.post {
            if (active) {
                if (error != null) ch.invokeMethod("pcmError",error)
                else ch.invokeMethod("pcm",bytes)
            }
        }
    }
    fun foreground(visible: Boolean) {
        foreground = visible
        ch.invokeMethod("overlayAllowed",Settings.canDrawOverlays(a))
        render()
    }
    fun open() { ch.invokeMethod("open",null) }
    private fun render() {
        JarvisService.instance?.display(display,active && !foreground && display["overlay"]==true)
    }
    private var generation = 0
    private var speechGeneration = 0
    private var closed = false
    private val service = Intent(a, JarvisService::class.java)
    private val mic = android.Manifest.permission.RECORD_AUDIO
    private val keyStore = JarvisKeyStore(a.applicationContext)
    init {
        ch.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "clipDirectory" -> result.success(java.io.File(a.noBackupFilesDir, "jarvis-clips").absolutePath)
                    "readModelKey" -> {
                        if (closed || keyWorker.isShutdown) { result.success(""); return@setMethodCallHandler }
                        runCatching {
                            keyWorker.execute {
                                val value = runCatching { keyStore.read() }.getOrDefault("")
                                main.post { if (!closed) result.success(value) }
                            }
                        }.onFailure { result.success("") }
                    }
                    "saveModelKey" -> {
                        if (closed || keyWorker.isShutdown) { result.success(false); return@setMethodCallHandler }
                        val secret = call.arguments as? String ?: ""
                        runCatching {
                            keyWorker.execute {
                                val ok = runCatching { keyStore.save(secret); true }.getOrDefault(false)
                                main.post { if (!closed) result.success(ok) }
                            }
                        }.onFailure { result.success(false) }
                    }
                    "engines" -> {
                        fun engines(action: String) = a.packageManager.queryIntentServices(Intent(action), 0)
                            .associate { ComponentName(it.serviceInfo.packageName, it.serviceInfo.name).flattenToString() to it.loadLabel(a.packageManager).toString() }
                        result.success(mapOf("asr" to engines(RecognitionService.SERVICE_INTERFACE),
                            "tts" to engines(TextToSpeech.Engine.INTENT_ACTION_TTS_SERVICE)))
                    }
                    "overlayAllowed" -> result.success(Settings.canDrawOverlays(a))
                    "requestOverlay" -> {
                        runCatching {
                            a.startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,Uri.parse("package:"+a.packageName)))
                        }
                        result.success(null)
                    }
                    "display" -> {
                        val map = call.arguments as? Map<*, *>
                        if (map == null) {
                            result.error("bad_args", "display expects a Map", null)
                            return@setMethodCallHandler
                        }
                        display = map
                        render()
                        result.success(null)
                    }
                    "pcmStart" -> {
                        quiet()
                        try {
                            if (active) pcm.start()
                            result.success(active)
                        } catch (_: Exception) {
                            result.error("pcm", "麦克风启动失败", null)
                        }
                    }
                    "pcmStop" -> { pcm.stop(); result.success(null) }
                    "start" -> {
                        if (permission != null) result.success(false)
                        else {
                            permission = result
                            val needed=mutableListOf<String>()
                            if(a.checkSelfPermission(mic)!=PackageManager.PERMISSION_GRANTED) needed.add(mic)
                            if(Build.VERSION.SDK_INT>=31 && a.checkSelfPermission(android.Manifest.permission.BLUETOOTH_CONNECT)!=PackageManager.PERMISSION_GRANTED
                                && !a.getPreferences(0).getBoolean("jarvisBluetoothAsked",false)) {
                                needed.add(android.Manifest.permission.BLUETOOTH_CONNECT)
                                a.getPreferences(0).edit().putBoolean("jarvisBluetoothAsked",true).apply()
                            }
                            if(needed.isEmpty()) permissionResult() else a.requestPermissions(needed.toTypedArray(),10914)
                        }
                    }
                    "listen" -> { if (active) listen(call.argument<String>("asr").orEmpty()); result.success(active) }
                    "speak" -> { speak(call); result.success(null) }
                    "stopSpeech" -> { stopSpeech(); result.success(null) }
                    "quiet" -> { quiet(); result.success(null) }
                    "stop" -> { stop(); result.success(null) }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) { result.error("voice", e.javaClass.simpleName, null) }
        }
    }
    fun permissionResult() {
        val reply = permission ?: return
        permission = null
        active = a.checkSelfPermission(mic) == PackageManager.PERMISSION_GRANTED
        if (active) try {
            val token = SystemClock.elapsedRealtimeNanos()
            JarvisService.activeSessionToken = token
            service.putExtra("session_token", token)
            JarvisService.onStop = { stop(); if (!closed) ch.invokeMethod("stopped", null) }
            JarvisService.onAction = { if (!closed) ch.invokeMethod(it,null) }
            JarvisService.onReady = { render() }
            if (Build.VERSION.SDK_INT >= 26) a.startForegroundService(service) else a.startService(service)
            route.start()
        } catch (_: Exception) { stop() }
        reply.success(active)
    }
    private fun quiet() {
        generation++
        listenTimeoutRunnable?.let { main.removeCallbacks(it) }
        listenTimeoutRunnable = null
        pcm.stop()
        rec?.destroy(); rec = null
        stopSpeech()
    }
    private fun stopSpeech() {
        speechGeneration++
        speechTimeoutRunnable?.let { main.removeCallbacks(it) }
        speechTimeoutRunnable = null
        tts?.stop()
        if (!readyTts || !active) releaseTts()
    }
    private fun releaseTts() {
        tts?.shutdown()
        tts = null
        readyTts = false
    }
    private fun stop() {
        active = false
        val pendingPerm = permission
        permission = null
        runCatching { pendingPerm?.success(false) }
        quiet()
        route.stop()
        JarvisService.activeSessionToken++
        JarvisService.onStop = null
        JarvisService.onReady = null
        JarvisService.onAction = null
        JarvisService.instance?.display(display,false)
        JarvisService.instance?.intentionalStop = true
        runCatching { a.stopService(service) }
    }
    fun close() {
        closed = true
        stop()
        keyWorker.shutdown()
        ch.setMethodCallHandler(null)
    }
    private fun listen(engine: String) {
        quiet()
        val g = generation
        fun finish(text: String, error: Int, confidence: Double = -1.0) {
            if (generation != g) return
            Log.i("Jarvis","recognition finished error=$error chars=${text.length} confidence=$confidence")
            quiet()
            if (!closed) ch.invokeMethod("heard", mapOf("text" to text, "error" to error, "confidence" to confidence))
        }
        if (!SpeechRecognizer.isRecognitionAvailable(a.applicationContext)) {
            finish("", SpeechRecognizer.ERROR_CLIENT)
            return
        }
        val component = if (engine.isEmpty()) null else ComponentName.unflattenFromString(engine)
        if (engine.isNotEmpty() && component == null) {
            finish("", SpeechRecognizer.ERROR_CLIENT)
            return
        }
        rec = if (component == null) SpeechRecognizer.createSpeechRecognizer(a.applicationContext)
            else SpeechRecognizer.createSpeechRecognizer(a.applicationContext, component)
        rec!!.setRecognitionListener(object : RecognitionListener {
            private var lastRms=0L
            override fun onReadyForSpeech(params: Bundle?) {
                if (generation==g) { Log.i("Jarvis","recognizer ready"); if (!closed) ch.invokeMethod("ready",null) }
            }
            override fun onBeginningOfSpeech() {
                if (generation==g) { Log.i("Jarvis","speech detected"); if (!closed) ch.invokeMethod("speech",null) }
            }
            override fun onRmsChanged(rmsdB: Float) {
                val now=SystemClock.elapsedRealtime()
                if (generation==g && now-lastRms>=180) {
                    lastRms=now; if (!closed) ch.invokeMethod("rms",rmsdB.toDouble())
                }
            }
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() { if(generation==g && !closed) ch.invokeMethod("speech",null) }
            override fun onEvent(eventType: Int, params: Bundle?) {}
            override fun onError(error: Int) = finish("", error)
            fun text(b: Bundle?) = b?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
            override fun onPartialResults(b: Bundle?) { if (generation == g && !closed) ch.invokeMethod("partial", text(b)) }
            override fun onResults(b: Bundle?) = finish(text(b), 0,
                b?.getFloatArray(SpeechRecognizer.CONFIDENCE_SCORES)?.firstOrNull()?.toDouble() ?: -1.0)
        })
        val timeout = Runnable { finish("", SpeechRecognizer.ERROR_SPEECH_TIMEOUT) }
        listenTimeoutRunnable = timeout
        main.postDelayed(timeout, 45000)
        rec!!.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
            .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true))
    }
    private fun speak(call: MethodCall) {
        if(call.argument<Boolean>("duplex") != true) quiet() else stopSpeech()
        val g = ++speechGeneration
        val rate = (call.argument<Number>("rate")?.toFloat() ?: 1.0f).coerceIn(0.5f, 2.0f)
        fun finish(ok: Boolean) { main.post {
            if (speechGeneration == g) {
                if (!ok) readyTts = false
                stopSpeech()
                if (!closed) ch.invokeMethod("spoken", ok)
            }
        } }
        val timeout = Runnable { finish(false) }
        speechTimeoutRunnable = timeout
        main.postDelayed(timeout, 90000)
        val engine = call.argument<String>("tts")?.substringBefore('/')?.takeIf { it.isNotEmpty() }
        val utterance = "reply-$g"
        fun play(voice: TextToSpeech) {
            voice.setSpeechRate(rate)
            voice.setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            voice.setOnUtteranceProgressListener(object: UtteranceProgressListener() {
                override fun onStart(id: String?) {
                    if (id == utterance) main.post {
                        if (speechGeneration == g && !closed) ch.invokeMethod("speechStarted", call.argument<Int>("requestId"))
                    }
                }
                override fun onDone(id: String?) { if (id == utterance) finish(true) }
                @Deprecated("Deprecated in Java")
                override fun onError(id: String?) { if (id == utterance) finish(false) }
                override fun onError(id: String?, errorCode: Int) { if (id == utterance) finish(false) }
            })
            if (voice.speak(call.argument<String>("text").orEmpty(), TextToSpeech.QUEUE_FLUSH, null, utterance) == TextToSpeech.ERROR) finish(false)
        }
        val warm = tts
        if (readyTts && warm != null && ttsEngine == engine) {
            play(warm)
            return
        }
        releaseTts()
        ttsEngine = engine
        tts = TextToSpeech(a.applicationContext, { status -> main.post {
            if (speechGeneration != g || closed) return@post
            val voice = tts ?: return@post
            if (status != TextToSpeech.SUCCESS || voice.setLanguage(Locale.SIMPLIFIED_CHINESE) < 0) {
                finish(false); return@post
            }
            readyTts = true
            play(voice)
        } }, engine)
    }
}
