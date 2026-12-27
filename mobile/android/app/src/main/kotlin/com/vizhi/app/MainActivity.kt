package com.vizhi.app

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import com.vizhi.app.audio.AudioAdapter
import com.vizhi.app.camera.CameraAdapter
import com.vizhi.app.haptics.HapticAdapter
import com.vizhi.app.inference.InferenceAdapter
import com.vizhi.app.ai.CompanionGuideBrain
import com.vizhi.app.sensors.SensorAdapter
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val deviceChannelName = "com.vizhi.app/device"
    private val sensorEventChannelName = "com.vizhi.app/sensors"
    private val hwTriggerChannelName = "com.vizhi.app/hw_trigger"
    private var hwTriggerSink: EventChannel.EventSink? = null
    private val ocrExecutor = Executors.newSingleThreadExecutor()
    private val depthExecutor = Executors.newSingleThreadExecutor()
    private val currencyExecutor = Executors.newSingleThreadExecutor()
    private val audioExecutor = Executors.newSingleThreadExecutor()
    private val vlmExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var inferenceAdapterRef: InferenceAdapter? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val sensorAdapter = SensorAdapter(this)
        val hapticAdapter = HapticAdapter(this)
        val cameraAdapter = CameraAdapter(this)
        val audioAdapter = AudioAdapter(this)
        val inferenceAdapter = InferenceAdapter(this)
        val companionBrain = CompanionGuideBrain(this)
        inferenceAdapterRef = inferenceAdapter

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, sensorEventChannelName)
            .setStreamHandler(sensorAdapter)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, hwTriggerChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { hwTriggerSink = events }
                override fun onCancel(arguments: Any?) { hwTriggerSink = null }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, deviceChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getCapabilities" -> {
                        val combined = HashMap<String, Any>()
                        combined.putAll(sensorAdapter.getCapabilities())
                        combined["hasBackCamera"] = cameraAdapter.hasBackCamera()
                        combined["hasFlash"] = cameraAdapter.hasFlash()
                        combined["onDeviceSpeechAvailable"] =
                            audioAdapter.isOnDeviceRecognitionAvailable()
                        combined["inferenceRuntime"] = inferenceAdapter.runtimeName()
                        result.success(combined)
                    }
                    "checkInstalledModels" -> {
                        result.success(inferenceAdapter.checkInstalledModels())
                    }
                    "triggerHaptic" -> {
                        val pattern = call.argument<String>("pattern") ?: "soft"
                        hapticAdapter.trigger(pattern)
                        result.success(null)
                    }
                    "requestAudioFocus" -> {
                        val urgent = call.argument<Boolean>("urgent") ?: false
                        audioAdapter.requestFocus(urgent)
                        result.success(null)
                    }
                    "abandonAudioFocus" -> {
                        audioAdapter.abandonFocus()
                        result.success(true)
                    }
                    "applyAdaptiveVolume" -> {
                        audioExecutor.execute {
                            val out = audioAdapter.applyAdaptiveVolume()
                            mainHandler.post { result.success(out) }
                        }
                    }
                    "saveHelperNumber" -> {
                        val phone = (call.argument<String>("phone") ?: "").replace(Regex("[^0-9+]"), "")
                        getSharedPreferences("vizhi_prefs", MODE_PRIVATE).edit().putString("helper_phone", phone).apply()
                        result.success(phone)
                    }
                    "getHelperNumber" -> {
                        val phone = getSharedPreferences("vizhi_prefs", MODE_PRIVATE).getString("helper_phone", "") ?: ""
                        result.success(phone)
                    }
                    "saveVlmApiKey" -> {
                        val key = (call.argument<String>("apiKey") ?: "").trim()
                        getSharedPreferences("vizhi_prefs", MODE_PRIVATE).edit().putString("vlm_api_key", key).apply()
                        result.success(key.isNotEmpty())
                    }
                    "hasVlmApiKey" -> {
                        val key = getSharedPreferences("vizhi_prefs", MODE_PRIVATE).getString("vlm_api_key", "") ?: ""
                        result.success(key.isNotEmpty())
                    }
                    "askHybridVlm" -> {
                        val imagePath = call.argument<String>("imagePath") ?: ""
                        val question = call.argument<String>("question") ?: "Describe what is in front of me."
                        val lang = call.argument<String>("language") ?: "en"
                        val apiKey = getSharedPreferences("vizhi_prefs", MODE_PRIVATE).getString("vlm_api_key", "") ?: ""
                        if (apiKey.isBlank() || imagePath.isBlank()) {
                            result.success(null)
                        } else {
                            vlmExecutor.execute {
                                val answer = queryGeminiFlashVlm(apiKey, imagePath, question, lang)
                                mainHandler.post { result.success(answer) }
                            }
                        }
                    }
                    "launchBeMyEyes" -> {
                        val launch = packageManager.getLaunchIntentForPackage("com.bemyeyes.bemyeyes")
                        if (launch != null) {
                            launch.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(launch)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    }
                    "callHelper" -> {
                        val useWhatsApp = call.argument<Boolean>("whatsapp") == true
                        val phone = getSharedPreferences("vizhi_prefs", MODE_PRIVATE).getString("helper_phone", "") ?: ""
                        if (phone.isBlank()) {
                            result.success(false)
                        } else {
                            try {
                                val intent = if (useWhatsApp) {
                                    val digits = phone.replace(Regex("[^0-9]"), "")
                                    val intl = if (digits.length == 10) "91$digits" else digits
                                    android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse("https://wa.me/$intl"))
                                } else {
                                    android.content.Intent(android.content.Intent.ACTION_DIAL, android.net.Uri.parse("tel:$phone"))
                                }
                                intent.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                                result.success(true)
                            } catch (_: Throwable) {
                                result.success(false)
                            }
                        }
                    }
                    "setTorch" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        result.success(cameraAdapter.setTorch(enabled))
                    }
                    "recognizeTextTesseract" -> {
                        val imagePath = call.argument<String>("imagePath") ?: ""
                        val language = call.argument<String>("language") ?: "tam+eng"
                        ocrExecutor.execute {
                            val text = inferenceAdapter.recognizeTextTesseract(imagePath, language)
                            mainHandler.post { result.success(text) }
                        }
                    }
                    "classifyCurrencyFromPath" -> {
                        val imagePath = call.argument<String>("imagePath") ?: ""
                        currencyExecutor.execute {
                            val res = inferenceAdapter.classifyCurrencyFromPath(imagePath)
                            mainHandler.post { result.success(res) }
                        }
                    }
                    "runDepthFromBytes" -> {
                        val bytes = call.argument<ByteArray>("jpegBytes")
                        if (bytes == null || bytes.isEmpty()) {
                            result.success(null)
                        } else {
                            depthExecutor.execute {
                                val grid = inferenceAdapter.runDepthFromBytes(bytes)
                                mainHandler.post { result.success(grid) }
                            }
                        }
                    }
                    "runDepthInference" -> {
                        val handle = call.argument<String>("frameHandle") ?: ""
                        result.success(inferenceAdapter.runDepthInference(handle))
                    }
                    "runSegmentationInference" -> {
                        val handle = call.argument<String>("frameHandle") ?: ""
                        result.success(inferenceAdapter.runSegmentationInference(handle))
                    }
                    "synthesizeOfflineTts" -> {
                        val text = call.argument<String>("text") ?: ""
                        val localeId = call.argument<String>("localeId") ?: "ta-IN"
                        val speed = call.argument<Double>("speed") ?: 1.0
                        result.success(
                            audioAdapter.synthesizeOfflineSherpa(text, localeId, speed)
                        )
                    }
                    "askCompanionGuide" -> {
                        val imageBytes = call.argument<ByteArray>("imageBytes") ?: ByteArray(0)
                        val userMessage = call.argument<String>("userMessage") ?: ""
                        val motionSummary = call.argument<String>("motionSummary") ?: ""
                        val languageCode = call.argument<String>("languageCode") ?: "en-IN"
                        val isProactiveTick = call.argument<Boolean>("isProactiveTick") ?: false
                        companionBrain.askGuide(
                            imageBytes,
                            userMessage,
                            motionSummary,
                            languageCode,
                            isProactiveTick
                        ) { response ->
                            result.success(response)
                        }
                    }
                    "resetCompanionGuide" -> {
                        companionBrain.resetConversation()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        ocrExecutor.shutdown()
        depthExecutor.shutdown()
        currencyExecutor.shutdown()
        inferenceAdapterRef?.close()
        super.onDestroy()
    }


    private fun queryGeminiFlashVlm(apiKey: String, imagePath: String, question: String, lang: String): String? {
        return try {
            val file = java.io.File(imagePath)
            if (!file.exists()) return null
            val b64 = android.util.Base64.encodeToString(file.readBytes(), android.util.Base64.NO_WRAP)
            val langName = if (lang.startsWith("ta")) "Tamil" else "English"
            val prompt = "You are VIZHI, a calm assistive AI for a blind user. Answer in $langName in 2 to 3 short clear spoken sentences (no markdown or bullets). Describe objects, left/center/right position, colors, readable text, or expiry dates accurately. Never guess or invent distances or unclear details. User question: $question"

            val inlineData = org.json.JSONObject()
                .put("mime_type", "image/jpeg")
                .put("data", b64)
            val parts = org.json.JSONArray()
                .put(org.json.JSONObject().put("text", prompt))
                .put(org.json.JSONObject().put("inline_data", inlineData))
            val body = org.json.JSONObject()
                .put("contents", org.json.JSONArray().put(org.json.JSONObject().put("parts", parts)))

            val url = java.net.URL("https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=$apiKey")
            val conn = (url.openConnection() as java.net.HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 4000
                readTimeout = 6500
                doOutput = true
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
            }
            conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            if (conn.responseCode !in 200..299) return null
            val respStr = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            val root = org.json.JSONObject(respStr)
            val text = root.getJSONArray("candidates")
                .getJSONObject(0)
                .getJSONObject("content")
                .getJSONArray("parts")
                .getJSONObject(0)
                .getString("text")
                .trim()
            if (text.isBlank()) null else text
        } catch (_: Throwable) {
            null
        }
    }

    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        val code = event.keyCode
        if (code == android.view.KeyEvent.KEYCODE_VOLUME_UP ||
            code == android.view.KeyEvent.KEYCODE_HEADSETHOOK ||
            code == android.view.KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE) {
            if (hwTriggerSink != null) {
                if (event.action == android.view.KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                    mainHandler.post { hwTriggerSink?.success("voice_trigger") }
                }
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }
}