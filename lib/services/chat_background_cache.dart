import 'package:flutter/widgets.dart';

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

  /// 六个随 App 打包的场景 JPEG（与 [CustomThemeStore.builtins] 对齐）。
  static const List<String> bundledAssets = <String>[
    defaultBundledAsset,
    'assets/chat_backgrounds/classroom.jpg',
    'assets/chat_backgrounds/cafe.jpg',
    'assets/chat_backgrounds/bedroom.jpg',
    'assets/chat_backgrounds/tatami.jpg',
    'assets/chat_backgrounds/street.jpg',
  ];

  static const int _maxChats = 48;

  final Map<String, ChatBackground> _lastByChat = <String, ChatBackground>{};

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

  /// App 启动时预热六个场景 JPEG，避免第一次进聊天晚一帧。
  Future<void> precacheBundled(BuildContext context) async {
    for (final asset in bundledAssets) {
      if (!context.mounted) return;
      try {
        await precacheImage(AssetImage(asset), context);
      } catch (_) {
        // 测试 / 裁剪包可能没有打包某个资源：跳过，不影响其它背景。
      }
    }
  }

  @visibleForTesting
  void clear() {
    _lastByChat.clear();
  }

  void _remember(String convId, ChatBackground background) {
    _lastByChat.remove(convId);
    _lastByChat[convId] = background;
    while (_lastByChat.length > _maxChats) {
      _lastByChat.remove(_lastByChat.keys.first);
    }
  }
}
