package com.capable.vibe_hub

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.util.Log

/** Owns the communication route and audio focus for the duration of a Jarvis session. */
class JarvisAudioRoute(private val context: Context, private val handler: Handler, private val changed: () -> Unit) {
    private val manager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var active = false
    private var requestedDevice = -1
    private var originalMode = AudioManager.MODE_NORMAL
    private var changedMode = false
    private var legacySco = false
    private var focusGranted = false
    private var focusRequest: AudioFocusRequest? = null
    private var scoReceiver: BroadcastReceiver? = null
    private val focusListener = AudioManager.OnAudioFocusChangeListener { /* keep active; TTS/ASR handles interruptions */ }
    private val devices = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) = refresh()
        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) = refresh()
    }

    private fun priority(device: AudioDeviceInfo, requireInput: Boolean = false): Int = when (device.type) {
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_BLE_HEADSET -> 3
        AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_USB_HEADSET -> 2
        AudioDeviceInfo.TYPE_USB_DEVICE -> if (!requireInput || (Build.VERSION.SDK_INT >= 23 && device.isSource)) 1 else 0
        else -> 0
    }

    fun preferredInput(): AudioDeviceInfo? {
        if (Build.VERSION.SDK_INT < 23) return null
        return runCatching {
            manager.getDevices(AudioManager.GET_DEVICES_INPUTS)
                .filter { priority(it, requireInput = true) > 0 }
                .maxByOrNull { priority(it, requireInput = true) }
        }.getOrNull()
    }

    fun start() {
        if (active) return
        active = true
        originalMode = manager.mode
        changedMode = false
        requestFocus()
        if (Build.VERSION.SDK_INT >= 23) manager.registerAudioDeviceCallback(devices, handler)
        if (Build.VERSION.SDK_INT < 31) registerScoReceiver()
        refresh()
    }

    @Suppress("DEPRECATION")
    private fun requestFocus() {
        runCatching {
            val res = if (Build.VERSION.SDK_INT >= 26) {
                val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build(),
                    )
                    .setOnAudioFocusChangeListener(focusListener, handler)
                    .build()
                focusRequest = req
                manager.requestAudioFocus(req)
            } else {
                manager.requestAudioFocus(
                    focusListener,
                    AudioManager.STREAM_VOICE_CALL,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK,
                )
            }
            focusGranted = res == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        }
    }

    @Suppress("DEPRECATION")
    private fun abandonFocus() {
        if (!focusGranted && focusRequest == null) return
        runCatching {
            if (Build.VERSION.SDK_INT >= 26) {
                focusRequest?.let { manager.abandonAudioFocusRequest(it) }
                focusRequest = null
            } else {
                manager.abandonAudioFocus(focusListener)
            }
        }
        focusGranted = false
    }

    @Suppress("DEPRECATION")
    private fun registerScoReceiver() {
        if (scoReceiver != null) return
        val rx = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (active && intent?.action == AudioManager.ACTION_SCO_AUDIO_STATE_UPDATED) {
                    val state = intent.getIntExtra(AudioManager.EXTRA_SCO_AUDIO_STATE, AudioManager.SCO_AUDIO_STATE_ERROR)
                    if (state == AudioManager.SCO_AUDIO_STATE_DISCONNECTED) {
                        legacySco = false
                    }
                    changed()
                }
            }
        }
        runCatching {
            val filter = IntentFilter(AudioManager.ACTION_SCO_AUDIO_STATE_UPDATED)
            context.registerReceiver(rx, filter)
            scoReceiver = rx
        }
    }

    @Suppress("DEPRECATION")
    private fun refresh() {
        if (!active) return
        try {
            // Do not take audio mode away from a phone call.
            if (manager.mode == AudioManager.MODE_IN_CALL || manager.mode == AudioManager.MODE_RINGTONE) return
            if (Build.VERSION.SDK_INT >= 31) {
                val available = manager.availableCommunicationDevices
                val headset = available.filter { priority(it, requireInput = true) > 0 }
                    .maxByOrNull { priority(it, requireInput = true) }
                val target = headset ?: available.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                if (target != null) {
                    if (manager.mode != AudioManager.MODE_IN_COMMUNICATION) {
                        if (manager.mode == AudioManager.MODE_NORMAL) changedMode = true
                        manager.mode = AudioManager.MODE_IN_COMMUNICATION
                    }
                    if (requestedDevice != target.id || manager.communicationDevice?.id != target.id) {
                        val accepted = manager.setCommunicationDevice(target)
                        requestedDevice = if (accepted) target.id else -1
                        Log.i("Jarvis", "communication route type=${target.type} accepted=$accepted")
                    }
                }
            } else {
                val bluetooth = preferredInput()?.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO
                if (manager.mode != AudioManager.MODE_IN_COMMUNICATION) {
                    if (manager.mode == AudioManager.MODE_NORMAL) changedMode = true
                    manager.mode = AudioManager.MODE_IN_COMMUNICATION
                }
                if (bluetooth && !legacySco) {
                    manager.startBluetoothSco()
                    manager.isBluetoothScoOn = true
                    legacySco = true
                } else if (!bluetooth && legacySco) {
                    manager.stopBluetoothSco()
                    manager.isBluetoothScoOn = false
                    legacySco = false
                }
            }
        } catch (error: Exception) {
            Log.w("Jarvis", "audio route failed: " + error.javaClass.simpleName)
        }
        changed()
    }

    @Suppress("DEPRECATION")
    fun stop() {
        if (!active) return
        active = false
        if (Build.VERSION.SDK_INT >= 23) manager.unregisterAudioDeviceCallback(devices)
        scoReceiver?.let { runCatching { context.unregisterReceiver(it) } }
        scoReceiver = null
        runCatching {
            if (Build.VERSION.SDK_INT >= 31) {
                if (requestedDevice != -1) manager.clearCommunicationDevice()
            } else if (legacySco) {
                manager.stopBluetoothSco()
                manager.isBluetoothScoOn = false
            }
            if (changedMode && manager.mode == AudioManager.MODE_IN_COMMUNICATION) {
                manager.mode = originalMode
            }
        }
        abandonFocus()
        requestedDevice = -1
        changedMode = false
        legacySco = false
    }
}
