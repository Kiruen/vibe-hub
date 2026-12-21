package com.capable.vibe_hub

import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.os.*
import android.net.Uri
import android.provider.Settings
import android.util.Log
import android.media.*
import android.speech.*
import android.speech.tts.*
import io.flutter.plugin.common.*
import java.util.Locale

class JarvisService : Service() {
    companion object {
        var onStop: (() -> Unit)? = null
        var instance: JarvisService? = null
        var onAction: ((String) -> Unit)? = null
        var onReady: (() -> Unit)? = null
    }
    private var wake: PowerManager.WakeLock? = null
    private var overlay: JarvisOverlay? = null
    var intentionalStop = false
    override fun onCreate() {
        super.onCreate()
        instance = this
        overlay = JarvisOverlay(this) { command ->
            if (command == "open") {
                startActivity(Intent(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                    .putExtra("jarvis_open", true))
            } else if (command == "stop") onStop?.invoke()
            else onAction?.invoke(command)
        }
    }
    fun display(value: Map<*, *>, show: Boolean) {
        if (show) overlay?.show(value) else overlay?.hide()
    }
    override fun onDestroy() {
        overlay?.hide()
        if (wake?.isHeld == true) wake?.release()
        instance = null
        if (!intentionalStop) onStop?.invoke()
        super.onDestroy()
    }
    override fun onBind(intent: Intent?) = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "stop") {
            onStop?.invoke()
            stopSelf()
            return START_NOT_STICKY
        }
        val id = "jarvis"
        if (Build.VERSION.SDK_INT >= 26) getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(id, "Jarvis", NotificationManager.IMPORTANCE_LOW))
        val stop = PendingIntent.getService(this, 0, Intent(this, JarvisService::class.java).setAction("stop"), PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, id) else Notification.Builder(this)
        val open = PendingIntent.getActivity(this, 1, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            .putExtra("jarvis_open",true), PendingIntent.FLAG_IMMUTABLE)
        try {
        startForeground(531, builder.setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("Jarvis 语音待命中").setOngoing(true).setContentIntent(open)
            .addAction(android.R.drawable.ic_media_pause, "停止", stop).build())
        if (wake?.isHeld != true) {
            wake = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"VibeHub:Jarvis")
            wake?.acquire()
        }
        onReady?.invoke()
        } catch (e: Exception) {
            Log.w("Jarvis","Foreground service failed: "+e.javaClass.simpleName)
            onStop?.invoke()
            stopSelf()
        }
        return START_NOT_STICKY
    }
}

