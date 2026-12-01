import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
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

/// 磁盘索引中的一条 HTML 气泡图。
class _HtmlBubbleDiskEntry {
  const _HtmlBubbleDiskEntry({
    required this.height,
    required this.widthPx,
    required this.heightPx,
    required this.lastUsed,
    required this.bytes,
  });

  final double height;
  final int widthPx;
  final int heightPx;
  final int lastUsed;
  final int bytes;
}

/// HTML 气泡图片 LRU：上限 150 张或 64MB，淘汰时 dispose 图片。
///
/// 内存之外还有一层可选的磁盘缓存（`attachDisk` 后开启）：进程被杀后重进
/// 同一段聊天，可以先 hydrate 回内存，跳过 WebView 重截。测试默认不挂
/// 磁盘；需要磁盘的用例自己 attach 一个临时目录。
class HtmlBubbleImageCache {
  HtmlBubbleImageCache({
    this.maxEntries = 150,
    this.maxBytes = 64 * 1024 * 1024,
    this.diskMaxEntries = 200,
    this.diskMaxBytes = 80 * 1024 * 1024,
  });

  static final HtmlBubbleImageCache instance = HtmlBubbleImageCache();

  final int maxEntries;
  final int maxBytes;
  final int diskMaxEntries;
  final int diskMaxBytes;

  static const String diskManifestName = 'manifest.json';

  final LinkedHashMap<String, HtmlBubbleImageEntry> _entries =
      LinkedHashMap<String, HtmlBubbleImageEntry>();
  int _bytes = 0;
  int _disposedCount = 0;

  Directory? _diskDir;
  final LinkedHashMap<String, _HtmlBubbleDiskEntry> _diskIndex =
      LinkedHashMap<String, _HtmlBubbleDiskEntry>();
  final Map<String, List<String>> _chatKeys = <String, List<String>>{};
  final Map<String, Future<bool>> _hydrating = <String, Future<bool>>{};
  Future<void> _diskIo = Future<void>.value();
  int _diskBytes = 0;
  bool _manifestScheduled = false;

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

  /// 当前是否挂了磁盘缓存。测试默认 false。
  bool get diskEnabled => _diskDir != null;

  /// 磁盘索引里是否有这张图（同步，不读文件 / 不解码）。
  bool hasDisk(String key) => _diskDir != null && _diskIndex.containsKey(key);

  /// 内存或磁盘索引里记录的气泡高度。
  double? heightFor(String key) {
    final entry = _entries[key];
    if (entry != null) return entry.height;
    return _diskIndex[key]?.height;
  }

  /// 挂上磁盘目录并读回 manifest；`main()` 在 `Storage.init` 之后调用。
  Future<void> attachDisk(Directory dir) async {
    _diskDir = dir;
    _diskIndex.clear();
    _chatKeys.clear();
    _diskBytes = 0;
    _manifestScheduled = false;
    try {
      await dir.create(recursive: true);
      final manifest = File('${dir.path}/$diskManifestName');
      if (!await manifest.exists()) return;
      final decoded = jsonDecode(await manifest.readAsString());
      if (decoded is! Map) return;
      final entries = decoded['entries'];
      if (entries is Map) {
        for (final raw in entries.entries) {
          final key = raw.key.toString();
          final value = raw.value;
          if (key.isEmpty || value is! Map) continue;
          final height = (value['height'] as num?)?.toDouble();
          if (height == null || !height.isFinite) continue;
          final filename =
              value['file']?.toString() ??
              '${HtmlBubbleRenderer.stableHash(key)}.png';
          final file = File('${dir.path}/$filename');
          if (!file.existsSync()) continue;
          final bytes = (value['bytes'] as num?)?.toInt() ?? file.lengthSync();
          if (bytes <= 0) continue;
          final widthPx = (value['widthPx'] as num?)?.toInt() ?? 0;
          final heightPx = (value['heightPx'] as num?)?.toInt() ?? 0;
          final lastUsed = (value['lastUsed'] as num?)?.toInt() ?? 0;
          _diskIndex[key] = _HtmlBubbleDiskEntry(
            height: height,
            widthPx: widthPx,
            heightPx: heightPx,
            lastUsed: lastUsed,
            bytes: bytes,
          );
          _diskBytes += bytes;
          // 高度缓存立即可用，首帧估算不必等 hydrate。
          HtmlBubbleRenderer._rememberHeight(key, height);
        }
      }
      final chats = decoded['chats'];
      if (chats is Map) {
        for (final raw in chats.entries) {
          final chatId = raw.key.toString().trim();
          final list = raw.value;
          if (chatId.isEmpty || list is! List) continue;
          final keys = <String>[
            for (final key in list)
              if (_diskIndex.containsKey(key.toString())) key.toString(),
          ];
          if (keys.isNotEmpty) _chatKeys[chatId] = keys;
        }
      }
      await _evictDiskIfNeeded();
    } catch (_) {
      // 目录不可写 / manifest 损坏：当作没有磁盘缓存，不影响内存路径。
    }
  }

