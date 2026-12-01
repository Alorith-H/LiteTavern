package com.alorith.litetavern

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 额外职责：把下载好的 APK 交给系统安装器（v0.23.0 自动更新）。
 * 用平台通道而不是再加插件，保持零新依赖。
 */
class MainActivity : FlutterActivity() {
    private val installerChannel = "litetavern/installer"
    private val appInfoChannel = "litetavern/app_info"
    private val speech = SpeechBridge(this)
    private val htmlBubbleCapture = HtmlBubbleCaptureBridge(this)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        speech.attach(flutterEngine.dartExecutor.binaryMessenger)
        // HTML 气泡在原生隐藏 WebView 里截图，不再往聊天页 Stack 塞 platform view。
        htmlBubbleCapture.attach(flutterEngine.dartExecutor.binaryMessenger)
        // 权限 / 系统 UI 结果通过 ActivityAware 监听器送达，避免只依赖
        // FlutterActivity.onRequestPermissionsResult 时结果丢失。
        flutterEngine.plugins.add(SpeechPlugin(speech))
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, installerChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canInstallApk" -> {
                        result.success(canInstallApk())
                    }
                    "openInstallSettings" -> {
                        try {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("settings_failed", e.message ?: "打不开安装设置", null)
                        }
                    }
                    "installApk" -> {
                        if (!canInstallApk()) {
                            result.error(
                                "need_permission",
                                "系统还没允许 LiteTavern 安装应用",
                                null
                            )
                            return@setMethodCallHandler
                        }
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.error("bad_path", "缺少安装包路径", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val apk = File(path)
                            if (!apk.exists() || !apk.isFile) {
                                result.error("missing_apk", "安装包不存在，请重新下载", null)
                                return@setMethodCallHandler
                            }
                            val uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                apk
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("install_failed", e.message ?: "无法打开系统安装界面", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // 读安装包里 stamp 的 versionName：dev 包是 0.50.0.8 这类四段号，
        // 关于页和检查更新都以此为准，不在 Dart 侧再写死一份。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appInfoChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getVersionName" -> {
                        try {
                            val versionName = packageManager
                                .getPackageInfo(packageName, 0)
                                .versionName
                            result.success(versionName ?: "")
                        } catch (e: Exception) {
                            result.error("version_failed", e.message, null)
                        }
                    }
                    "getSupportedAbis" -> {
                        result.success(Build.SUPPORTED_ABIS.toList())
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        speech.onRequestPermissionsResult(requestCode, grantResults)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        speech.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        htmlBubbleCapture.dispose()
        super.onDestroy()
    }

    /** 是否已允许本应用安装 APK（Android 8.0+ 需要用户在设置里打开一次）。 */
    private fun canInstallApk(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }
}
