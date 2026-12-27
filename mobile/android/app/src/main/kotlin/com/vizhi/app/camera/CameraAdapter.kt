package com.vizhi.app.camera

import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager

class CameraAdapter(private val context: Context) {
    private val cameraManager =
        context.getSystemService(Context.CAMERA_SERVICE) as CameraManager

    private fun backCameraId(): String? {
        return try {
            cameraManager.cameraIdList.firstOrNull { id ->
                val chars = cameraManager.getCameraCharacteristics(id)
                chars.get(CameraCharacteristics.LENS_FACING) ==
                    CameraCharacteristics.LENS_FACING_BACK
            }
        } catch (_: Exception) {
            null
        }
    }

    fun hasBackCamera(): Boolean = backCameraId() != null

    fun hasFlash(): Boolean {
        val id = backCameraId() ?: return false
        return try {
            cameraManager.getCameraCharacteristics(id)
                .get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
        } catch (_: Exception) {
            false
        }
    }

    fun getIntrinsics(): Map<String, Double> {
        val id = backCameraId() ?: return emptyMap()
        return try {
            val chars = cameraManager.getCameraCharacteristics(id)
            val focals = chars.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)
            val size = chars.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
            val out = HashMap<String, Double>()
            if (focals != null && focals.isNotEmpty()) {
                out["focalLengthMm"] = focals[0].toDouble()
            }
            if (size != null) {
                out["sensorWidthMm"] = size.width.toDouble()
                out["sensorHeightMm"] = size.height.toDouble()
            }
            out
        } catch (_: Exception) {
            emptyMap()
        }
    }

    fun setTorch(enabled: Boolean): Boolean {
        val id = backCameraId() ?: return false
        return try {
            cameraManager.setTorchMode(id, enabled)
            true
        } catch (_: Exception) {
            false
        }
    }
}
