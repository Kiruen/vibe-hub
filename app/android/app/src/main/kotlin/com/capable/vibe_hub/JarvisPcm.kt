package com.capable.vibe_hub

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.AudioDeviceInfo
import android.media.audiofx.AcousticEchoCanceler
import android.os.Build
import android.os.SystemClock
import android.util.Log

class JarvisPcm(private val preferred: () -> AudioDeviceInfo?,
    private val onRoute: (AudioDeviceInfo?) -> Unit, private val emit: (ByteArray?, String?) -> Unit) {
    @Volatile private var recorder: AudioRecord? = null
    @Volatile private var worker: Thread? = null
    private val lock = Any()

    fun updateRoute() {
        if (Build.VERSION.SDK_INT >= 23) runCatching { recorder?.setPreferredDevice(preferred()) }
    }

    fun start() {
        stop()
        val min = AudioRecord.getMinBufferSize(16000,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT)
        require(min > 0)
        val input = AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION,16000,
            AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT,maxOf(6400,min*2))
        try {
            check(input.state == AudioRecord.STATE_INITIALIZED)
            if(Build.VERSION.SDK_INT>=23) input.setPreferredDevice(preferred())
            input.startRecording()
            check(input.recordingState == AudioRecord.RECORDSTATE_RECORDING)
        } catch (e: Exception) {
            input.release()
            throw e
        }
        val echo=runCatching {
            if(AcousticEchoCanceler.isAvailable()) AcousticEchoCanceler.create(input.audioSessionId)?.apply { enabled=true } else null
        }.getOrNull()
        synchronized(lock) {
            recorder = input
        }
        val thread = Thread({
            val buffer=ByteArray(3200)
            try {
                var silenceReported=false
                var previousRoute=-2
                var consecutiveZeros=0
                var lastSilenceCheck=0L
                while (recorder===input) {
                    val n=input.read(buffer,0,buffer.size)
                    if(recorder!==input)break
                    if(n < 0) { emit(null,"录音读取异常"); break }
                    if(n == 0) {
                        consecutiveZeros++
                        if (consecutiveZeros > 50) { emit(null,"录音读取超时"); break }
                        Thread.sleep(10)
                        continue
                    }
                    consecutiveZeros = 0
                    if(Build.VERSION.SDK_INT>=23) {
                        val device=input.routedDevice
                        val routeId=device?.id ?: -1
                        if(routeId!=previousRoute) {
                            previousRoute=routeId
                            onRoute(device)
                        }
                    }
                    if(Build.VERSION.SDK_INT>=29) {
                        val now = SystemClock.elapsedRealtime()
                        if (now - lastSilenceCheck >= 1000L) {
                            lastSilenceCheck = now
                            if (input.activeRecordingConfiguration?.isClientSilenced==true) {
                                if(!silenceReported) {
                                    emit(null,"系统限制麦克风，可能有其他录音应用")
                                    silenceReported=true
                                }
                                break
                            }
                        }
                    }
                    emit(buffer.copyOf(n),null)
                }
            } catch (e: Exception) {
                if(recorder===input)emit(null,"麦克风读取失败")
                Log.w("Jarvis","PCM read failure: "+e.javaClass.simpleName)
            } finally {
                echo?.release()
                synchronized(lock) {
                    if(recorder===input) recorder=null
                    runCatching { input.stop() }
                    runCatching { input.release() }
                    if (worker === Thread.currentThread()) worker = null
                }
            }
        },"Jarvis-PCM")
        worker = thread
        try {
            thread.start()
        } catch (e: Exception) {
            synchronized(lock) {
                if (recorder === input) recorder = null
                if (worker === thread) worker = null
                echo?.release()
                runCatching { input.stop() }
                runCatching { input.release() }
            }
            throw e
        }
    }

    fun stop() {
        val thread: Thread?
        synchronized(lock) {
            val input = recorder
            recorder = null
            thread = worker
            if (input != null) runCatching { input.stop() }
        }
        if (thread != null && thread !== Thread.currentThread()) {
            runCatching { thread.join(350L) }
        }
    }
}
