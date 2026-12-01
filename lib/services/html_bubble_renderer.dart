import 'dart:async';
import 'dart:collection';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'advanced_rendering.dart';
import 'app_log.dart';

/// 一张已渲染好的 HTML 气泡图 + 逻辑高度。
class HtmlBubbleImageEntry {
  const HtmlBubbleImageEntry({
    required this.image,
    required this.height,
    required this.bytes,
  });

  final ui.Image image;
  final double height;
  final int bytes;
}

/// HTML 气泡图片 LRU：上限 150 张或 64MB，淘汰时 dispose 图片。
class HtmlBubbleImageCache {
  HtmlBubbleImageCache({
    this.maxEntries = 150,
    this.maxBytes = 64 * 1024 * 1024,
  });

  static final HtmlBubbleImageCache instance = HtmlBubbleImageCache();

  final int maxEntries;
  final int maxBytes;

  final LinkedHashMap<String, HtmlBubbleImageEntry> _entries =
      LinkedHashMap<String, HtmlBubbleImageEntry>();
  int _bytes = 0;
  int _disposedCount = 0;

  int get length => _entries.length;
  int get bytes => _bytes;

  @visibleForTesting
  int get disposedCountForTest => _disposedCount;

  bool contains(String key) => _entries.containsKey(key);

  HtmlBubbleImageEntry? get(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    _entries[key] = entry; // 命中即移到队尾（最近使用）
    return entry;
  }

  void put(String key, ui.Image image, {required double height}) {
    final old = _entries.remove(key);
    if (old != null) {
      _bytes -= old.bytes;
      _dispose(old.image);
    }
    final bytes = image.width * image.height * 4;
    final entry = HtmlBubbleImageEntry(
      image: image,
      height: height,
      bytes: bytes,
    );
    _entries[key] = entry;
    _bytes += bytes;
    while (_entries.length > maxEntries || _bytes > maxBytes) {
      final first = _entries.keys.first;
      final evicted = _entries.remove(first);
      if (evicted == null) break;
      _bytes -= evicted.bytes;
      _dispose(evicted.image);
    }
  }

  void clear() {
    for (final entry in _entries.values) {
      _dispose(entry.image);
    }
    _entries.clear();
    _bytes = 0;
  }

  void _dispose(ui.Image image) {
    _disposedCount++;
    try {
      image.dispose();
    } catch (_) {
      // 已经 dispose 过的图片不重复报错。
    }
  }
}

/// 一项离屏渲染任务。
class HtmlBubbleRequest {
  const HtmlBubbleRequest({
    required this.key,
    required this.document,
    required this.width,
    required this.estimatedHeight,
  });

  final String key;
  final String document;
  final double width;
  final double estimatedHeight;
}

/// 聊天页唯一的离屏 HTML 气泡渲染器。
///
/// 同一时刻只有一个 WebView、一个串行任务队列。列表里只显示
/// [HtmlBubbleImageCache] 里的图片：
/// - Android 真机：在原生隐藏 WebView 里渲染 / 截图（MethodChannel
///   `litetavern/html_bubble_capture`，见
///   `android/.../HtmlBubbleCaptureBridge.kt`），聊天页 widget 树里没有
///   任何渲染用 WebViewWidget；
/// - 非 Android / widget 测试：由聊天页 Stack 里的 [HtmlBubbleRenderHost]
///   托管 Flutter WebViewWidget。Android 不能走这条路：platform view 会
///   穿透 z-order，盖住顶栏 / 输入栏并吃掉列表手势。
class HtmlBubbleRenderer extends ChangeNotifier {
  HtmlBubbleRenderer({HtmlBubbleImageCache? cache})
    : cache = cache ?? HtmlBubbleImageCache.instance;

  final HtmlBubbleImageCache cache;

  /// 宿主 `flutter test` 在 Linux 上为 false，继续走 [HtmlBubbleRenderHost]；
  /// Android 真机为 true，走原生隐藏 WebView 截屏。
  static final bool _nativeAndroidCapture = Platform.isAndroid;
  static const MethodChannel _captureChannel = MethodChannel(
    'litetavern/html_bubble_capture',
  );

  static const double _maxHeight = 4000;
  static const double _measureSlack = 2;
  static const int _heightCacheLimit = 600;

