import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../widgets/frosted_chrome.dart';
import 'advanced_rendering.dart';
import 'custom_themes.dart';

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

  bool get hasImage => active && provider != null;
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

  final Map<String, ChatBackground> _lastByChat = <String, ChatBackground>{};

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

  ChatBackground get defaultBackground => const ChatBackground(
    provider: AssetImage(defaultBundledAsset),
    bundledAsset: defaultBundledAsset,
    sourceKey: defaultBundledAsset,
  );

  /// 进入聊天第一帧用的背景：上次这段聊天的背景，否则默认图书馆。
  ChatBackground initialFor(String convId) {
    final key = convId.trim();
    if (key.isEmpty) return defaultBackground;
    return _lastByChat[key] ?? defaultBackground;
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

  /// 当前背景若绑定的是打包资源，返回它已解码的像素；用户图 / 纯 CSS 返回 null。
  ui.Image? decodedImageForBackground(ChatBackground? background) {
    if (background == null || !background.active) return null;
    final bundled = (background.bundledAsset ?? '').trim();
    if (bundled.isNotEmpty) return decodedImageFor(bundled);
    final provider = background.provider;
    if (provider is AssetImage) return decodedImageFor(provider.assetName);
    return null;
  }

  /// 已预模糊的场景图（asset name）。模糊还没做完时返回 null，调用方继续
  /// 走实时 BackdropFilter 兜底。
  ui.Image? blurredImageFor(String? asset) {
    final key = (asset ?? '').trim();
    if (key.isEmpty) return null;
    return _blurredImages[key];
  }

  /// 当前背景若绑定的是打包资源，返回预模糊副本；用户图 / 纯 CSS 返回 null。
  ui.Image? blurredImageForBackground(ChatBackground? background) {
    if (background == null || !background.active) return null;
    final bundled = (background.bundledAsset ?? '').trim();
    if (bundled.isNotEmpty) return blurredImageFor(bundled);
    final provider = background.provider;
    if (provider is AssetImage) return blurredImageFor(provider.assetName);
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
    _decodingAll = null;
  }

  void _remember(String convId, ChatBackground background) {
    _lastByChat.remove(convId);
    _lastByChat[convId] = background;
    while (_lastByChat.length > _maxChats) {
      _lastByChat.remove(_lastByChat.keys.first);
    }
  }
}
