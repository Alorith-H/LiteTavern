import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../widgets/frosted_chrome.dart';
import 'advanced_rendering.dart';
import 'custom_themes.dart';
import 'storage.dart';

/// 聊天背景在第一帧要画什么（v0.50.0 进出闪烁修复）。
///
/// [active] 表示这段聊天在高级渲染下应该有聊天背景层（即使没有图片，
/// 主题 CSS 也可能画颜色）；[provider] 才是实际 JPEG / 用户图。
class ChatBackground {
  const ChatBackground({
    this.provider,
    this.bundledAsset,
    this.active = true,
    this.sourceKey = '',
    this.awaitingImage = false,
  });

  /// 显式「不使用自定义主题」：没有背景层。
  static const ChatBackground none = ChatBackground(active: false);

  /// 场景照片首帧 / 解码中铺在下面的不透明深色兜底。
  ///
  /// 取图书馆 JPEG 的暗部颜色（亮度远低于 0.1）：图片还没解出第一帧、
  /// 或 `Image` 的 frameBuilder 拿到 `frame == null` 时，露出的必须是这个
  /// 深色，而**绝不能**是浅色主题的 scaffold 奶油色（会与照片混成一片白）。
  static const Color sceneFallbackColor = Color(0xFF1A1512);

  final ImageProvider? provider;

  /// 内置场景：Flutter 直接按 asset 铺图，不再等 base64 data URI。
  final String? bundledAsset;

  final bool active;

  /// 用来在重进同一段聊天时复用同一个 provider / 已解码图。
  final String sourceKey;

  /// 位图还没就绪（例如刚改成用户上传、还没有可复用的 provider）。
  /// 为 true 时聊天页必须先铺 [sceneFallbackColor]，不能露出浅色 scaffold。
  final bool awaitingImage;

  bool get hasImage => active && provider != null;

  /// 有照片、或正在等照片：底下用深色兜底。纯 CSS / 小说纸面为 false。
  bool get expectsBitmap =>
      awaitingImage ||
      provider != null ||
      (bundledAsset ?? '').trim().isNotEmpty;
}

/// 聊天背景的跨页面小缓存 + 首帧选择。
///
/// 关键约束：
/// - 进入聊天时**先**用这段聊天上次的背景；没有则用默认图书馆。
/// - 内置场景一律 `AssetImage(bundledAsset)`，不依赖 `loadAssetDataUris`
///   生成的内存图。
/// - 显式不用主题的聊天会记住「没有背景」，下次进入不会先铺图书馆再闪掉。
class ChatBackgroundCache {
  ChatBackgroundCache._();

  static final ChatBackgroundCache instance = ChatBackgroundCache._();

  static const String defaultBundledAsset =
      'assets/chat_backgrounds/library.jpg';

  /// 五个随 App 打包的场景 JPEG（与 [CustomThemeStore.builtins] 对齐）。
  static const List<String> bundledAssets = <String>[
    defaultBundledAsset,
    'assets/chat_backgrounds/classroom.jpg',
    'assets/chat_backgrounds/cafe.jpg',
    'assets/chat_backgrounds/bedroom.jpg',
    'assets/chat_backgrounds/street.jpg',
  ];

  static const int _maxChats = 48;

  /// 用户上传壁纸解码后的长边上限。
  ///
  /// 内置场景只有 720×1280；相册原图即使文件 ≤ 8MB 也可能有 4000+ 像素。
  /// 预模糊只需要一张够整窗裁剪的清晰底图，超过这个长边的部分只会多占
  /// 显存、拉长解码时间。
  static const int maxLongEdge = 1280;

  /// 用户上传壁纸最多保留多少组「原图 + 预模糊」。
  ///
  /// 内置的五张场景图永远不参与淘汰；这里只约束 key 不在
  /// [bundledAssets] 里的用户图，避免连续预览上传时无限累积位图。
  static const int maxUserPinnedKeys = 8;

  final Map<String, ChatBackground> _lastByChat = <String, ChatBackground>{};

  /// 用户壁纸的 LRU 顺序（最早 pin 的在最前）。内置资源不进来。
  final List<String> _userKeyOrder = <String>[];

