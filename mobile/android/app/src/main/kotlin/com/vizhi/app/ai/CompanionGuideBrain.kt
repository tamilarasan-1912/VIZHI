package com.vizhi.app.ai

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

class CompanionGuideBrain(private val context: Context) {
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val historyLock = Any()
    private val history = ArrayList<Pair<String, String>>() // (userText, assistantText)
    private val maxHistoryTurns = 6

    private fun readSavedApiKey(): String {
        val prefNames = listOf("vizhi_prefs", "vizhi_vlm_prefs", "vizhi_settings", "FlutterSharedPreferences")
        val keyNames = listOf("gemini_api_key", "vlm_api_key", "flutter.gemini_api_key", "flutter.vlm_api_key")
        for (pName in prefNames) {
            val prefs = context.getSharedPreferences(pName, Context.MODE_PRIVATE)
            for (kName in keyNames) {
                val value = prefs.getString(kName, null)?.trim()
                if (!value.isNullOrEmpty()) return value
            }
        }
        return ""
    }

    fun resetConversation() {
        synchronized(historyLock) {
            history.clear()
        }
    }

    private fun compressFrame(rawBytes: ByteArray): ByteArray {
        return try {
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, opts)
            var sample = 1
            val maxDim = maxOf(opts.outWidth, opts.outHeight)
            while (maxDim / sample > 640) sample *= 2
            val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sample }
            val bmp = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, decodeOpts) ?: return rawBytes
            val out = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.JPEG, 72, out)
            bmp.recycle()
            out.toByteArray()
        } catch (_: Exception) {
            rawBytes
        }
    }

    fun askGuide(
        imageBytes: ByteArray,
        userMessage: String,
        motionSummary: String,
        languageCode: String,
        isProactiveTick: Boolean,
        callback: (Map<String, Any>) -> Unit
    ) {
        val apiKey = readSavedApiKey()
        if (apiKey.isEmpty()) {
            mainHandler.post {
                callback(mapOf("ok" to false, "reason" to "no_key", "reply" to ""))
            }
            return
        }

        executor.execute {
            try {
                val jpegBytes = compressFrame(imageBytes)
                val b64 = Base64.encodeToString(jpegBytes, Base64.NO_WRAP)
                val isTamil = languageCode.startsWith("ta", ignoreCase = true)

                val langRule = if (isTamil) {
                    "Reply ONLY in natural, warm, everyday spoken Tamil (simple words a blind friend in Tamil Nadu understands immediately)."
                } else {
                    "Reply in natural, calm, concise Indian English."
                }

                val proactiveRule = if (isProactiveTick) {
                    "This is an automatic live check-in. If the scene and moving people/obstacles have NOT meaningfully changed since your last message and there is no new hazard or useful update, reply with the EXACT token NO_CHANGE and nothing else."
                } else {
                    "The user just spoke directly to you. Answer their exact question using the live frame, motion tracker data, and prior conversation."
                }

                val systemPrompt = """
                    You are VIZHI, a warm, calm, highly observant sighted friend walking right beside a blind person. You do not have a body, so your voice guides them clearly.
                    Rules:
                    - $langRule
                    - Speak directly to the user in 1 to 2 short sentences (under 35 words). Never say "In this image I see" or "The photo shows".
                    - Combine the camera view with the live motion tracker context below. Mention approaching people or vehicles with approximate seconds to pass and which side (left, right, straight) looks clearest.
                    - Never promise a street or step is 100% safe without their white cane or ears. If the image is blurry, dark, or blocked, say so honestly.
                    - $proactiveRule
                """.trimIndent()

                val contents = JSONArray()
                synchronized(historyLock) {
                    for ((u, a) in history) {
                        contents.put(JSONObject().apply {
                            put("role", "user")
                            put("parts", JSONArray().put(JSONObject().put("text", u)))
                        })
                        contents.put(JSONObject().apply {
                            put("role", "model")
                            put("parts", JSONArray().put(JSONObject().put("text", a)))
                        })
                    }
                }

                val turnPrompt = buildString {
                    append("LIVE MOTION TRACKER: ")
                    append(if (motionSummary.isBlank()) "No moving objects tracked." else motionSummary)
                    append("\nUSER: ")
                    append(if (userMessage.isBlank()) "Guide me on what is ahead right now." else userMessage)
                }

                val userParts = JSONArray()
                    .put(JSONObject().put("text", turnPrompt))
                    .put(JSONObject().put("inline_data", JSONObject().apply {
                        put("mime_type", "image/jpeg")
                        put("data", b64)
                    }))

                contents.put(JSONObject().apply {
                    put("role", "user")
                    put("parts", userParts)
                })

                val payload = JSONObject().apply {
                    put("system_instruction", JSONObject().put(
                        "parts", JSONArray().put(JSONObject().put("text", systemPrompt))
                    ))
                    put("contents", contents)
                    put("generationConfig", JSONObject().apply {
                        put("temperature", 0.3)
                        put("maxOutputTokens", 110)
                    })
                }

                val endpoint = URL("https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=$apiKey")
                val conn = (endpoint.openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 4500
                    readTimeout = 6500
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json; charset=utf-8")
                }

                OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { it.write(payload.toString()) }
                val code = conn.responseCode
                val stream = if (code in 200..299) conn.inputStream else conn.errorStream
                val body = BufferedReader(InputStreamReader(stream, Charsets.UTF_8)).use { it.readText() }
                conn.disconnect()

                if (code !in 200..299) {
                    mainHandler.post {
                        callback(mapOf("ok" to false, "reason" to "http_$code", "reply" to ""))
                    }
                    return@execute
                }

                val json = JSONObject(body)
                val reply = json.optJSONArray("candidates")
                    ?.optJSONObject(0)
                    ?.optJSONObject("content")
                    ?.optJSONArray("parts")
                    ?.optJSONObject(0)
                    ?.optString("text", "")
                    ?.trim() ?: ""

                if (reply.isEmpty() || reply.equals("NO_CHANGE", ignoreCase = true)) {
                    mainHandler.post {
                        callback(mapOf("ok" to true, "silent" to true, "reply" to ""))
                    }
                    return@execute
                }

                synchronized(historyLock) {
                    val shortUser = if (isProactiveTick) "[Live check-in] $motionSummary" else userMessage
                    history.add(shortUser to reply)
                    while (history.size > maxHistoryTurns) history.removeAt(0)
                }

                mainHandler.post {
                    callback(mapOf("ok" to true, "silent" to false, "reply" to reply))
                }
            } catch (e: Exception) {
                mainHandler.post {
                    callback(mapOf("ok" to false, "reason" to (e.javaClass.simpleName), "reply" to ""))
                }
            }
        }
    }
}