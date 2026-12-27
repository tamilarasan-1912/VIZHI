package com.vizhi.app.inference

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.TensorBuffer
import com.googlecode.tesseract.android.TessBaseAPI
import java.io.File
import java.io.FileOutputStream

class InferenceAdapter(private val context: Context) {
    private var depthModel: CompiledModel? = null
    private var depthInputs: List<TensorBuffer>? = null
    private var depthOutputs: List<TensorBuffer>? = null
    private val depthLock = Any()

    private var currencyModel: CompiledModel? = null
    private var currencyInputs: List<TensorBuffer>? = null
    private var currencyOutputs: List<TensorBuffer>? = null
    private val currencyLock = Any()

    private val currencyLabels = listOf(
        "note_10", "note_20", "note_50", "note_100", "note_200", "note_500", "unknown_or_unclear"
    )
    private val currencyDenoms = listOf(10, 20, 50, 100, 200, 500, 0)

    fun runtimeName(): String = "LiteRT 2.5 (Android on-device)"

    private fun copyAssetIfMissing(assetRelPath: String, dest: File): Boolean {
        if (dest.exists() && dest.length() > 0L) return true
        dest.parentFile?.mkdirs()
        return try {
            context.assets.open(assetRelPath).use { input ->
                FileOutputStream(dest).use { output ->
                    input.copyTo(output)
                }
            }
            dest.exists() && dest.length() > 0L
        } catch (_: Exception) {
            false
        }
    }

    private fun ensureTessdataCopied(): Boolean {
        val tessDir = File(context.filesDir, "models/tessdata")
        val tamReady = copyAssetIfMissing(
            "flutter_assets/assets/tessdata/tam.traineddata",
            File(tessDir, "tam.traineddata")
        )
        copyAssetIfMissing(
            "flutter_assets/assets/tessdata/eng.traineddata",
            File(tessDir, "eng.traineddata")
        )
        return tamReady
    }

    private fun ensureDepthModelCopied(): File? {
        val dest = File(context.filesDir, "models/depth/midas_v21_small_int8.tflite")
        val ok = copyAssetIfMissing(
            "flutter_assets/assets/models/depth/midas_v21_small_int8.tflite",
            dest
        )
        return if (ok) dest else null
    }

    private fun ensureCurrencyModelCopied(): File? {
        val dest = File(context.filesDir, "models/currency/vizhi_inr_currency.tflite")
        val ok = copyAssetIfMissing(
            "flutter_assets/assets/models/currency/vizhi_inr_currency.tflite",
            dest
        )
        return if (ok) dest else null
    }

    fun checkInstalledModels(): Map<String, Boolean> {
        val tamReady = ensureTessdataCopied()
        val depthReady = ensureDepthModelCopied() != null
        val currencyReady = ensureCurrencyModelCopied() != null
        val modelsRoot = File(context.filesDir, "models")
        return mapOf(
            "detectorBundled" to true,
            "multiClassDetectorInstalled" to true,
            "depthModelInstalled" to depthReady,
            "currencyModelInstalled" to currencyReady,
            "segmentationModelInstalled" to
                File(modelsRoot, "segmentation/fastscnn_sidewalk_int8.tflite").exists(),
            "sherpaTamilSttInstalled" to
                File(modelsRoot, "speech/stt_ta.onnx").exists(),
            "sherpaTamilTtsInstalled" to
                File(modelsRoot, "speech/tts_ta.onnx").exists(),
            "tesseractTamilInstalled" to tamReady
        )
    }