  /// 已解码的场景 JPEG：强引用留在单例里，ImageCache 淘汰 / precache
  /// 监听器移除都不会把它丢掉。聊天页背景层优先用这里的 [ui.Image] 画
  /// 第一帧像素。
  final Map<String, ui.Image> _decodedImages = <String, ui.Image>{};

  /// 解码图的预模糊副本：磨砂带直接把它当「整窗壁纸窗口」裁着画，
  /// 不再每帧对整条带跑 sigma 32 的 BackdropFilter。
  ///
  /// 按 asset 缓存，[clear] 时和原图一起 dispose。
  final Map<String, ui.Image> _blurredImages = <String, ui.Image>{};

  /// 预模糊 σ 与 [FrostedChromeMaterial.blurSigma] 保持一致（32dp）。
  static const double blurredSigma = FrostedChromeMaterial.blurSigma;

  /// 预模糊在 1/2 分辨率上做：霜面本来就是糊的，省一半以上显存。
  /// 模糊 σ 仍用 [blurredSigma]（与磨砂带一致）；放大回全屏后宁可略重，
  /// 也不要让壁纸细节比原来的实时磨砂更锐。
  static const double blurredDownsample = 0.5;

  /// 同一资源只解一次；解码失败返回 null，不影响其它资源。
  final Map<String, Future<ui.Image?>> _decoding =
      <String, Future<ui.Image?>>{};

  /// 全量预热只跑一次；[clear] 后允许测试重新开始。
  Future<void>? _decodingAll;

  /// 解码代次：clear 之后旧任务即使完成也不能再塞回缓存。
  int _decodeGeneration = 0;

  /// 测试里关掉真实 JPEG 解码：flutter_tester 上 instantiateImageCodec
  /// 可能卡住整个 isolate，连 timeout 都跑不了。
  @visibleForTesting
  static bool assetDecodeEnabled = true;

  /// 把 [width]×[height] 等比缩到长边不超过 [maxLongEdge]。
  ///
  /// - 非正尺寸视为空图，返回 [Size.zero]；
  /// - 长边本来就在上限内时原样返回，绝不放大；
  /// - 超限时按长边 = 上限缩放，两边四舍五入且至少为 1。
  ///
  /// 纯函数，不碰缓存 / 编解码器，测试可以直接对网格断言。
  static Size scaledSize(
    int width,
    int height, {
    num maxLongEdge = ChatBackgroundCache.maxLongEdge,
  }) {
    final cap = maxLongEdge.toDouble();
    if (width <= 0 || height <= 0 || cap <= 0) return Size.zero;
    final longEdge = math.max(width, height);
    if (longEdge <= cap) {
      return Size(width.toDouble(), height.toDouble());
    }
    final scale = cap / longEdge;
    final scaledWidth = math.max(1, (width * scale).round());
    final scaledHeight = math.max(1, (height * scale).round());
    return Size(scaledWidth.toDouble(), scaledHeight.toDouble());
  }

  /// 两个目标尺寸只传长边，让引擎自己按比例算出另一边；没超过上限则不缩放。
  static ({int? width, int? height}) _decodeTarget(int width, int height) {
    final scaled = scaledSize(width, height);
    final targetWidth = scaled.width.round();
    final targetHeight = scaled.height.round();
    if (targetWidth >= width && targetHeight >= height) {
      return (width: null, height: null);
    }
    if (width >= height) return (width: targetWidth, height: null);
    return (width: null, height: targetHeight);
  }

  ChatBackground get defaultBackground => const ChatBackground(
    provider: AssetImage(defaultBundledAsset),
    bundledAsset: defaultBundledAsset,
    sourceKey: defaultBundledAsset,
  );

  /// 当前 App 默认背景对应的内置场景；默认不是内置主题时回落图书馆。
  ///
  /// 首帧不能再盲目复用「上次这段聊天画过的场景」：用户可能刚把 App 默认
  /// 或这段聊天的绑定改掉，重进时应立即按新配置铺图。
  ChatBackground get currentDefaultBuiltin {
    final theme = CustomThemeStore.builtinById(AppSettings.defaultBackgroundId);
    final bundled = (theme?.bundledAsset ?? '').trim();
    if (theme == null || bundled.isEmpty) return defaultBackground;
    final relative = (theme.background ?? '').trim();
    return ChatBackground(
      provider: AssetImage(bundled),
      bundledAsset: bundled,
      sourceKey: '${theme.id}|$bundled|$relative',
    );
  }

