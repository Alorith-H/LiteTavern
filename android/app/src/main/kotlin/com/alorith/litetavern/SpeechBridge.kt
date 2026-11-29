package com.alorith.litetavern

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Android 系统语音识别（v0.49.0）。不接第三方语音服务。
 */
class SpeechBridge(private val activity: FlutterActivity) : RecognitionListener {
    private var recognizer: SpeechRecognizer? = null
    private var events: EventChannel.EventSink? = null
    private var pendingResult: MethodChannel.Result? = null
    private var pendingLocale: String = "zh-CN"

    val permissionCode = 4101

    fun attach(messenger: io.flutter.plugin.common.BinaryMessenger) {
        MethodChannel(messenger, "litetavern/speech").setMethodCallHandler { call, result ->
            when (call.method) {
                "isAvailable" -> result.success(
                    SpeechRecognizer.isRecognitionAvailable(activity)
                )
                "start" -> start(call.argument<String>("locale") ?: "zh-CN", result)
                "stop" -> {
                    stop()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, "litetavern/speech_events").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
                    events = sink
                }

                override fun onCancel(arguments: Any?) {
                    events = null
                    stop()
                }
            }
        )
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode != permissionCode) return
        val result = pendingResult
        pendingResult = null
        if (result == null) return
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            result.error("need_permission", "需要麦克风权限才能语音输入", null)
            return
        }
        begin(pendingLocale, result)
    }

    private fun start(locale: String, result: MethodChannel.Result) {
        if (!SpeechRecognizer.isRecognitionAvailable(activity)) {
            result.error("unavailable", "这台手机没有系统语音输入", null)
            return
        }
        val granted = ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            pendingResult = result
            pendingLocale = locale
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.RECORD_AUDIO),
                permissionCode
            )
            return
        }
        begin(locale, result)
    }

    private fun begin(locale: String, result: MethodChannel.Result) {
        stop()
        recognizer = SpeechRecognizer.createSpeechRecognizer(activity)
        recognizer?.setRecognitionListener(this)
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, locale)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }
        recognizer?.startListening(intent)
        result.success(true)
    }

    private fun stop() {
        recognizer?.stopListening()
        recognizer?.cancel()
        recognizer?.destroy()
        recognizer = null
    }

    private fun emit(text: String, isFinal: Boolean) {
        activity.runOnUiThread {
            events?.success(mapOf("text" to text, "final" to isFinal))
        }
    }

    override fun onReadyForSpeech(params: Bundle?) {}
    override fun onBeginningOfSpeech() {}
    override fun onRmsChanged(rmsdB: Float) {}
    override fun onBufferReceived(buffer: ByteArray?) {}
    override fun onEndOfSpeech() {}

    override fun onError(error: Int) {
        val code = when (error) {
            SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "need_permission"
            SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "network"
            SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "no_match"
            SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "busy"
            else -> "speech"
        }
        activity.runOnUiThread {
            events?.error(code, "语音输入失败", null)
        }
    }

    override fun onResults(results: Bundle?) {
        emit(firstText(results), true)
    }

    override fun onPartialResults(partialResults: Bundle?) {
        val text = firstText(partialResults)
        if (text.isNotEmpty()) emit(text, false)
    }

    private fun firstText(bundle: Bundle?): String {
        val list = bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
        if (list.isNullOrEmpty()) return ""
        return list[0] ?: ""
    }

    override fun onEvent(eventType: Int, params: Bundle?) {}
}