    private fun decodeUprightBitmap(imagePath: String): Bitmap? {
        val opts = BitmapFactory.Options().apply {
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val raw = BitmapFactory.decodeFile(imagePath, opts) ?: return null
        val degrees = try {
            when (ExifInterface(imagePath).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL
            )) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        } catch (_: Exception) {
            0f
        }
        if (degrees == 0f) return raw
        val matrix = Matrix().apply { postRotate(degrees) }
        val rotated = Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, matrix, true)
        if (rotated != raw) raw.recycle()
        return rotated
    }

    private fun preprocessAndCheckSharpness(src: Bitmap): Bitmap? {
        // 1. Fast Laplacian sharpness probe (Fix #5: skip motion-blurred Tamil frames)
        val probeW = 160
        val probeH = ((src.height.toFloat() / src.width.coerceAtLeast(1)) * probeW).toInt().coerceIn(40, 160)
        val probe = Bitmap.createScaledBitmap(src, probeW, probeH, true)
        val pPix = IntArray(probeW * probeH)
        probe.getPixels(pPix, 0, probeW, 0, 0, probeW, probeH)
        if (probe != src) probe.recycle()

        val luma = IntArray(pPix.size)
        var lumaSum = 0L
        val hist = IntArray(256)
        for (i in pPix.indices) {
            val c = pPix[i]
            val y = ((77 * ((c shr 16) and 0xFF) + 150 * ((c shr 8) and 0xFF) + 29 * (c and 0xFF)) shr 8)
            luma[i] = y
            lumaSum += y
            hist[y]++
        }
        val meanLuma = lumaSum.toDouble() / luma.size.coerceAtLeast(1)

        var lapSum = 0.0
        var lapSq = 0.0
        var lapCnt = 0
        for (r in 1 until probeH - 1) {
            val row = r * probeW
            for (c in 1 until probeW - 1) {
                val v = (4 * luma[row + c] - luma[row + c - 1] - luma[row + c + 1] - luma[row - probeW + c] - luma[row + probeW + c]).toDouble()
                lapSum += v
                lapSq += v * v
                lapCnt++
            }
        }
        val meanLap = if (lapCnt > 0) lapSum / lapCnt else 0.0
        val lapVar = if (lapCnt > 0) (lapSq / lapCnt) - (meanLap * meanLap) else 0.0
        if (lapVar < 18.0 && meanLuma > 25.0) {
            src.recycle()
            return null // Blurry handheld frame: skip rather than speak garbled OCR
        }

        // 2. Low-light / low-contrast percentile stretch (Fix #4: fixes 100% dark OCR collapse)
        val total = pPix.size
        var acc = 0
        var p5 = 0
        var p95 = 255
        for (v in 0..255) {
            acc += hist[v]
            if (p5 == 0 && acc >= total * 5 / 100) p5 = v
            if (acc >= total * 95 / 100) { p95 = v; break }
        }
        val span = (p95 - p5).coerceAtLeast(1)
        if (meanLuma >= 90.0 && span >= 110) return src

        val w = src.width
        val h = src.height
        val full = IntArray(w * h)
        src.getPixels(full, 0, w, 0, 0, w, h)
        for (i in full.indices) {
            val c = full[i]
            val y = ((77 * ((c shr 16) and 0xFF) + 150 * ((c shr 8) and 0xFF) + 29 * (c and 0xFF)) shr 8)
            val stretched = (((y - p5) * 255) / span).coerceIn(0, 255)
            full[i] = (0xFF shl 24) or (stretched shl 16) or (stretched shl 8) or stretched
        }
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        out.setPixels(full, 0, w, 0, 0, w, h)
        src.recycle()
        return out
    }

    fun recognizeTextTesseract(imagePath: String, language: String): String? {
        if (imagePath.isBlank()) return null
        if (!ensureTessdataCopied()) return null

        val dataRoot = File(context.filesDir, "models")
        val engExists = File(dataRoot, "tessdata/eng.traineddata").exists()
        val langToUse = if (language.contains("eng") && !engExists) "tam" else language

        val rawBmp = decodeUprightBitmap(imagePath) ?: return null
        val bitmap = preprocessAndCheckSharpness(rawBmp) ?: return null
        val tess = TessBaseAPI()
        return try {
            val ok = tess.init(dataRoot.absolutePath, langToUse)
            if (!ok) return null
            tess.setPageSegMode(TessBaseAPI.PageSegMode.PSM_AUTO)
            tess.setImage(bitmap)
            tess.utF8Text?.trim()
        } catch (_: Exception) {
            null
        } finally {
            tess.recycle()
            bitmap.recycle()
        }
    }

    fun classifyCurrencyFromPath(imagePath: String): Map<String, Any>? {
        if (imagePath.isBlank()) return null
        val modelFile = ensureCurrencyModelCopied() ?: return null
        val upright = decodeUprightBitmap(imagePath) ?: return null
        val scaled = Bitmap.createScaledBitmap(upright, 224, 224, true)
        if (scaled != upright) upright.recycle()

        val pixels = IntArray(224 * 224)
        scaled.getPixels(pixels, 0, 224, 0, 0, 224, 224)
        scaled.recycle()

        val inputFloat = FloatArray(224 * 224 * 3)
        for (i in pixels.indices) {
            val p = pixels[i]
            val base = i * 3
            inputFloat[base] = ((p shr 16) and 0xFF) / 255.0f
            inputFloat[base + 1] = ((p shr 8) and 0xFF) / 255.0f
            inputFloat[base + 2] = (p and 0xFF) / 255.0f
        }

        synchronized(currencyLock) {
            return try {
                if (currencyModel == null) {
                    val m = CompiledModel.create(
                        modelFile.absolutePath,
                        CompiledModel.Options(Accelerator.CPU)
                    )
                    currencyModel = m
                    currencyInputs = m.createInputBuffers()
                    currencyOutputs = m.createOutputBuffers()
                }
                val m = currencyModel ?: return null
                val ins = currencyInputs ?: return null
                val outs = currencyOutputs ?: return null
                ins[0].writeFloat(inputFloat)
                m.run(ins, outs)
                val probs = outs[0].readFloat()
                if (probs.size < currencyLabels.size) return null

                var bestIdx = 0
                var bestProb = probs[0]
                for (i in 1 until currencyLabels.size) {
                    if (probs[i] > bestProb) {
                        bestProb = probs[i]
                        bestIdx = i
                    }
                }
                mapOf(
                    "label" to currencyLabels[bestIdx],
                    "denomination" to currencyDenoms[bestIdx],
                    "confidence" to bestProb.toDouble()
                )
            } catch (_: Exception) {
                null
            }
        }
    }

    fun runDepthFromBytes(jpegBytes: ByteArray): List<Double>? {
        if (jpegBytes.isEmpty()) return null
        val modelFile = ensureDepthModelCopied() ?: return null

        val raw = BitmapFactory.decodeByteArray(jpegBytes, 0, jpegBytes.size) ?: return null
        val scaled = Bitmap.createScaledBitmap(raw, 256, 256, true)
        if (scaled != raw) raw.recycle()

        val pixels = IntArray(256 * 256)
        scaled.getPixels(pixels, 0, 256, 0, 0, 256, 256)
        scaled.recycle()

        val inputFloat = FloatArray(256 * 256 * 3)
        for (i in pixels.indices) {
            val p = pixels[i]
            val base = i * 3
            inputFloat[base] = ((p shr 16) and 0xFF) / 255.0f
            inputFloat[base + 1] = ((p shr 8) and 0xFF) / 255.0f
            inputFloat[base + 2] = (p and 0xFF) / 255.0f
        }

        synchronized(depthLock) {
            return try {
                if (depthModel == null) {
                    val m = CompiledModel.create(
                        modelFile.absolutePath,
                        CompiledModel.Options(Accelerator.CPU)
                    )
                    depthModel = m
                    depthInputs = m.createInputBuffers()
                    depthOutputs = m.createOutputBuffers()
                }
                val m = depthModel ?: return null
                val ins = depthInputs ?: return null
                val outs = depthOutputs ?: return null
                ins[0].writeFloat(inputFloat)
                m.run(ins, outs)
                val out256 = outs[0].readFloat()
                if (out256.size < 256 * 256) return null

                val grid = ArrayList<Double>(32 * 32)
                for (gy in 0 until 32) {
                    for (gx in 0 until 32) {
                        var sum = 0.0
                        val y0 = gy * 8
                        val x0 = gx * 8
                        for (dy in 0 until 8) {
                            val row = (y0 + dy) * 256 + x0
                            for (dx in 0 until 8) {
                                sum += out256[row + dx].toDouble()
                            }
                        }
                        grid.add(sum / 64.0)
                    }
                }
                grid
            } catch (_: Exception) {
                null
            }
        }
    }

    fun runDepthInference(frameHandle: String): List<Double>? {
        val depthFile = ensureDepthModelCopied() ?: return null
        if (!depthFile.exists() || frameHandle.isBlank()) return null
        return null
    }

    fun runSegmentationInference(frameHandle: String): List<Int>? {
        val segFile = File(context.filesDir, "models/segmentation/fastscnn_sidewalk_int8.tflite")
        if (!segFile.exists() || frameHandle.isBlank()) return null
        return null
    }

    fun close() {
        synchronized(depthLock) {
            depthInputs?.forEach { try { it.close() } catch (_: Exception) {} }
            depthOutputs?.forEach { try { it.close() } catch (_: Exception) {} }
            try { depthModel?.close() } catch (_: Exception) {}
            depthInputs = null
            depthOutputs = null
            depthModel = null
        }
        synchronized(currencyLock) {
            currencyInputs?.forEach { try { it.close() } catch (_: Exception) {} }
            currencyOutputs?.forEach { try { it.close() } catch (_: Exception) {} }
            try { currencyModel?.close() } catch (_: Exception) {}
            currencyInputs = null
            currencyOutputs = null
            currencyModel = null
        }
    }
}