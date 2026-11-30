package com.alorith.litetavern

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * 用原生隐藏 WebView 把 HTML 气泡画成 PNG。
 *
 * Flutter 的 WebViewWidget 在 Android 上是 platform view，会无视 Flutter 的
 * Stack 顺序、IgnorePointer 和负 Positioned：就算移到屏幕外，它仍可能盖住
 * 磨砂顶栏 / 浮动输入栏，并吃掉整个列表的拖拽手势。所以 Android 上不再把
 * 渲染用 WebViewWidget 放进聊天页 widget 树，而是在 Activity content 里挂
 * 一个固定在屏幕外的原生 WebView，用 [WebView.draw] 直接画到 Bitmap，再把
 * PNG 通过 MethodChannel 交给 Dart。
 *
 * 只有一个 WebView 实例，串行复用；Dart 侧队列保证同一时刻只有一项任务。
 */
class HtmlBubbleCaptureBridge(private val activity: Activity) {
    companion object {
        private const val CHANNEL = "litetavern/html_bubble_capture"

        private const val MAX_HEIGHT_LOGICAL = 4000.0
        private const val MIN_HEIGHT_LOGICAL = 24.0
        private const val MEASURE_SLACK_LOGICAL = 2.0
        private const val FALLBACK_INITIAL_HEIGHT_LOGICAL = 120.0

        private const val PAGE_FINISH_TIMEOUT_MS = 8_000L
        private const val SETTLE_AFTER_RESIZE_MS = 48L
        private const val MAX_MEASURE_ATTEMPTS = 3
        private const val CAPTURE_RETRY_MS = 60L
        private const val MAX_CAPTURE_ATTEMPTS = 20

        /** 固定移到屏幕左侧外；直接 draw 到 Canvas 时不受这个位移影响。 */
        private const val OFFSCREEN_X = -10_000f

        /**
         * 与 AdvancedRendering.measureHeightFunction
         * （lib/services/advanced_rendering.dart 里的 `__ltMeasureHeight`）保持一致。
         */
        private const val MEASURE_SCRIPT =
            "(function(){" +
                "try{" +
                "var v=window.__ltMeasureHeight?window.__ltMeasureHeight():" +
                "Math.max(document.body?document.body.scrollHeight:0," +
                "document.documentElement?document.documentElement.scrollHeight:0);" +
                "return String(v||0);" +
                "}catch(e){return '0';}" +
                "})()"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var webView: WebView? = null
    private var activeJob: RenderJob? = null
    private var disposed = false

    fun attach(messenger: BinaryMessenger) {
        val methodChannel = MethodChannel(messenger, CHANNEL)
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            runOnMain { handleMethodCall(call, result) }
        }
    }