  /// 跨聊天重进保留的实测高度。
  static final LinkedHashMap<String, double> _heightCache =
      LinkedHashMap<String, double>();

  final Queue<HtmlBubbleRequest> _queue = Queue<HtmlBubbleRequest>();
  final Set<String> _queuedKeys = <String>{};
  final Set<String> _failedKeys = <String>{};
  _HtmlBubbleRenderHostState? _host;
  bool _pumping = false;
  bool _disposed = false;
  bool _captureUnsupported = false;

  /// 每个气泡 key 一个变更通知：某个 key 出图 / 失败只重建它自己的
  /// [HtmlBubbleImage]，不再让所有可见气泡跟着整页 renderer 通知重建。
  final Map<String, ValueNotifier<int>> _keySettled =
      <String, ValueNotifier<int>>{};

  /// 当前设备无法把 WebView 纹理截进 RepaintBoundary 时为 true。
  bool get captureUnsupported => _captureUnsupported;

  /// 只监听某个 key 的落定（出图 / 失败 / 截屏不可用）。
  ///
  /// 同一个 key 永远返回同一个 [Listenable]；调用方（气泡 widget）在
  /// `didUpdateWidget` 换 key 后自然挂到新的 notifier 上，不需要手动解绑。
  Listenable listenKey(String key) {
    return _keySettled.putIfAbsent(key, () => ValueNotifier<int>(0));
  }

  void _notifyKeySettled(String key) {
    if (_disposed) return;
    final notifier = _keySettled[key];
    if (notifier == null) return;
    notifier.value++;
  }

  /// 某个气泡 key 是否已经有最终结果：出图 / 失败 / 截屏不可用。
  ///
  /// 列表揭示前的等待用：已有图就立刻放行；排队中继续透明；失败或设备
  /// 不支持截屏时也不要永远挂着，交给调用方的可见兜底 / 超时。
  bool isSettled(String key) =>
      _captureUnsupported || cache.contains(key) || _failedKeys.contains(key);

  static String imageCacheKey({
    required String stableMessageId,
    required double width,
    required double fontSize,
    required String css,
    required String richTextCss,
    required String role,
    required Brightness brightness,
    required bool hasBackground,
  }) {
    return '$stableMessageId|${width.toStringAsFixed(1)}|'
        '${fontSize.toStringAsFixed(1)}|${css.hashCode}|'
        '${richTextCss.hashCode}|$role|${brightness.name}|'
        '${hasBackground ? 1 : 0}';
  }

  static double? cachedHeight(String key) {
    final value = _heightCache.remove(key);
    if (value == null) return null;
    _heightCache[key] = value;
    return value;
  }

  @visibleForTesting
  static void clearHeightCache() => _heightCache.clear();

  @visibleForTesting
  static void rememberHeightForTest(String key, double value) =>
      _rememberHeight(key, value);

  static void _rememberHeight(String key, double value) {
    _heightCache.remove(key);
    _heightCache[key] = value;
    while (_heightCache.length > _heightCacheLimit) {
      _heightCache.remove(_heightCache.keys.first);
    }
  }

  void enqueue(HtmlBubbleRequest request) {
    if (_disposed || _captureUnsupported) return;
    if (cache.contains(request.key)) return;
    if (_queuedKeys.contains(request.key) ||
        _failedKeys.contains(request.key)) {
      return;
    }
    _queuedKeys.add(request.key);
    _queue.add(request);
    _schedulePump();
  }

  void _attachHost(_HtmlBubbleRenderHostState host) {
    if (_disposed) return;
    _host = host;
    _schedulePump();
  }

  void _detachHost(_HtmlBubbleRenderHostState host) {
    if (identical(_host, host)) _host = null;
  }

  void _schedulePump() {
    if (_disposed || _pumping) return;
    _pumping = true;
    scheduleMicrotask(() async {
      try {
        await _drain();
      } finally {
        _pumping = false;
        final canPump = _nativeAndroidCapture || _host != null;
        if (!_disposed &&
            !_captureUnsupported &&
            _queue.isNotEmpty &&
            canPump) {
          _schedulePump();
        }
      }
    });
  }

