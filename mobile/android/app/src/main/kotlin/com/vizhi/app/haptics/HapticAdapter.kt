package com.vizhi.app.haptics

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager

class HapticAdapter(private val context: Context) {
    private fun vibrator(): Vibrator {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val vm =
                context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
            vm.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
        }
    }

    fun trigger(pattern: String) {
        val v = vibrator()
        if (!v.hasVibrator()) return

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val effect = when (pattern) {
                "urgent" -> VibrationEffect.createWaveform(
                    longArrayOf(0, 120, 70, 140, 70, 160),
                    intArrayOf(0, 255, 0, 255, 0, 255),
                    -1
                )
                "dropoff" -> VibrationEffect.createWaveform(
                    longArrayOf(0, 220, 80, 90, 80, 220),
                    intArrayOf(0, 255, 0, 200, 0, 255),
                    -1
                )
                else -> VibrationEffect.createOneShot(
                    70,
                    VibrationEffect.DEFAULT_AMPLITUDE
                )
            }
            v.vibrate(effect)
        } else {
            @Suppress("DEPRECATION")
            when (pattern) {
                "urgent" -> v.vibrate(longArrayOf(0, 120, 70, 140), -1)
                "dropoff" -> v.vibrate(longArrayOf(0, 220, 80, 90, 80, 220), -1)
                else -> v.vibrate(70)
            }
        }
    }
}