    /** App 退出时清理；正常使用期间 WebView 一直复用，无需销毁。 */
    fun dispose() {
        runOnMain {
            disposed = true
            cancelJob()
            removeWebView()
            channel?.setMethodCallHandler(null)
            channel = null
        }
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.error("disposed", "capture bridge is disposed", null)
            return
        }
        when (call.method) {
            "render" -> startRender(call, result)
            "dispose" -> {
                cancelJob()
                removeWebView()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun startRender(call: MethodCall, result: MethodChannel.Result) {
        if (activeJob != null) {
            result.error("busy", "another HTML bubble is being captured", null)
            return
        }
        val html = call.argument<String>("html")
        if (html.isNullOrEmpty()) {
            result.error("bad_html", "html is required", null)
            return
        }
        val widthLogical = (call.argument<Any>("widthLogical") as? Number)?.toDouble()
        val devicePixelRatio =
            (call.argument<Any>("devicePixelRatio") as? Number)?.toDouble()
        if (widthLogical == null || !widthLogical.isFinite() || widthLogical <= 0.0) {
            result.error("bad_width", "widthLogical must be positive", null)
            return
        }
        if (devicePixelRatio == null ||
            !devicePixelRatio.isFinite() ||
            devicePixelRatio <= 0.0
        ) {
            result.error("bad_dpr", "devicePixelRatio must be positive", null)
            return
        }
        val estimated =
            (call.argument<Any>("estimatedHeightLogical") as? Number)?.toDouble()

        val job = RenderJob(
            html = html,
            widthLogical = widthLogical,
            devicePixelRatio = devicePixelRatio,
            estimatedHeightLogical = estimated,
            result = result
        )
        job.widthPx = max(1, (widthLogical * devicePixelRatio).roundToInt())
        job.minHeightPx = max(1, (MIN_HEIGHT_LOGICAL * devicePixelRatio).roundToInt())
        job.maxHeightPx = max(
            job.minHeightPx,
            (MAX_HEIGHT_LOGICAL * devicePixelRatio).roundToInt()
        )
        val initialLogical =
            (estimated?.takeIf { it.isFinite() && it > 0.0 }
                ?: FALLBACK_INITIAL_HEIGHT_LOGICAL)
                .coerceIn(MIN_HEIGHT_LOGICAL, MAX_HEIGHT_LOGICAL)
        job.initialHeightLogical = initialLogical

        activeJob = job
        try {
            val view = ensureWebView()
            applySize(view, job.widthPx, initialHeightPx(job))
            view.webViewClient = object : WebViewClient() {
                override fun onPageFinished(view: WebView?, url: String?) {
                    beginMeasure(job)
                }
            }
            view.loadDataWithBaseURL(null, html, "text/html", "utf-8", null)
            job.timeout = Runnable { beginMeasure(job) }
            mainHandler.postDelayed(job.timeout!!, PAGE_FINISH_TIMEOUT_MS)
        } catch (error: Throwable) {
            fail(job, "render_failed", error.message ?: error.javaClass.simpleName)
        }
    }

    private fun initialHeightPx(job: RenderJob): Int {
        return (job.initialHeightLogical * job.devicePixelRatio)
            .roundToInt()
            .coerceIn(job.minHeightPx, job.maxHeightPx)
    }

    /**
     * onPageFinished 与 8s 超时都从这里进入，只启动一次测量。
     * 超时后仍然尝试测量 / 截图，失败再由 Dart 标记 captureUnsupported。
     */
    private fun beginMeasure(job: RenderJob) {
        if (job.finished || activeJob !== job || disposed || job.measureScheduled) {
            return
        }
        job.measureScheduled = true
        job.timeout?.let { mainHandler.removeCallbacks(it) }
        job.timeout = null
        measureAndCapture(job, 0)
    }

    private fun measureAndCapture(job: RenderJob, attempt: Int) {
        if (job.finished || activeJob !== job || disposed) return
        val view = webView
        if (view == null) {
            fail(job, "missing_webview", "capture WebView is not attached")
            return
        }
        try {
            view.evaluateJavascript(MEASURE_SCRIPT) { raw ->
                if (job.finished || activeJob !== job || disposed) return@evaluateJavascript
                val measured = parseJsNumber(raw)
                if ((measured == null || measured <= 0.0) &&
                    attempt + 1 < MAX_MEASURE_ATTEMPTS
                ) {
                    val delay = if (attempt == 0) 60L else 160L
                    mainHandler.postDelayed(
                        { measureAndCapture(job, attempt + 1) },
                        delay
                    )
                    return@evaluateJavascript
                }
                finishMeasure(job, measured)
            }
        } catch (error: Throwable) {
            fail(job, "measure_failed", error.message ?: error.javaClass.simpleName)
        }
    }

    private fun finishMeasure(job: RenderJob, measured: Double?) {
        if (job.finished || activeJob !== job || disposed) return
        val view = webView
        if (view == null) {
            fail(job, "missing_webview", "capture WebView is not attached")
            return
        }
        val measuredLogical =
            measured?.takeIf { it.isFinite() && it > 0.0 } ?: job.initialHeightLogical
        val targetLogical = (measuredLogical + MEASURE_SLACK_LOGICAL)
            .coerceIn(MIN_HEIGHT_LOGICAL, MAX_HEIGHT_LOGICAL)
        val heightPx = (targetLogical * job.devicePixelRatio)
            .roundToInt()
            .coerceIn(job.minHeightPx, job.maxHeightPx)
        try {
            applySize(view, job.widthPx, heightPx)
            view.invalidate()
            // 给软件层一点时间按新高度完成 reflow，再同步 draw 到 Bitmap。
            mainHandler.postDelayed({ capture(job, heightPx) }, SETTLE_AFTER_RESIZE_MS)
        } catch (error: Throwable) {
            fail(job, "resize_failed", error.message ?: error.javaClass.simpleName)
        }
    }

    private fun capture(job: RenderJob, heightPx: Int, attempt: Int = 0) {
        if (job.finished || activeJob !== job || disposed) return
        val view = webView
        if (view == null) {
            fail(job, "missing_webview", "capture WebView is not attached")
            return
        }
        var bitmap: Bitmap? = null
        try {
            layoutExact(view, job.widthPx, heightPx)
            bitmap = Bitmap.createBitmap(
                job.widthPx,
                heightPx,
                Bitmap.Config.ARGB_8888
            )
            view.invalidate()
            view.draw(Canvas(bitmap))
            if (isBlankBitmap(bitmap)) {
                // WebView 的首帧是异步提交的：间隔重试，直到绘制出非空内容。
                if (attempt + 1 < MAX_CAPTURE_ATTEMPTS) {
                    mainHandler.postDelayed(
                        { capture(job, heightPx, attempt + 1) },
                        CAPTURE_RETRY_MS
                    )
                    return
                }
                fail(job, "blank_capture", "bitmap is transparent or a single color")
                return
            }
            val output = ByteArrayOutputStream()
            val encoded = bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
            if (!encoded) {
                fail(job, "png_failed", "could not encode bitmap as PNG")
                return
            }
            val response = HashMap<String, Any>()
            response["png"] = output.toByteArray()
            response["widthPx"] = job.widthPx
            response["heightPx"] = heightPx
            response["heightLogical"] = heightPx / job.devicePixelRatio
            finish(job)
            job.result.success(response)
        } catch (error: Throwable) {
            fail(job, "capture_failed", error.message ?: error.javaClass.simpleName)
        } finally {
            bitmap?.recycle()
        }
    }

    /** 全透明或整张只有一种颜色都视为失败，避免把空白图缓存起来。 */
    private fun isBlankBitmap(bitmap: Bitmap): Boolean {
        val width = bitmap.width
        val height = bitmap.height
        if (width <= 0 || height <= 0) return true
        val pixels = width.toLong() * height.toLong()
        val step = max(1L, pixels / 20000L)
        var first: Int? = null
        var hasOpaque = false
        var differs = false
        var index = 0L
        while (index < pixels) {
            val x = (index % width).toInt()
            val y = (index / width).toInt()
            val argb = bitmap.getPixel(x, y)
            val alpha = (argb ushr 24) and 0xFF
            if (alpha > 8) hasOpaque = true
            val previous = first
            if (previous == null) {
                first = argb
            } else if (previous != argb) {
                differs = true
            }
            index += step
        }
        return !hasOpaque || !differs
    }

    private fun parseJsNumber(raw: String?): Double? {
        if (raw.isNullOrEmpty() || raw == "null") return null
        var text = raw.trim()
        if (text.length >= 2 && text.startsWith("\"") && text.endsWith("\"")) {
            text = text.substring(1, text.length - 1)
        }
        return text.toDoubleOrNull()
    }

    private fun ensureWebView(): WebView {
        webView?.let { return it }
        val created = WebView(activity)
        configureWebView(created)
        val parent = activity.findViewById<ViewGroup>(android.R.id.content)
            ?: throw IllegalStateException("android.R.id.content is missing")
        val params = if (parent is FrameLayout) {
            FrameLayout.LayoutParams(1, 1).apply {
                gravity = Gravity.TOP or Gravity.START
            }
        } else {
            ViewGroup.LayoutParams(1, 1)
        }
        parent.addView(created, params)
        created.addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ ->
            view.translationX = OFFSCREEN_X
        }
        webView = created
        return created
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun configureWebView(view: WebView) {
        view.setBackgroundColor(Color.TRANSPARENT)
        // 软件层保证 View.draw(Canvas) 能拿到完整内容；PixelCopy 需要可见 surface。
        view.setLayerType(View.LAYER_TYPE_SOFTWARE, null)
        view.isClickable = false
        view.isFocusable = false
        view.isFocusableInTouchMode = false
        view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        view.isVerticalScrollBarEnabled = false
        view.isHorizontalScrollBarEnabled = false
        view.overScrollMode = View.OVER_SCROLL_NEVER
        view.alpha = 1f
        view.translationX = OFFSCREEN_X

        val settings = view.settings
        // 只为文档里带 nonce 的 App 测高脚本开 JS；页面自己的脚本仍被 CSP 挡住。
        settings.javaScriptEnabled = true
        settings.textZoom = 100
        settings.setSupportZoom(false)
        settings.builtInZoomControls = false
        settings.displayZoomControls = false
        settings.javaScriptCanOpenWindowsAutomatically = false
        settings.setSupportMultipleWindows(false)
        // 不放开任何额外能力：文档 CSP 已经断网，这里再从原生侧兜底。
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        settings.domStorageEnabled = false
        settings.databaseEnabled = false
        settings.saveFormData = false
        settings.setBlockNetworkLoads(true)
        settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        settings.loadsImagesAutomatically = true
        settings.cacheMode = WebSettings.LOAD_NO_CACHE
    }

    private fun applySize(view: WebView, widthPx: Int, heightPx: Int) {
        val params = view.layoutParams
        if (params == null) {
            view.layoutParams = ViewGroup.LayoutParams(widthPx, heightPx)
        } else {
            params.width = widthPx
            params.height = heightPx
            if (params is FrameLayout.LayoutParams) {
                params.gravity = Gravity.TOP or Gravity.START
            }
            view.layoutParams = params
        }
        layoutExact(view, widthPx, heightPx)
        view.requestLayout()
    }

    /** 只做精确 measure / layout，不在截图重试时反复触发父容器的 requestLayout。 */
    private fun layoutExact(view: WebView, widthPx: Int, heightPx: Int) {
        view.measure(
            View.MeasureSpec.makeMeasureSpec(widthPx, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(heightPx, View.MeasureSpec.EXACTLY)
        )
        view.layout(0, 0, widthPx, heightPx)
        view.translationX = OFFSCREEN_X
    }

    private fun finish(job: RenderJob) {
        job.finished = true
        job.timeout?.let { mainHandler.removeCallbacks(it) }
        job.timeout = null
        if (activeJob === job) activeJob = null
    }

    private fun fail(job: RenderJob, code: String, message: String) {
        if (job.finished) return
        finish(job)
        try {
            job.result.error(code, message, null)
        } catch (_: Throwable) {
            // Flutter engine 已经 detach 时不再报错。
        }
    }

    private fun cancelJob() {
        val job = activeJob ?: return
        job.finished = true
        job.timeout?.let { mainHandler.removeCallbacks(it) }
        job.timeout = null
        activeJob = null
    }

    private fun removeWebView() {
        val view = webView ?: return
        webView = null
        try {
            view.stopLoading()
            (view.parent as? ViewGroup)?.removeView(view)
            view.destroy()
        } catch (_: Throwable) {
            // 退出阶段忽略清理异常。
        }
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    private class RenderJob(
        val html: String,
        val widthLogical: Double,
        val devicePixelRatio: Double,
        val estimatedHeightLogical: Double?,
        val result: MethodChannel.Result
    ) {
        var widthPx: Int = 1
        var minHeightPx: Int = 1
        var maxHeightPx: Int = 1
        var initialHeightLogical: Double = FALLBACK_INITIAL_HEIGHT_LOGICAL
        var measureScheduled: Boolean = false
        var finished: Boolean = false
        var timeout: Runnable? = null
    }
}