  /// 进入聊天第一帧用的背景：当前绑定 / 默认优先，必要时复用同 sourceKey
  /// 的已解析 provider；绑定表还没 hydrate 时保留旧版「上次场景」行为。
  ChatBackground initialFor(String convId) {
    final key = convId.trim();
    // 空 convId 不能记住「显式不用主题」：首帧始终铺当前 App 默认内置。
    if (key.isEmpty) return currentDefaultBuiltin;

    if (!CustomThemeStore.bindingsHydrated) {
      return _lastByChat[key] ?? currentDefaultBuiltin;
    }

    final override = CustomThemeStore.partsOverrideForChatSync(key);
    if (override == null) return _defaultOrMatchingRemembered(key);
    if (override.isEmpty) return ChatBackground.none;

    final backgroundId = (override.backgroundId ?? '').trim();
    if (backgroundId.isEmpty) return _defaultOrMatchingRemembered(key);
    if (CustomThemeStore.isNoThemeId(backgroundId)) {
      return ChatBackground.none;
    }

    final builtin = CustomThemeStore.builtinById(backgroundId);
    if (builtin != null) {
      final bundled = (builtin.bundledAsset ?? '').trim();
      final relative = (builtin.background ?? '').trim();
      final sourceKey = '${builtin.id}|$bundled|$relative';
      final remembered = _matchingRemembered(key, sourceKey);
      if (remembered != null) return remembered;
      if (bundled.isEmpty) {
        // 纯 CSS 预设当背景：没有可立即铺的图，但仍算有背景层。
        return ChatBackground(sourceKey: sourceKey);
      }
      return ChatBackground(
        provider: AssetImage(bundled),
        bundledAsset: bundled,
        sourceKey: sourceKey,
      );
    }

    // 用户上传背景：只有已经记住同一主题的 provider 时才复用；否则首帧
    // 保持 active、没有图片，让聊天页铺 sceneFallbackColor 深色底，等
    // resolveForChat 解码。绝不能回落 none（会露出浅色 scaffold），也
    // 不能闪一张别的场景。
    final remembered = _lastByChat[key];
    if (remembered != null &&
        remembered.active &&
        remembered.sourceKey.startsWith('$backgroundId|')) {
      return remembered;
    }
    return _pendingUploadBackground(backgroundId);
  }

  ChatBackground _defaultOrMatchingRemembered(String key) {
    final defaultId = AppSettings.defaultBackgroundId;
    final builtin = CustomThemeStore.builtinById(defaultId);
    final bundled = (builtin?.bundledAsset ?? '').trim();

    // 默认仍是内置场景：同 sourceKey 才复用上次的 provider，否则立即铺
    // 当前内置图。
    if (builtin != null && bundled.isNotEmpty) {
      final current = currentDefaultBuiltin;
      return _matchingRemembered(key, current.sourceKey) ?? current;
    }

    // 默认是用户上传壁纸（或没有可铺的内置资源）：只有上次记住的就是
    // 同一张上传图时才复用；否则首帧保持 active、没有图片，聊天页铺
    // sceneFallbackColor 深色底，等 resolveForChat 解码。不能回落 none
    // （浅色 scaffold），也不能回落图书馆兜底。
    final remembered = _lastByChat[key];
    if (remembered != null &&
        remembered.active &&
        remembered.sourceKey.startsWith('$defaultId|')) {
      return remembered;
    }
    return _pendingUploadBackground(defaultId);
  }

  /// 用户上传壁纸还没有可复用的 provider：背景层仍然要在，这样首帧是
  /// [ChatBackground.sceneFallbackColor] 深色底 + 不透明滑入，而不是
  /// 浅色 scaffold，也不是上一张内置场景。
  ChatBackground _pendingUploadBackground(String backgroundId) {
    final id = backgroundId.trim();
    return ChatBackground(
      sourceKey: id.isEmpty ? '' : '$id|',
      awaitingImage: id.isNotEmpty,
    );
  }