class JarvisVoice(private val a: Activity, messenger: BinaryMessenger) {
    private val ch = MethodChannel(messenger, "vibe/jarvis")
    private val main = Handler(Looper.getMainLooper())
    private var rec: SpeechRecognizer? = null
    private var tts: TextToSpeech? = null
    private var permission: MethodChannel.Result? = null
    private var active = false
    private var foreground = true
    private var display: Map<*, *> = emptyMap<Any, Any>()
    private val pcm = JarvisPcm { bytes, error ->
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
    private val service = Intent(a, JarvisService::class.java)
    private val mic = android.Manifest.permission.RECORD_AUDIO
    init {
        ch.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "engines" -> {
                        fun engines(action: String) = a.packageManager.queryIntentServices(Intent(action), 0)
                            .associate { ComponentName(it.serviceInfo.packageName, it.serviceInfo.name).flattenToString() to it.loadLabel(a.packageManager).toString() }
                        result.success(mapOf("asr" to engines(RecognitionService.SERVICE_INTERFACE),
                            "tts" to engines(TextToSpeech.Engine.INTENT_ACTION_TTS_SERVICE)))
                    }
                    "overlayAllowed" -> result.success(Settings.canDrawOverlays(a))
                    "requestOverlay" -> {
                        a.startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,Uri.parse("package:"+a.packageName)))
                        result.success(null)
                    }
                    "display" -> {
                        display=call.arguments as Map<*, *>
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
                            if (a.checkSelfPermission(mic) == PackageManager.PERMISSION_GRANTED) permissionResult()
                            else a.requestPermissions(arrayOf(mic), 10914)
                        }
                    }
                    "listen" -> { if (active) listen(call.argument<String>("asr").orEmpty()); result.success(active) }
                    "speak" -> { speak(call); result.success(null) }
                    "quiet" -> { quiet(); result.success(null) }
                    "stop" -> { stop(); result.success(null) }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) { stop(); result.error("voice", e.javaClass.simpleName, null) }
        }
    }
    fun permissionResult() {
        val reply = permission ?: return
        permission = null
        active = a.checkSelfPermission(mic) == PackageManager.PERMISSION_GRANTED
        if (active) try {
            JarvisService.onStop = { stop(); ch.invokeMethod("stopped", null) }
            JarvisService.onAction = { ch.invokeMethod(it,null) }
            JarvisService.onReady = { render() }
            if (Build.VERSION.SDK_INT >= 26) a.startForegroundService(service) else a.startService(service)
        } catch (_: Exception) { stop() }
        reply.success(active)
    }
    private fun quiet() {
        generation++
        main.removeCallbacksAndMessages(null)
        pcm.stop()
        rec?.destroy(); rec = null
        tts?.stop(); tts?.shutdown(); tts = null
    }
    private fun stop() {
        active = false
        permission?.success(false); permission = null
        quiet()
        JarvisService.onStop = null
        JarvisService.onReady = null
        JarvisService.onAction = null
        JarvisService.instance?.display(display,false)
        JarvisService.instance?.intentionalStop = true
        a.stopService(service)
    }
    fun close() { stop(); ch.setMethodCallHandler(null) }
    private fun listen(engine: String) {
        quiet()
        val g = generation
        fun finish(text: String, error: Int, confidence: Double = -1.0) {
            if (generation != g) return
            Log.i("Jarvis","recognition finished error=$error chars=${text.length} confidence=$confidence")
            quiet()
            ch.invokeMethod("heard", mapOf("text" to text, "error" to error, "confidence" to confidence))
        }
        rec = if (engine.isEmpty()) SpeechRecognizer.createSpeechRecognizer(a.applicationContext)
            else SpeechRecognizer.createSpeechRecognizer(a.applicationContext, ComponentName.unflattenFromString(engine)!!)
        rec!!.setRecognitionListener(object : RecognitionListener {
            private var lastRms=0L
            override fun onReadyForSpeech(params: Bundle?) {
                if (generation==g) { Log.i("Jarvis","recognizer ready"); ch.invokeMethod("ready",null) }
            }
            override fun onBeginningOfSpeech() {
                if (generation==g) { Log.i("Jarvis","speech detected"); ch.invokeMethod("speech",null) }
            }
            override fun onRmsChanged(rmsdB: Float) {
                val now=SystemClock.elapsedRealtime()
                if (generation==g && now-lastRms>=180) {
                    lastRms=now; ch.invokeMethod("rms",rmsdB.toDouble())
                }
            }
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() { if(generation==g) ch.invokeMethod("speech",null) }
            override fun onEvent(eventType: Int, params: Bundle?) {}
            override fun onError(error: Int) = finish("", error)
            fun text(b: Bundle?) = b?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
            override fun onPartialResults(b: Bundle?) { if (generation == g) ch.invokeMethod("partial", text(b)) }
            override fun onResults(b: Bundle?) = finish(text(b), 0,
                b?.getFloatArray(SpeechRecognizer.CONFIDENCE_SCORES)?.firstOrNull()?.toDouble() ?: -1.0)
        })
        main.postDelayed({ finish("", 2) }, 45000)
        rec!!.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
            .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true))
    }
    private fun speak(call: MethodCall) {
        quiet()
        val g = generation
        fun finish(ok: Boolean) { main.post {
            if (generation == g) { quiet(); ch.invokeMethod("spoken", ok) }
        } }
        main.postDelayed({ finish(false) }, 90000)
        val engine = call.argument<String>("tts")?.substringBefore('/')?.takeIf { it.isNotEmpty() }
        tts = TextToSpeech(a.applicationContext, { status -> main.post {
            if (generation != g) return@post
            val voice = tts ?: return@post
            if (status != TextToSpeech.SUCCESS || voice.setLanguage(Locale.SIMPLIFIED_CHINESE) < 0) {
                finish(false); return@post
            }
            voice.setSpeechRate(call.argument<Double>("rate")!!.toFloat())
            voice.setOnUtteranceProgressListener(object: UtteranceProgressListener() {
                override fun onStart(id: String?) {}
                override fun onDone(id: String?) = finish(true)
                override fun onError(id: String?) = finish(false)
            })
            if (voice.speak(call.argument<String>("text").orEmpty(), TextToSpeech.QUEUE_FLUSH, null, "reply") == TextToSpeech.ERROR) finish(false)
        } }, engine)
    }
}