  /// 测试用：断开磁盘目录（不清内存图片）。
  @visibleForTesting
  void detachDisk() {
    _diskDir = null;
    _diskIndex.clear();
    _chatKeys.clear();
    _diskBytes = 0;
    _manifestScheduled = false;
    _hydrating.clear();
  }

  /// 等磁盘写入 / manifest 落盘完成（测试用；生产写入都是 unawaited）。
  Future<void> flushDisk() async {
    var current = _diskIo;
    await current;
    // 被等待的写入可能又排了一次 manifest 写；继续追到链尾稳定。
    while (!identical(current, _diskIo)) {
      current = _diskIo;
      await current;
    }
  }

  void put(
    String key,
    ui.Image image, {
    required double height,
    String? convId,
  }) {
    _putMemory(key, image, height: height);
    final dir = _diskDir;
    if (dir == null) return;
    _scheduleDiskWrite(key, image, height, convId);
  }

  void _putMemory(String key, ui.Image image, {required double height}) {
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

  /// 从磁盘读回一张图并放进内存；失败 / 损坏会删掉对应条目并返回 false。
  Future<bool> hydrate(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return Future<bool>.value(false);
    if (contains(trimmed)) return Future<bool>.value(true);
    final existing = _hydrating[trimmed];
    if (existing != null) return existing;
    final future = _hydrateFromDisk(trimmed);
    _hydrating[trimmed] = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_hydrating[trimmed], future)) {
          _hydrating.remove(trimmed);
        }
      }),
    );
    return future;
  }

  Future<bool> _hydrateFromDisk(String key) async {
    final entry = _diskIndex[key];
    final dir = _diskDir;
    if (entry == null || dir == null) return false;
    ui.Image? image;
    try {
      final bytes = await _diskFileForKey(key).readAsBytes();
      if (bytes.isEmpty) throw const FormatException('empty png');
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        image = frame.image;
      } finally {
        codec.dispose();
      }
      if (image.width <= 0 || image.height <= 0) {
        throw const FormatException('empty image');
      }
      if (_diskDir == null) {
        image.dispose();
        return false;
      }
      _putMemory(key, image, height: entry.height);
      HtmlBubbleRenderer._rememberHeight(key, entry.height);
      _touchDisk(key);
      return true;
    } catch (_) {
      image?.dispose();
      _dropDiskKey(key);
      _scheduleManifestWrite();
      return false;
    }
  }

  Future<void> hydrateKeys(Iterable<String> keys) async {
    for (final key in keys) {
      await hydrate(key);
    }
  }

  /// hydrate 某段聊天上次记录的气泡图（重进聊天 / 300ms 滑入时提前暖）。
  Future<void> hydrateChat(String convId) async {
    final key = convId.trim();
    if (key.isEmpty) return;
    final keys = _chatKeys[key];
    if (keys == null || keys.isEmpty) return;
    await hydrateKeys(List<String>.of(keys));
  }

  void _scheduleDiskWrite(
    String key,
    ui.Image image,
    double height,
    String? convId,
  ) {
    final widthPx = image.width;
    final heightPx = image.height;
    final encoded = image.toByteData(format: ui.ImageByteFormat.png);
    final chatId = (convId ?? '').trim();
    unawaited(
      _enqueueDiskIo(() async {
        Uint8List bytes;
        try {
          final data = await encoded;
          if (data == null) return;
          bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
        } catch (_) {
          return;
        }
        if (bytes.isEmpty) return;
        final dir = _diskDir;
        if (dir == null) return;
        try {
          await dir.create(recursive: true);
          await _diskFileForKey(key).writeAsBytes(bytes, flush: true);
        } catch (_) {
          return;
        }
        if (!identical(_diskDir, dir)) return;
        final previous = _diskIndex.remove(key);
        if (previous != null) _diskBytes -= previous.bytes;
        _diskIndex[key] = _HtmlBubbleDiskEntry(
          height: height,
          widthPx: widthPx,
          heightPx: heightPx,
          lastUsed: DateTime.now().millisecondsSinceEpoch,
          bytes: bytes.length,
        );
        _diskBytes += bytes.length;
        if (chatId.isNotEmpty) _recordChatKey(chatId, key);
        await _evictDiskIfNeeded();
        await _writeManifest();
      }),
    );
  }

  File _diskFileForKey(String key) {
    final dir = _diskDir!;
    return File('${dir.path}/${HtmlBubbleRenderer.stableHash(key)}.png');
  }

  void _recordChatKey(String convId, String key) {
    final list = _chatKeys.putIfAbsent(convId, () => <String>[]);
    list.remove(key);
    list.add(key);
    while (list.length > 200) {
      list.removeAt(0);
    }
    while (_chatKeys.length > 64) {
      _chatKeys.remove(_chatKeys.keys.first);
    }
  }

  void _removeChatKey(String key) {
    for (final entry in _chatKeys.entries.toList(growable: false)) {
      final list = entry.value;
      list.remove(key);
      if (list.isEmpty) _chatKeys.remove(entry.key);
    }
  }

  void _touchDisk(String key) {
    final entry = _diskIndex.remove(key);
    if (entry == null) return;
    _diskIndex[key] = _HtmlBubbleDiskEntry(
      height: entry.height,
      widthPx: entry.widthPx,
      heightPx: entry.heightPx,
      lastUsed: DateTime.now().millisecondsSinceEpoch,
      bytes: entry.bytes,
    );
    _scheduleManifestWrite();
  }

  void _dropDiskKey(String key) {
    final entry = _diskIndex.remove(key);
    if (entry != null) _diskBytes -= entry.bytes;
    _removeChatKey(key);
    if (_diskDir == null) return;
    try {
      final file = _diskFileForKey(key);
      if (file.existsSync()) file.deleteSync();
    } catch (_) {
      // 删不掉也先当 miss；下次 evict 再清。
    }
  }

  Future<void> _evictDiskIfNeeded() async {
    if (_diskDir == null) return;
    while (_diskIndex.length > diskMaxEntries || _diskBytes > diskMaxBytes) {
      final key = _diskIndex.keys.first;
      final entry = _diskIndex.remove(key);
      if (entry == null) break;
      _diskBytes -= entry.bytes;
      _removeChatKey(key);
      try {
        final file = _diskFileForKey(key);
        if (await file.exists()) await file.delete();
      } catch (_) {
        // 单个文件删不掉不阻塞其它淘汰。
      }
    }
  }

  Future<void> _enqueueDiskIo(Future<void> Function() action) {
    final next = _diskIo.then((_) => action()).catchError((Object _) {});
    _diskIo = next;
    return next;
  }

  void _scheduleManifestWrite() {
    if (_diskDir == null || _manifestScheduled) return;
    _manifestScheduled = true;
    unawaited(
      _enqueueDiskIo(() async {
        _manifestScheduled = false;
        await _writeManifest();
      }),
    );
  }

  Future<void> _writeManifest() async {
    final dir = _diskDir;
    if (dir == null) return;
    try {
      await dir.create(recursive: true);
      final entries = <String, Object?>{};
      for (final entry in _diskIndex.entries) {
        entries[entry.key] = <String, Object?>{
          'file': '${HtmlBubbleRenderer.stableHash(entry.key)}.png',
          'height': entry.value.height,
          'widthPx': entry.value.widthPx,
          'heightPx': entry.value.heightPx,
          'lastUsed': entry.value.lastUsed,
          'bytes': entry.value.bytes,
        };
      }
      final chats = <String, Object?>{};
      for (final entry in _chatKeys.entries) {
        final keys = [
          for (final key in entry.value)
            if (_diskIndex.containsKey(key)) key,
        ];
        if (keys.isNotEmpty) chats[entry.key] = keys;
      }
      final encoded = jsonEncode(<String, Object?>{
        'version': 1,
        'entries': entries,
        'chats': chats,
      });
      await File('${dir.path}/$diskManifestName')
          .writeAsString(encoded, flush: true);
    } catch (_) {
      // manifest 写失败只丢磁盘命中，不影响当前会话。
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
  HtmlBubbleRenderer({HtmlBubbleImageCache? cache, String? convId})
    : cache = cache ?? HtmlBubbleImageCache.instance,
      convId = (convId ?? '').trim().isEmpty ? null : convId!.trim();

  final HtmlBubbleImageCache cache;

  /// 这张渲染器所属聊天，用于把磁盘截图按聊天归档，重进时精准预热。
  final String? convId;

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

  /// 正在从磁盘 hydrate 的 key：避免同一张图重复解码。
  final Set<String> _hydratingFromDisk = <String>{};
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

  /// 跨进程稳定的 FNV-1a 64-bit 摘要（16 位小写 hex）。
  ///
  /// Dart 的 [Object.hashCode] 不保证进程重启后不变，不能做磁盘缓存身份。
  /// 这里按 32-bit 高低位手算，避免依赖 native int 溢出行为；同一输入永远
  /// 得到同一个值。用 FNV-1a：先异或字节，再乘 64-bit 素数
  /// `0x100000001b3`。
  static String stableHash(String input) {
    const primeHigh = 0x00000100;
    const primeLow = 0x000001B3;
    var high = 0xcbf29ce4;
    var low = 0x84222325;
    for (final byte in utf8.encode(input)) {
      low ^= byte;
      final currentLow = low;
      final product = currentLow * primeLow;
      final carry = product >> 32;
      low = product & 0xFFFFFFFF;
      high = (high * primeLow + currentLow * primeHigh + carry) & 0xFFFFFFFF;
    }
    final highHex = high.toRadixString(16).padLeft(8, '0');
    final lowHex = low.toRadixString(16).padLeft(8, '0');
    return '$highHex$lowHex';
  }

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
        '${fontSize.toStringAsFixed(1)}|${stableHash(css)}|'
        '${stableHash(richTextCss)}|$role|${brightness.name}|'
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
    if (cache.hasDisk(request.key)) {
      // 磁盘已有：不排 WebView，先 hydrate；只有失败才回退到截图队列。
      if (_hydratingFromDisk.add(request.key)) {
        unawaited(_hydrateThenMaybeCapture(request));
      }
      return;
    }
    _queuedKeys.add(request.key);
    _queue.add(request);
    _schedulePump();
  }

  Future<void> _hydrateThenMaybeCapture(HtmlBubbleRequest request) async {
    final key = request.key;
    var hydrated = false;
    try {
      hydrated = await cache.hydrate(key);
    } catch (_) {
      hydrated = false;
    }
    _hydratingFromDisk.remove(key);
    if (_disposed) return;
    if (hydrated && cache.contains(key)) {
      final height = cache.heightFor(key);
      if (height != null) _rememberHeight(key, height);
      _failedKeys.remove(key);
      _notifyKeySettled(key);
      notifyListeners();
      return;
    }
    if (_captureUnsupported) return;
    if (cache.contains(key) ||
        _queuedKeys.contains(key) ||
        _failedKeys.contains(key)) {
      return;
    }
    _queuedKeys.add(key);
    _queue.add(request);
    _schedulePump();
  }

  @visibleForTesting
  int get queuedRequestCountForTest => _queue.length;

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
    cache.put(key, image, height: height, convId: convId);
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
    _hydratingFromDisk.clear();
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