  ChatBackground? _matchingRemembered(String key, String sourceKey) {
    final remembered = _lastByChat[key];
    if (remembered == null || !remembered.active) return null;
    return remembered.sourceKey == sourceKey ? remembered : null;
  }

  /// 根据当前绑定主题解析背景。
  ///
  /// - 高级渲染关着 / 显式不用主题 → [ChatBackground.none]；
  /// - 内置场景 → [AssetImage]（已随 App 预加载）；
  /// - 用户主题背景 → 已解码过的缓存 provider，否则用资源 data URI 建
  ///   `MemoryImage`，由调用方在切换前 precache。
  ChatBackground? resolveForChat({
    required String convId,
    required CustomTheme? theme,
    required bool advancedRenderingEnabled,
    required Map<String, String> assets,
  }) {
    final key = convId.trim();
    if (!advancedRenderingEnabled || theme == null) {
      if (key.isNotEmpty && advancedRenderingEnabled) {
        _remember(key, ChatBackground.none);
      }
      return null;
    }

    final bundled = (theme.bundledAsset ?? '').trim();
    final relative = (theme.background ?? '').trim();
    final sourceKey = '${theme.id}|$bundled|$relative';
    final cached = key.isEmpty ? null : _lastByChat[key];
    if (cached != null && cached.active && cached.sourceKey == sourceKey) {
      return cached; // 重进同一段聊天：复用同一个 provider，避免再解码一帧
    }

    final ChatBackground resolved;
    if (bundled.isNotEmpty) {
      resolved = ChatBackground(
        provider: AssetImage(bundled),
        bundledAsset: bundled,
        sourceKey: sourceKey,
      );
    } else {
      final dataUri = relative.isEmpty ? null : assets[relative];
      final bytes = AdvancedRendering.bytesFromDataUri(dataUri);
      resolved = ChatBackground(
        provider: bytes == null || bytes.isEmpty ? null : MemoryImage(bytes),
        sourceKey: sourceKey,
      );
    }
    if (key.isNotEmpty) _remember(key, resolved);
    return resolved;
  }

  /// 构建时选择背景层：加载中先用首帧缓存，加载完成后再用绑定结果。
  ChatBackground? planForBuild({
    required bool advancedRenderingEnabled,
    required bool resolved,
    required ChatBackground? resolvedBackground,
    required ChatBackground initial,
  }) {
    if (!advancedRenderingEnabled) return null;
    if (!resolved) return initial.active ? initial : null;
    return resolvedBackground?.active == true ? resolvedBackground : null;
  }

  /// 已解码的场景图（[asset] 为 asset name）。没有解码完成时返回 null。
  ui.Image? decodedImageFor(String? asset) {
    final key = (asset ?? '').trim();
    if (key.isEmpty) return null;
    return _decodedImages[key];
  }

  /// 当前背景的已解码像素：内置资源按 asset 查，用户上传按 [sourceKey] 查；
  /// 纯 CSS 主题没有 key，返回 null。
  ui.Image? decodedImageForBackground(ChatBackground? background) {
    if (background == null || !background.active) return null;
    final bundled = (background.bundledAsset ?? '').trim();
    if (bundled.isNotEmpty) return decodedImageFor(bundled);
    final provider = background.provider;
    if (provider is AssetImage) return decodedImageFor(provider.assetName);
    final sourceKey = background.sourceKey.trim();
    if (sourceKey.isNotEmpty && background.provider != null) {
      return decodedImageFor(sourceKey);
    }
    return null;
  }

  /// 已预模糊的场景图（asset name）。模糊还没做完时返回 null，调用方继续
  /// 走实时 BackdropFilter 兜底。
  ui.Image? blurredImageFor(String? asset) {
    final key = (asset ?? '').trim();
    if (key.isEmpty) return null;
    return _blurredImages[key];
  }

  /// 当前背景的预模糊副本：内置资源按 asset 查，用户上传按 [sourceKey] 查；
  /// 模糊还没做完 / 纯 CSS 时返回 null，调用方继续走实时 BackdropFilter。
  ui.Image? blurredImageForBackground(ChatBackground? background) {
    if (background == null || !background.active) return null;
    final bundled = (background.bundledAsset ?? '').trim();
    if (bundled.isNotEmpty) return blurredImageFor(bundled);
    final provider = background.provider;
    if (provider is AssetImage) return blurredImageFor(provider.assetName);
    final sourceKey = background.sourceKey.trim();
    if (sourceKey.isNotEmpty && background.provider != null) {
      return blurredImageFor(sourceKey);
    }
    return null;
  }

