package com.vizhi.app.audio

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.speech.SpeechRecognizer
import androidx.core.content.ContextCompat
import java.io.File
import kotlin.math.log10
import kotlin.math.sqrt

class AudioAdapter(private val context: Context) {
    private val audioManager =
        context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var activeFocusRequest: AudioFocusRequest? = null

    fun isOnDeviceRecognitionAvailable(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            SpeechRecognizer.isOnDeviceRecognitionAvailable(context)
        } else {
            SpeechRecognizer.isRecognitionAvailable(context)
        }
    }

    fun isBluetoothAudioConnected(): Boolean {
        return try {
            val outs = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            outs.any { dev ->
                dev.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                    dev.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                    (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                        dev.type == AudioDeviceInfo.TYPE_BLE_HEADSET)
            }
        } catch (_: Throwable) {
            false
        }
    }

    /**
     * Samples ~120ms of ambient mic noise (only when RECORD_AUDIO is granted)
     * and smoothly adjusts STREAM_MUSIC volume:
     *   Quiet (< -38 dBFS) -> 55% | Moderate -> 75% | Loud traffic (> -22 dBFS) -> 92%
     */
    fun applyAdaptiveVolume(): HashMap<String, Any> {
        val btConnected = isBluetoothAudioConnected()
        val res = HashMap<String, Any>()
        res["bluetoothConnected"] = btConnected

        val hasMic = ContextCompat.checkSelfPermission(
            context, Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasMic) {
            res["adjusted"] = false
            res["ambientDb"] = -60.0
            res["targetPct"] = 70
            return res
        }

        val sampleRate = 16000
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuf <= 0) {
            res["adjusted"] = false
            return res
        }

        var recorder: AudioRecord? = null
        var db = -45.0
        try {
            recorder = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minBuf.coerceAtLeast(3840)
            )
            if (recorder.state == AudioRecord.STATE_INITIALIZED) {
                val buf = ShortArray(1920) // ~120ms at 16 kHz
                recorder.startRecording()
                val read = recorder.read(buf, 0, buf.size)
                recorder.stop()
                if (read > 0) {
                    var sumSq = 0.0
                    for (i in 0 until read) {
                        val norm = buf[i] / 32768.0
                        sumSq += norm * norm
                    }
                    val rms = sqrt(sumSq / read).coerceAtLeast(1e-6)
                    db = 20.0 * log10(rms)
                }
            }
        } catch (_: Throwable) {
            // Never crash if mic is busy with STT
        } finally {
            try { recorder?.release() } catch (_: Throwable) {}
        }

        val targetPct = when {
            db > -22.0 -> 92   // Loud street / bus stand
            db > -38.0 -> 75   // Normal indoor / walkway
            else -> 55         // Quiet room
        }
        try {
            val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
            val targetVol = ((maxVol * targetPct) / 100.0).toInt().coerceIn(1, maxVol)
            audioManager.setStreamVolume(AudioManager.STREAM_MUSIC, targetVol, 0)
            res["adjusted"] = true
        } catch (_: Throwable) {
            res["adjusted"] = false
        }
        res["ambientDb"] = db
        res["targetPct"] = targetPct
        return res
    }

    fun requestFocus(urgent: Boolean) {
        val gainType = if (urgent) {
            AudioManager.AUDIOFOCUS_GAIN_TRANSIENT
        } else {
            AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANCE_ACCESSIBILITY)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            val req = AudioFocusRequest.Builder(gainType)
                .setAudioAttributes(attrs)
                .setWillPauseWhenDucked(false)
                .build()
            activeFocusRequest = req
            audioManager.requestAudioFocus(req)
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(
                null,
                AudioManager.STREAM_MUSIC,
                gainType
            )
        }
    }

    fun abandonFocus() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            activeFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
            activeFocusRequest = null
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(null)
        }
    }

    fun synthesizeOfflineSherpa(
        text: String,
        localeId: String,
        speed: Double
    ): Boolean {
        val speechDir = File(context.filesDir, "models/speech")
        val modelFile = File(
            speechDir,
            if (localeId.startsWith("ta")) "tts_ta.onnx" else "tts_en.onnx"
        )
        if (!modelFile.exists() || text.isBlank()) {
            return false
        }
        return false
    }
}