package com.capable.vibe_hub

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.AudioDeviceInfo
import android.media.audiofx.AcousticEchoCanceler
import android.os.Build
import android.util.Log

class JarvisPcm(private val preferred: () -> AudioDeviceInfo?,
    private val onRoute: (AudioDeviceInfo?) -> Unit, private val emit: (ByteArray?, String?) -> Unit) {
    @Volatile private var recorder: AudioRecord? = null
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
        recorder=input
        val echo=runCatching {
            if(AcousticEchoCanceler.isAvailable()) AcousticEchoCanceler.create(input.audioSessionId)?.apply { enabled=true } else null
        }.getOrNull()
        Thread({
            val buffer=ByteArray(3200)
            try {
                var silenceReported=false
                var previousRoute=-2
                while (recorder===input) {
                    val n=input.read(buffer,0,buffer.size)
                    if(recorder!==input)break
                    if(n<=0) { emit(null,"录音读取异常"); break }
                    if(Build.VERSION.SDK_INT>=23) {
                        val device=input.routedDevice
                        val routeId=device?.id ?: -1
                        if(routeId!=previousRoute) {
                            previousRoute=routeId
                            onRoute(device)
                        }
                    }
                    if(Build.VERSION.SDK_INT>=29 && input.activeRecordingConfiguration?.isClientSilenced==true){
                        if(!silenceReported) {
                            emit(null,"系统限制麦克风，可能有其他录音应用")
                            silenceReported=true
                        }
                        break
                    }
                    emit(buffer.copyOf(n),null)
                }
            } catch (e: Exception) {
                if(recorder===input)emit(null,"麦克风读取失败")
                Log.w("Jarvis","PCM read failure: "+e.javaClass.simpleName)
            } finally {
                echo?.release()
                synchronized(this) { if(recorder===input){ recorder=null; runCatching{input.stop()} } }
                input.release()
            }
        },"Jarvis-PCM").start()
    }

    @Synchronized fun stop() {
        val input=recorder ?: return
        recorder=null
        runCatching { input.stop() }
    }
}