  Future<void> _drain() async {
    while (!_disposed && !_captureUnsupported && _queue.isNotEmpty) {
      final request = _queue.removeFirst();
      _queuedKeys.remove(request.key);
      if (cache.contains(request.key)) continue;
      if (_nativeAndroidCapture) {
        try {
          await _renderNative(request);
          _failedKeys.remove(request.key);
        } catch (error, stack) {
          _markFailed(request.key);
          if (_captureUnsupported) break;
          AppLog.record('HTML 气泡原生渲染失败：$error', stackTrace: stack);
        }
        continue;
      }
      final host = _host;
      if (host == null) {
        _queue.addFirst(request);
        _queuedKeys.add(request.key);
        return;
      }
      try {
        await _render(request, host);
        _failedKeys.remove(request.key);
      } catch (error, stack) {
        _markFailed(request.key);
        if (_captureUnsupported) break;
        AppLog.record('HTML 气泡渲染失败：$error', stackTrace: stack);
      }
    }
  }

  /// Android：调用原生隐藏 WebView 截图，解码 PNG 后再走同一套校验 / 缓存。
  ///
  /// 通道缺失、原生报错或返回空白图都按 captureUnsupported 处理；此时列表
  /// 最多显示一个可见的实时 WebView（行内兜底），聊天页 Stack 里不会留下
  /// 任何隐藏的 Flutter WebViewWidget。
  Future<void> _renderNative(HtmlBubbleRequest request) async {
    final dpr = _devicePixelRatio;
    Map<Object?, Object?>? result;
    try {
      result = await _captureChannel.invokeMethod<Map<Object?, Object?>>(
        'render',
        <String, Object?>{
          'html': request.document,
          'widthLogical': request.width,
          'devicePixelRatio': dpr,
          'estimatedHeightLogical': request.estimatedHeight,
        },
      );
    } on MissingPluginException catch (error) {
      _markCaptureUnsupported('Android 原生截屏通道不可用：$error');
      return;
    } on PlatformException catch (error) {
      _markCaptureUnsupported('Android 原生截屏失败：${error.message ?? error.code}');
      return;
    } catch (error) {
      _markCaptureUnsupported('Android 原生截屏异常：$error');
      return;
    }
    if (_disposed || _captureUnsupported) return;

    final png = result?['png'];
    if (png is! Uint8List || png.isEmpty) {
      _markCaptureUnsupported('Android 原生截屏返回空图片');
      return;
    }
    late final ui.Image image;
    try {
      image = await _decodePng(png);
    } catch (error) {
      _markCaptureUnsupported('Android 原生截屏 PNG 解码失败：$error');
      return;
    }
    if (_disposed || _captureUnsupported) {
      image.dispose();
      return;
    }
    final valid = await _validateCapture(image);
    if (!valid) {
      image.dispose();
      _markCaptureUnsupported('截屏完全透明或只有一种颜色');
      return;
    }
    final rawHeight = result?['heightLogical'];
    final height =
        (rawHeight is num ? rawHeight.toDouble() : image.height / dpr)
            .clamp(24.0, _maxHeight)
            .toDouble();
    _settleCapture(request.key, image, height);
  }

  static double get _devicePixelRatio {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return 1.0;
    final ratio = views.first.devicePixelRatio;
    return ratio.isFinite && ratio > 0 ? ratio : 1.0;
  }

