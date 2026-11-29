package com.alorith.litetavern

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * Android 系统语音识别（v0.49.0 / v0.50.0 修复）。不接第三方语音服务。
 *
 * 两条路径：
 * 1. 应用内 SpeechRecognizer（保留 partial results）；
 * 2. HyperOS / MIUI 上权限已授予却回调 ERROR_INSUFFICIENT_PERMISSIONS，
 *    或识别器创建 / 启动失败时，退回系统 RECOGNIZE_SPEECH UI
 *    （只有最终结果，没有 partial）。
 */
class SpeechBridge(private val activity: Activity) :
    RecognitionListener,
    PluginRegistry.RequestPermissionsResultListener,
    PluginRegistry.ActivityResultListener {

    private var recognizer: SpeechRecognizer? = null
    private var events: EventChannel.EventSink? = null
    private var pendingResult: MethodChannel.Result? = null
    private var pendingLocale: String = "zh-CN"
    private var currentLocale: String = "zh-CN"
    private var awaitingSystemResult: Boolean = false

    val permissionCode = 4101
    private val systemSpeechRequestCode = 4102

    fun attach(messenger: io.flutter.plugin.common.BinaryMessenger) {
        MethodChannel(messenger, "litetavern/speech").setMethodCallHandler { call, result ->
            when (call.method) {
                "isAvailable" -> result.success(
                    SpeechRecognizer.isRecognitionAvailable(activity) ||
                        canResolveSystemRecognizer()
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

    private fun start(locale: String, result: MethodChannel.Result) {
        currentLocale = locale
        // 应用内识别器不可用时，系统 UI 自己负责录音权限，直接走兜底。
        if (!SpeechRecognizer.isRecognitionAvailable(activity)) {
            if (launchSystemRecognizer(locale)) {
                result.success(true)
            } else {
                result.error("unavailable", "这台手机没有系统语音输入", null)
            }
            return
        }
        if (!hasRecordAudio()) {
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
        currentLocale = locale
        val created = try {
            SpeechRecognizer.createSpeechRecognizer(activity)
        } catch (e: Exception) {
            null
        }
        if (created == null) {
            // 已授权但识别器创建失败（HyperOS 常见）→ 系统 UI 兜底。
            if (launchSystemRecognizer(locale)) {
                result.success(true)
            } else {
                result.error("speech", "语音识别启动失败", null)
            }
            return
        }
        recognizer = created
        created.setRecognitionListener(this)
        try {
            created.startListening(buildRecognizerIntent(locale, partialResults = true))
        } catch (e: Exception) {
            stop()
            if (launchSystemRecognizer(locale)) {
                result.success(true)
            } else {
                result.error("speech", "语音识别启动失败", null)
            }
            return
        }
        result.success(true)
    }

    private fun stop() {
        recognizer?.stopListening()
        recognizer?.cancel()
        recognizer?.destroy()
        recognizer = null
    }

    private fun hasRecordAudio(): Boolean =
        ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED

    // ------------------------------------------------------ 权限回调 --

    /**
     * 由 ActivityPluginBinding 分发；和 MainActivity 的 override 双保险。
     * pendingResult 只会被消费一次。
     */
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ): Boolean {
        if (requestCode != permissionCode) return false
        handlePermissionResult(grantResults)
        return true
    }

    /** 保留旧入口：MainActivity.onRequestPermissionsResult 仍可直接转发。 */
    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode != permissionCode) return
        handlePermissionResult(grantResults)
    }

    private fun handlePermissionResult(grantResults: IntArray) {
        val result = pendingResult ?: return
        pendingResult = null
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            result.error("need_permission", "需要麦克风权限才能语音输入", null)
            return
        }
        begin(pendingLocale, result)
    }

    // -------------------------------------------------- 系统 UI 兜底 --

    private fun buildRecognizerIntent(locale: String, partialResults: Boolean): Intent =
        Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
            )
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, locale)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, partialResults)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }

    private fun canResolveSystemRecognizer(): Boolean =
        buildRecognizerIntent(currentLocale, partialResults = false)
            .resolveActivity(activity.packageManager) != null

    private fun launchSystemRecognizer(locale: String): Boolean {
        val intent = buildRecognizerIntent(locale, partialResults = false)
        if (intent.resolveActivity(activity.packageManager) == null) return false
        return try {
            awaitingSystemResult = true
            activity.startActivityForResult(intent, systemSpeechRequestCode)
            true
        } catch (e: ActivityNotFoundException) {
            awaitingSystemResult = false
            false
        } catch (e: Exception) {
            awaitingSystemResult = false
            false
        }
    }

    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?
    ): Boolean {
        if (requestCode != systemSpeechRequestCode) return false
        if (!awaitingSystemResult) return true
        awaitingSystemResult = false
        if (resultCode != Activity.RESULT_OK) {
            // 用户取消系统面板：安静收尾，绝不报 need_permission。
            emit("", true)
            return true
        }
        val text = data
            ?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
            ?.firstOrNull()
            .orEmpty()
            .trim()
        if (text.isEmpty()) {
            emitError("no_match")
        } else {
            emit(text, true)
        }
        return true
    }

    // ------------------------------------------------- RecognitionListener --

    private fun emit(text: String, isFinal: Boolean) {
        activity.runOnUiThread {
            events?.success(mapOf("text" to text, "final" to isFinal))
        }
    }

    private fun emitError(code: String) {
        activity.runOnUiThread {
            events?.error(code, "语音输入失败", null)
        }
    }

    override fun onReadyForSpeech(params: Bundle?) {}
    override fun onBeginningOfSpeech() {}
    override fun onRmsChanged(rmsdB: Float) {}
    override fun onBufferReceived(buffer: ByteArray?) {}
    override fun onEndOfSpeech() {}

    override fun onError(error: Int) {
        val hasPermission = hasRecordAudio()
        // HyperOS / MIUI：有权限也回调 9。先尝试系统 UI，而不是误报没授权。
        if (hasPermission && error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) {
            stop()
            if (launchSystemRecognizer(currentLocale)) return
        }
        emitError(mapRecognizerError(error, hasPermission))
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

/**
 * SpeechRecognizer.onError → Dart 错误码。
 *
 * 关键：ERROR_INSUFFICIENT_PERMISSIONS 表示「识别器认为没有权限」，
 * 不等于应用真的没拿到 RECORD_AUDIO。HyperOS / MIUI 上即使已授权也会
 * 回调 error 9；此时若返回 need_permission 会误导用户。有权限时归为
 * 通用 speech 失败，真正的首选处理是走系统 UI 兜底（见 SpeechBridge.onError）。
 */
internal fun mapRecognizerError(error: Int, hasRecordAudio: Boolean): String = when (error) {
    SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS ->
        if (hasRecordAudio) "speech" else "need_permission"
    SpeechRecognizer.ERROR_NETWORK,
    SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "network"
    SpeechRecognizer.ERROR_NO_MATCH,
    SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "no_match"
    SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "busy"
    else -> "speech"
}

/**
 * 把权限 / Activity Result 监听器挂到当前 Activity 上。
 *
 * 只依赖 MainActivity.onRequestPermissionsResult 在 FlutterActivity +
 * FlutterFragment 组合下并不可靠；ActivityAware 由引擎保证在 activity
 * attach 时注册，授权结果才会送回 SpeechBridge 并继续 begin()。
 */
class SpeechPlugin(private val speech: SpeechBridge) : FlutterPlugin, ActivityAware {
    private var binding: ActivityPluginBinding? = null

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {}

    override fun onDetachedFromEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        unregister()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        register(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        unregister()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        register(binding)
    }

    override fun onDetachedFromActivity() {
        unregister()
    }

    private fun register(binding: ActivityPluginBinding) {
        unregister()
        this.binding = binding
        binding.addRequestPermissionsResultListener(speech)
        binding.addActivityResultListener(speech)
    }

    private fun unregister() {
        binding?.removeRequestPermissionsResultListener(speech)
        binding?.removeActivityResultListener(speech)
        binding = null
    }
}
