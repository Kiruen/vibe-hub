package com.capable.vibe_hub

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.util.Log

/** Owns the communication route for the duration of a Jarvis session. */
class JarvisAudioRoute(context: Context, private val handler: Handler, private val changed: () -> Unit) {
    private val manager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var active = false
    private var requestedDevice = -1
    private var originalMode = AudioManager.MODE_NORMAL
    private var legacySco = false
    private val devices = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) = refresh()
        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) = refresh()
    }

    private fun priority(device: AudioDeviceInfo): Int = when(device.type) {
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_BLE_HEADSET -> 3
        AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_USB_HEADSET -> 2
        AudioDeviceInfo.TYPE_USB_DEVICE -> 1
        else -> 0
    }

    fun preferredInput(): AudioDeviceInfo? {
        if (Build.VERSION.SDK_INT < 23) return null
        return runCatching {
            manager.getDevices(AudioManager.GET_DEVICES_INPUTS)
                .filter { priority(it)>0 }.maxByOrNull { priority(it) }
        }.getOrNull()
    }

    fun start() {
        if (active) return
        active = true
        originalMode = manager.mode
        if (Build.VERSION.SDK_INT >= 23) manager.registerAudioDeviceCallback(devices, handler)
        refresh()
    }

    @Suppress("DEPRECATION")
    private fun refresh() {
        if (!active) return
        try {
            // Do not take audio mode away from a phone call.
            if (manager.mode == AudioManager.MODE_IN_CALL || manager.mode == AudioManager.MODE_RINGTONE) return
            manager.mode = AudioManager.MODE_IN_COMMUNICATION
            if (Build.VERSION.SDK_INT >= 31) {
                val available=manager.availableCommunicationDevices
                val headset=available.filter { priority(it)>0 }.maxByOrNull { priority(it) }
                val target=headset ?: available.firstOrNull { it.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                if (target != null && (requestedDevice != target.id || manager.communicationDevice?.id != target.id)) {
                    val accepted=manager.setCommunicationDevice(target)
                    requestedDevice=if (accepted) target.id else -1
                    Log.i("Jarvis","communication route type=${target.type} accepted=$accepted")
                }
            } else {
                val bluetooth=preferredInput()?.type==AudioDeviceInfo.TYPE_BLUETOOTH_SCO
                if (bluetooth && !legacySco) {
                    manager.startBluetoothSco()
                    manager.isBluetoothScoOn=true
                    legacySco=true
                } else if (!bluetooth && legacySco) {
                    manager.stopBluetoothSco()
                    manager.isBluetoothScoOn=false
                    legacySco=false
                }
            }
        } catch (error: Exception) {
            Log.w("Jarvis","audio route failed: "+error.javaClass.simpleName)
        }
        changed()
    }

    @Suppress("DEPRECATION")
    fun stop() {
        if (!active) return
        active=false
        if (Build.VERSION.SDK_INT >= 23) manager.unregisterAudioDeviceCallback(devices)
        runCatching {
            if (Build.VERSION.SDK_INT >= 31) manager.clearCommunicationDevice()
            else if (legacySco) {
                manager.stopBluetoothSco()
                manager.isBluetoothScoOn=false
            }
            if(manager.mode==AudioManager.MODE_IN_COMMUNICATION) manager.mode=originalMode
        }
        requestedDevice=-1
        legacySco=false
    }
}