  /// 解码五个场景 JPEG：[defaultBundledAsset]（图书馆）优先，其它四张随后。
  ///
  /// 不依赖 BuildContext，也不经过 ImageCache，因此可以在 `main()` 里
  /// `ensureInitialized` 之后立刻开始。重复调用复用同一个 future。
  Future<void> decodeBundled() {
    final running = _decodingAll;
    if (running != null) return running;
    final future = _decodeAllBundled();
    _decodingAll = future;
    return future;
  }

  Future<void> _decodeAllBundled() async {
    for (final asset in bundledAssets) {
      await decodeAsset(asset);
    }
  }

  /// 解码单个资源并 pin 住 [ui.Image]。解码失败返回 null。
  Future<ui.Image?> decodeAsset(String asset) async {
    final key = asset.trim();
    if (key.isEmpty) return null;
    final cached = _decodedImages[key];
    if (cached != null) return cached;
    final inFlight = _decoding[key];
    if (inFlight != null) return inFlight;

    final generation = _decodeGeneration;
    final future = _loadAndDecodeImage(key, generation);
    _decoding[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_decoding[key], future)) _decoding.remove(key);
    }
  }

  /// 解码用户上传壁纸的字节并 pin 住长边上限内的原图 + 预模糊副本。
  ///
  /// [key] 用 [ChatBackground.sourceKey]（或测试里的等价稳定字符串），
  /// 与 bundled asset path 共用同一套 decoded / blurred / single-flight /
  /// clear() 代次规则。字节为空、解码失败或 [assetDecodeEnabled] 为 false
  /// 时返回 null，让聊天页继续走原来的实时模糊。
  Future<ui.Image?> decodeBytes(String key, Uint8List bytes) async {
    final cacheKey = key.trim();
    if (cacheKey.isEmpty || bytes.isEmpty) return null;
    if (!assetDecodeEnabled) return null;
    final cached = _decodedImages[cacheKey];
    if (cached != null) {
      _touchUserKey(cacheKey);
      return cached;
    }
    final inFlight = _decoding[cacheKey];
    if (inFlight != null) return inFlight;

    final generation = _decodeGeneration;
    final future = _loadAndDecodeBytes(cacheKey, bytes, generation);
    _decoding[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_decoding[cacheKey], future)) _decoding.remove(cacheKey);
    }
  }

  Future<ui.Image?> _loadAndDecodeBytes(
    String key,
    Uint8List bytes,
    int generation,
  ) async {
    ui.Codec? codec;
    ui.Image? image;
    try {
      // 先读文件头拿像素尺寸，只把长边交给 codec；这样 4000px 相册图
      // 不会先完整解出一帧再缩。
      final headerSize = _imageSizeFromHeader(bytes);
      int? targetWidth;
      int? targetHeight;
      if (headerSize != null && headerSize.width > 0 && headerSize.height > 0) {
        final target = _decodeTarget(
          headerSize.width.round(),
          headerSize.height.round(),
        );
        targetWidth = target.width;
        targetHeight = target.height;
      }
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
      final frame = await codec.getNextFrame();
      image = frame.image;

      // 文件头解析失败 / 解析不准时兜底再缩一次；正常情况下目标尺寸已经
      // 命中，这里不会重复光栅化。
      final scaled = scaledSize(image.width, image.height);
      final scaledWidth = scaled.width.round();
      final scaledHeight = scaled.height.round();
      if (scaledWidth != image.width || scaledHeight != image.height) {
        final resized = await _drawScaled(image, scaledWidth, scaledHeight);
        image.dispose();
        image = resized;
      }

      if (generation != _decodeGeneration) {
        image.dispose();
        return null;
      }
      final previous = _decodedImages[key];
      if (previous != null && !identical(previous, image)) {
        previous.dispose();
      }
      _decodedImages[key] = image;
      _touchUserKey(key);
      final previousBlurred = _blurredImages.remove(key);
      if (previousBlurred != null) previousBlurred.dispose();
      try {
        await _buildBlurred(key, image, generation);
      } catch (_) {
        // 没有模糊副本时磨砂带仍走实时 BackdropFilter。
      }
      return image;
    } catch (_) {
      image?.dispose();
      return null;
    } finally {
      codec?.dispose();
    }
  }

  /// 从 PNG / JPEG / WebP / GIF 文件头读像素尺寸；识别不了返回 null。
  ///
  /// 只读几十个字节，不必先解出一张全分辨率位图。
  static Size? _imageSizeFromHeader(Uint8List bytes) {
    if (bytes.length >= 24 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[12] == 0x49 && // IHDR
        bytes[13] == 0x48 &&
        bytes[14] == 0x44 &&
        bytes[15] == 0x52) {
      final width = _readUint32BE(bytes, 16);
      final height = _readUint32BE(bytes, 20);
      if (width > 0 && height > 0) {
        return Size(width.toDouble(), height.toDouble());
      }
      return null;
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        !(bytes[2] == 0xFF && bytes[3] == 0xD9)) {
      return _jpegSize(bytes);
    }
    if (bytes.length >= 30 &&
        _matchesAscii(bytes, 0, 'RIFF') &&
        _matchesAscii(bytes, 8, 'WEBP')) {
      return _webpSize(bytes);
    }
    if (bytes.length >= 10 &&
        (_matchesAscii(bytes, 0, 'GIF87a') ||
            _matchesAscii(bytes, 0, 'GIF89a'))) {
      // GIF 尺寸是小端 uint16。
      final width = bytes[6] | (bytes[7] << 8);
      final height = bytes[8] | (bytes[9] << 8);
      if (width > 0 && height > 0) {
        return Size(width.toDouble(), height.toDouble());
      }
    }
    return null;
  }

  static Size? _jpegSize(Uint8List bytes) {
    var pos = 2;
    while (pos + 4 <= bytes.length) {
      if (bytes[pos] != 0xFF) {
        pos++;
        continue;
      }
      var marker = bytes[pos + 1];
      while (marker == 0xFF) {
        pos++;
        if (pos + 1 >= bytes.length) return null;
        marker = bytes[pos + 1];
      }
      // 独立标记：SOI / EOI / RSTn / TEM，没有 length 字段。
      if (marker == 0xD8 ||
          marker == 0xD9 ||
          marker == 0x01 ||
          (marker >= 0xD0 && marker <= 0xD7)) {
        pos += 2;
        continue;
      }
      // SOF 一定在 SOS 之前；走到扫描数据还没找到尺寸就放弃，避免把
      // 熵编码里的 0xFF 当成段头。
      if (marker == 0xDA) return null;
      if (pos + 4 > bytes.length) return null;
      final length = (bytes[pos + 2] << 8) | bytes[pos + 3];
      if (length < 2) return null;
      final isStartOfFrame =
          (marker >= 0xC0 && marker <= 0xC3) ||
          (marker >= 0xC5 && marker <= 0xC7) ||
          (marker >= 0xC9 && marker <= 0xCB) ||
          (marker >= 0xCD && marker <= 0xCF);
      if (isStartOfFrame) {
        if (pos + 9 > bytes.length) return null;
        final height = (bytes[pos + 5] << 8) | bytes[pos + 6];
        final width = (bytes[pos + 7] << 8) | bytes[pos + 8];
        if (width > 0 && height > 0) {
          return Size(width.toDouble(), height.toDouble());
        }
        return null;
      }
      pos += 2 + length;
    }
    return null;
  }

  static Size? _webpSize(Uint8List bytes) {
    final fourcc = String.fromCharCodes(bytes.sublist(12, 16));
    if (fourcc == 'VP8X') {
      if (bytes.length < 30) return null;
      final width = 1 + bytes[24] + (bytes[25] << 8) + (bytes[26] << 16);
      final height = 1 + bytes[27] + (bytes[28] << 8) + (bytes[29] << 16);
      if (width > 0 && height > 0) {
        return Size(width.toDouble(), height.toDouble());
      }
      return null;
    }
    if (fourcc == 'VP8 ') {
      if (bytes.length < 30) return null;
      if (bytes[23] != 0x9D || bytes[24] != 0x01 || bytes[25] != 0x2A) {
        return null;
      }
      final width = (bytes[26] | (bytes[27] << 8)) & 0x3FFF;
      final height = (bytes[28] | (bytes[29] << 8)) & 0x3FFF;
      if (width > 0 && height > 0) {
        return Size(width.toDouble(), height.toDouble());
      }
      return null;
    }
    if (fourcc == 'VP8L') {
      if (bytes.length < 25 || bytes[20] != 0x2F) return null;
      final b0 = bytes[21];
      final b1 = bytes[22];
      final b2 = bytes[23];
      final b3 = bytes[24];
      final width = 1 + (((b1 & 0x3F) << 8) | b0);
      final height = 1 + (((b3 & 0x0F) << 10) | (b2 << 2) | ((b1 & 0xC0) >> 6));
      if (width > 0 && height > 0) {
        return Size(width.toDouble(), height.toDouble());
      }
    }
    return null;
  }

  static int _readUint32BE(Uint8List bytes, int offset) {
    return (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
  }

  static bool _matchesAscii(Uint8List bytes, int offset, String value) {
    if (offset + value.length > bytes.length) return false;
    for (var i = 0; i < value.length; i++) {
      if (bytes[offset + i] != value.codeUnitAt(i)) return false;
    }
    return true;
  }

  Future<ui.Image?> _loadAndDecodeImage(String asset, int generation) async {
    if (!assetDecodeEnabled) return null;
    ui.Codec? codec;
    ui.Image? image;
    try {
      final data = await rootBundle.load(asset);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      image = frame.image;
      // clear() 之后完成的旧任务直接丢弃，保证测试之间互不污染。
      if (generation != _decodeGeneration) {
        image.dispose();
        return null;
      }
      final previous = _decodedImages[asset];
      if (previous != null && !identical(previous, image)) {
        previous.dispose();
      }
      _decodedImages[asset] = image;
      final previousBlurred = _blurredImages.remove(asset);
      if (previousBlurred != null) previousBlurred.dispose();
      // 在解码 future 里顺手把预模糊副本做掉，不占滚动 / 键盘帧。
      // 失败只影响兜底路径，不能让已经解出的原图一起作废。
      try {
        await _buildBlurred(asset, image, generation);
      } catch (_) {
        // 忽略：没有模糊副本时磨砂带仍走 BackdropFilter。
      }
      return image;
    } catch (_) {
      // 裁剪包 / 测试环境可能没有某张图：跳过这一张，不影响其它背景。
      image?.dispose();
      return null;
    } finally {
      codec?.dispose();
    }
  }

  /// 生成并 pin 一张预模糊副本；失败 / clear 代次变化时丢弃。
  Future<void> _buildBlurred(
    String asset,
    ui.Image source,
    int generation,
  ) async {
    ui.Image? blurred;
    try {
      blurred = await _blurImage(source);
    } catch (_) {
      // 某些引擎 / 测试环境不支持光栅化 imageFilter：继续用 BackdropFilter。
      return;
    }
    if (blurred == null) return;
    if (generation != _decodeGeneration) {
      blurred.dispose();
      return;
    }
    final old = _blurredImages.remove(asset);
    if (old != null && !identical(old, blurred)) old.dispose();
    _blurredImages[asset] = blurred;
  }

  /// 先缩到 1/2 分辨率，再在缩略图上做 sigma 32 的模糊。分两步是为了
  /// 不让 σ 跟着 draw 的缩放变；放大回全屏后霜面只会更糊，不会更锐。
  Future<ui.Image?> _blurImage(ui.Image source) async {
    if (source.width <= 0 || source.height <= 0) return null;
    final width = math.max(1, (source.width * blurredDownsample).round());
    final height = math.max(1, (source.height * blurredDownsample).round());
    ui.Image? scaled;
    ui.Picture? picture;
    try {
      scaled = await _drawScaled(source, width, height);
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawImage(
        scaled,
        ui.Offset.zero,
        ui.Paint()
          ..filterQuality = ui.FilterQuality.medium
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: blurredSigma,
            sigmaY: blurredSigma,
            tileMode: ui.TileMode.clamp,
          ),
      );
      picture = recorder.endRecording();
      return await picture.toImage(width, height);
    } finally {
      picture?.dispose();
      scaled?.dispose();
    }
  }

  Future<ui.Image> _drawScaled(ui.Image source, int width, int height) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      source,
      ui.Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble()),
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }

  /// 给聊天页首帧用的 ImageCache 预热。测试里 [assetDecodeEnabled] 为
  /// false 时直接跳过，避免 flutter_tester 在 JPEG 解码上卡住 isolate。
  Future<void> precacheProvider(ImageProvider provider, BuildContext context) {
    if (!assetDecodeEnabled) return Future<void>.value();
    return precacheImage(provider, context);
  }

  /// App 启动时预热五个场景 JPEG，避免第一次进聊天晚一帧。
  ///
  /// 先无 context 解码并 pin 住（第一帧可直接画像素），再顺手把
  /// ImageCache 也暖一遍，供普通 `Image` widget 直接命中。
  Future<void> precacheBundled(BuildContext context) async {
    unawaited(decodeBundled());
    if (!assetDecodeEnabled) return;
    for (final asset in bundledAssets) {
      if (!context.mounted) return;
      try {
        await precacheImage(AssetImage(asset), context);
      } catch (_) {
        // 测试 / 裁剪包可能没有打包某个资源：跳过，不影响其它背景。
      }
    }
  }

  /// 测试用：直接 pin 一张已解码图，不走 rootBundle。
  ///
  /// [blur] 默认 false：flutter_tester 上不必为了测图片缓存去跑光栅化
  /// imageFilter；需要模糊副本时用 [pinBlurredForTest] 直接 pin。
  @visibleForTesting
  void pinDecodedForTest(String asset, ui.Image image, {bool blur = false}) {
    final key = asset.trim();
    if (key.isEmpty) return;
    final previous = _decodedImages[key];
    if (previous != null && !identical(previous, image)) {
      previous.dispose();
    }
    _decodedImages[key] = image;
    _touchUserKey(key);
    final previousBlurred = _blurredImages.remove(key);
    if (previousBlurred != null) previousBlurred.dispose();
    if (blur) {
      unawaited(_buildBlurred(key, image, _decodeGeneration));
    }
  }

  /// 测试用：直接 pin 一张预模糊副本，跳过真实 blur。
  @visibleForTesting
  void pinBlurredForTest(String asset, ui.Image image) {
    final key = asset.trim();
    if (key.isEmpty) return;
    final previous = _blurredImages[key];
    if (previous != null && !identical(previous, image)) {
      previous.dispose();
    }
    _blurredImages[key] = image;
    _touchUserKey(key);
  }

  @visibleForTesting
  void clear() {
    _lastByChat.clear();
    _decodeGeneration++;
    for (final image in _decodedImages.values) {
      image.dispose();
    }
    _decodedImages.clear();
    for (final image in _blurredImages.values) {
      image.dispose();
    }
    _blurredImages.clear();
    _decoding.clear();
    _userKeyOrder.clear();
    _decodingAll = null;
  }

  bool _isBundledKey(String key) => bundledAssets.contains(key);

  /// 用户图 pin 后进入 LRU 尾部；超过上限时只淘汰最早的用户 key。
  /// 内置五张场景图永远不进这个队列。
  void _touchUserKey(String key) {
    if (key.isEmpty || _isBundledKey(key)) return;
    _userKeyOrder.remove(key);
    _userKeyOrder.add(key);
    while (_userKeyOrder.length > maxUserPinnedKeys) {
      _evictKey(_userKeyOrder.removeAt(0));
    }
  }

  void _evictKey(String key) {
    final decoded = _decodedImages.remove(key);
    decoded?.dispose();
    final blurred = _blurredImages.remove(key);
    blurred?.dispose();
    _decoding.remove(key);
  }

  void _remember(String convId, ChatBackground background) {
    _lastByChat.remove(convId);
    _lastByChat[convId] = background;
    while (_lastByChat.length > _maxChats) {
      _lastByChat.remove(_lastByChat.keys.first);
    }
  }
}