  static Future<ui.Image> _decodePng(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
    }
  }

  Future<void> _render(
    HtmlBubbleRequest request,
    _HtmlBubbleRenderHostState host,
  ) async {
    final initial = request.estimatedHeight.clamp(24.0, _maxHeight).toDouble();
    await host.showDocument(
      request.document,
      width: request.width,
      height: initial,
    );
    if (_disposed || _captureUnsupported || !identical(_host, host)) return;
    await _waitFrames(2);
    final measured = await host.measureHeight();
    final target = (measured == null ? initial : measured + _measureSlack)
        .clamp(24.0, _maxHeight)
        .toDouble();
    await host.resize(request.width, target);
    await _waitFrames(2);
    final image = await host.capture();
    if (image == null) {
      _markCaptureUnsupported('RepaintBoundary.toImage 返回空');
      return;
    }
    final valid = await _validateCapture(image);
    if (!valid) {
      image.dispose();
      _markCaptureUnsupported('截屏完全透明或只有一种颜色');
      return;
    }
    _settleCapture(request.key, image, target);
  }

  /// 一个 key 有了最终结果：写缓存 / 实测高度，然后只通知这个 key，
  /// 同时保留整页 [notifyListeners] 给聊天页的揭示检查。
  void _settleCapture(String key, ui.Image image, double height) {
    cache.put(key, image, height: height);
    _rememberHeight(key, height);
    if (_disposed) return;
    _notifyKeySettled(key);
    notifyListeners();
  }

  /// 失败也算落定：对应气泡不必永远挂在透明占位里等超时。
  void _markFailed(String key) {
    final added = _failedKeys.add(key);
    if (!added || _disposed) return;
    _notifyKeySettled(key);
    notifyListeners();
  }

  @visibleForTesting
  void settleCaptureForTest(
    String key,
    ui.Image image, {
    required double height,
  }) {
    if (_disposed) return;
    _settleCapture(key, image, height);
  }

  void _markCaptureUnsupported(Object reason) {
    if (_captureUnsupported || _disposed) return;
    _captureUnsupported = true;
    _queue.clear();
    _queuedKeys.clear();
    AppLog.record('HTML 气泡截屏不可用，回退为列表中最多一个可见 WebView：$reason');
    // isSettled 对所有 key 都变为 true：所有已挂载的气泡都要换成最终外观。
    for (final notifier in _keySettled.values) {
      notifier.value++;
    }
    notifyListeners();
  }

  /// 采样检查：全透明（平台视图没截进来）或整张只有一种颜色都不接受。
  Future<bool> _validateCapture(ui.Image image) async {
    if (image.width <= 0 || image.height <= 0) return false;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return false;
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final pixels = image.width * image.height;
    if (pixels <= 0 || bytes.length < pixels * 4) return false;
    final step = (pixels / 20000).ceil().clamp(1, 100000).toInt();
    int? first;
    var hasOpaque = false;
    var differs = false;
    for (var p = 0; p < pixels; p += step) {
      final i = p * 4;
      final a = bytes[i + 3];
      final argb =
          (a << 24) | (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
      if (a > 8) hasOpaque = true;
      if (first == null) {
        first = argb;
      } else if (argb != first) {
        differs = true;
      }
    }
    return hasOpaque && differs;
  }

  static Future<void> _waitFrames(int frames) async {
    for (var i = 0; i < frames; i++) {
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _queue.clear();
    _queuedKeys.clear();
    _host = null;
    for (final notifier in _keySettled.values) {
      notifier.dispose();
    }
    _keySettled.clear();
    super.dispose();
  }
}

/// 非 Android / widget 测试用的 Flutter 托管 host。
///
/// Android 真机不使用这个 widget：截屏在原生隐藏 platform WebView 里完成
/// （MethodChannel `litetavern/html_bubble_capture`，见
/// `HtmlBubbleCaptureBridge.kt`），不会把 Flutter WebViewWidget 塞进聊天页
/// Stack。platform view 会无视 Stack 顺序 / IgnorePointer / 负 Positioned，
/// 盖住顶栏和输入栏并吃掉列表拖拽。
///
/// 这里只服务非 Android / 测试环境，必须紧贴渲染尺寸，不能用 OverflowBox
/// 放大到全屏；放在聊天页 Stack 里时由外层移到屏幕左侧外。
class HtmlBubbleRenderHost extends StatefulWidget {
  const HtmlBubbleRenderHost({super.key, required this.renderer});

  final HtmlBubbleRenderer renderer;

  @override
  State<HtmlBubbleRenderHost> createState() => _HtmlBubbleRenderHostState();
}

class _HtmlBubbleRenderHostState extends State<HtmlBubbleRenderHost> {
  final GlobalKey _boundaryKey = GlobalKey();
  WebViewController? _controller;
  String? _document;
  Completer<void>? _pageFinished;
  double _width = 1;
  double _height = 1;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    widget.renderer._attachHost(this);
  }

  @override
  void dispose() {
    _disposed = true;
    widget.renderer._detachHost(this);
    super.dispose();
  }

  double get pixelRatio => MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1.0;

  Future<void> showDocument(
    String document, {
    required double width,
    required double height,
  }) async {
    if (_disposed) return;
    final changedSize =
        (width - _width).abs() > 0.1 || (height - _height).abs() > 0.1;
    _width = width < 1 ? 1 : width;
    _height = height < 1 ? 1 : height;
    if (changedSize && mounted) setState(() {});
    if (_document == document && _controller != null) {
      await HtmlBubbleRenderer._waitFrames(1);
      return;
    }
    // 先让 host 用目标宽度完成一帧 layout / platform view 尺寸同步。
    await HtmlBubbleRenderer._waitFrames(1);
    if (_disposed) return;
    final controller = _ensureController();
    await HtmlBubbleRenderer._waitFrames(1);
    if (_disposed) return;
    _document = document;
    final finished = Completer<void>();
    _pageFinished = finished;
    if (mounted) setState(() {});
    unawaited(controller.loadHtmlString(document));
    try {
      await finished.future.timeout(const Duration(seconds: 8));
    } catch (_) {
      // 超时仍尝试测量 / 截图；失败会触发 captureUnsupported 回退。
    }
  }

  Future<void> resize(double width, double height) async {
    if (_disposed) return;
    final nextWidth = width < 1 ? 1.0 : width;
    final nextHeight = height < 1 ? 1.0 : height;
    if ((nextWidth - _width).abs() < 0.1 &&
        (nextHeight - _height).abs() < 0.1) {
      return;
    }
    _width = nextWidth;
    _height = nextHeight;
    if (mounted) setState(() {});
  }

  WebViewController _ensureController() {
    final existing = _controller;
    if (existing != null) return existing;
    final controller = WebViewController()
      // 始终开 JS 模式：App 的测高脚本由 CSP nonce 放行，页面脚本仍被挡。
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.transparent)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final url = request.url.trim().toLowerCase();
            if (url.isEmpty ||
                url.startsWith('about:blank') ||
                url.startsWith('data:text/html')) {
              return NavigationDecision.navigate;
            }
            return NavigationDecision.prevent;
          },
          onPageFinished: (_) {
            final finished = _pageFinished;
            if (finished != null && !finished.isCompleted) {
              finished.complete();
            }
          },
        ),
      );
    _disableNativeScrollbars(controller);
    _controller = controller;
    if (mounted) setState(() {});
    return controller;
  }

  void _disableNativeScrollbars(WebViewController controller) {
    final platform = controller.platform;
    if (platform is! AndroidWebViewController) return;
    unawaited(() async {
      try {
        await platform.setVerticalScrollBarEnabled(false);
        await platform.setHorizontalScrollBarEnabled(false);
        await platform.setOverScrollMode(WebViewOverScrollMode.never);
      } catch (_) {
        // 老平台 / 测试环境没有这些通道时静默跳过。
      }
    }());
  }

  Future<double?> measureHeight({int attempt = 0}) async {
    final controller = _controller;
    if (controller == null || _disposed) return null;
    try {
      await Future<void>.delayed(
        Duration(milliseconds: attempt == 0 ? 16 : 80),
      );
      if (_disposed) return null;
      final script =
          'window.${AdvancedRendering.measureHeightFunction}'
          ' ? window.${AdvancedRendering.measureHeightFunction}()'
          ' : Math.max(document.body.scrollHeight,'
          'document.documentElement.scrollHeight)';
      final raw = await controller.runJavaScriptReturningResult(script);
      final text = '$raw'.replaceAll('"', '').trim();
      final value = raw is num ? raw.toDouble() : double.tryParse(text);
      if (value == null || value <= 0) {
        if (attempt < 2) {
          return await measureHeight(attempt: attempt + 1);
        }
        return null;
      }
      return value;
    } catch (_) {
      if (attempt < 2) return await measureHeight(attempt: attempt + 1);
      return null;
    }
  }

  Future<ui.Image?> capture() async {
    if (_disposed) return null;
    final boundary = _boundaryKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary || !boundary.hasSize) return null;
    if (boundary.size.width <= 0 || boundary.size.height <= 0) return null;
    try {
      return await boundary.toImage(pixelRatio: pixelRatio);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: RepaintBoundary(
          key: _boundaryKey,
          child: SizedBox(
            width: _width,
            height: _height,
            child: controller == null
                ? const ColoredBox(color: Colors.transparent)
                : WebViewWidget(controller: controller),
          ),
        ),
      ),
    );
  }
}
