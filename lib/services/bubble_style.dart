import 'package:flutter/material.dart';

import 'advanced_rendering.dart';
import 'chat_layout.dart';
import 'custom_themes.dart';

/// 这条消息在列表里怎么画（v0.50.0 气泡掉帧修复）。
///
/// - [flutter]：普通消息，用 Flutter 原生气泡 + RichMessageText；
/// - [renderedHtml]：真实 HTML，或用户自定义 CSS 改了 `.lt-message`，
///   交给离屏 WebView 渲染成图片（列表里没有 WebViewWidget）。
enum MessageRenderPath { flutter, renderedHtml }

/// 可映射成 Flutter 气泡的内置外观。
enum BubbleVisualKind { native, scene, fresh, novel, highlight, custom }

/// 决定一条消息走 Flutter 还是离屏 HTML 图片。
///
/// 主题绑定不再无条件把纯文本塞进 WebView；只有真实 HTML 和「用户自己写了
/// `.lt-message` 规则、无法可靠映射」的主题才走 [MessageRenderPath.renderedHtml]。
MessageRenderPath decideMessageRenderPath({
  required String text,
  required bool advancedRenderingEnabled,
  required bool isUser,
  required bool streamingLast,
  CustomTheme? theme,
}) {
  if (!advancedRenderingEnabled) return MessageRenderPath.flutter;
  // 流式末条继续用 Flutter 富文本，避免每个 token 触发离屏渲染。
  if (streamingLast && !isUser) return MessageRenderPath.flutter;
  if (AdvancedRendering.looksLikeHtml(text)) {
    return MessageRenderPath.renderedHtml;
  }
  if (theme != null &&
      FlutterBubbleStyle.kindFor(theme) == BubbleVisualKind.custom &&
      AdvancedRendering.themeCssStylesBubbles(theme.customCss)) {
    return MessageRenderPath.renderedHtml;
  }
  return MessageRenderPath.flutter;
}

/// 非 HTML 消息的 Flutter 气泡外观。
///
/// 数值与 `CustomThemeStore.sceneBubbleCss`、三个 CSS 预设以及
/// `AdvancedRendering.buildDefaultBubbleCss()` 对齐：普通消息不再创建
/// WebView，但看起来仍和主题 CSS 画出来的一样。
class FlutterBubbleStyle {
  const FlutterBubbleStyle({
    required this.kind,
    required this.background,
    required this.border,
    required this.borderRadius,
    required this.padding,
    required this.textColor,
    required this.fontWeight,
    required this.height,
    this.letterSpacing,
    this.accentColor,
    this.pageWash,
  });

  final BubbleVisualKind kind;

  /// null = 无填充（小说 / v0.47 小说排版）。
  final Color? background;

  /// null = 无描边。
  final Border? border;

  final BorderRadius borderRadius;
  final EdgeInsets padding;
  final Color textColor;
  final FontWeight fontWeight;
  final double height;
  final double? letterSpacing;

  /// 对话高亮：强调 / 加粗可以用这个颜色。
  final Color? accentColor;

  /// 小说主题的页面暖色蒙层（Flutter ColoredBox，不再用 CSS WebView）。
  final Color? pageWash;

  bool get hasFill => background != null;

  /// 小说主题页面蒙层：`rgba(42, 32, 24, 0.22)`。
  static const Color novelPageWash = Color(0x382A2018);

  /// 解析主题实际对应的内置外观。
  ///
  /// 用户复制内置主题后 CSS 与内置一致时仍按对应外观映射；只有真正自定义
  /// `.lt-message` 规则的才落到 [BubbleVisualKind.custom]（走图片渲染）。
  static BubbleVisualKind kindFor(CustomTheme? theme) {
    if (theme == null) return BubbleVisualKind.native;
    final id = theme.id;
    if (id == 'builtin_fresh') return BubbleVisualKind.fresh;
    if (id == 'builtin_novel') return BubbleVisualKind.novel;
    if (id == 'builtin_highlight') return BubbleVisualKind.highlight;
    if (id.startsWith('builtin_bg_')) return BubbleVisualKind.scene;

    final css = theme.customCss.trim();
    if (css.isEmpty) {
      return _hasThemeImage(theme)
          ? BubbleVisualKind.scene
          : BubbleVisualKind.native;
    }
    if (css == CustomThemeStore.sceneBubbleCss.trim()) {
      return BubbleVisualKind.scene;
    }
    for (final builtin in CustomThemeStore.builtins) {
      if (builtin.id.startsWith('builtin_bg_')) continue;
      if (css == builtin.customCss.trim()) {
        return switch (builtin.id) {
          'builtin_fresh' => BubbleVisualKind.fresh,
          'builtin_novel' => BubbleVisualKind.novel,
          'builtin_highlight' => BubbleVisualKind.highlight,
          _ => BubbleVisualKind.native,
        };
      }
    }
    if (AdvancedRendering.themeCssStylesBubbles(theme.customCss)) {
      return BubbleVisualKind.custom;
    }
    // 只写了背景 / body 规则的用户主题：有背景图按场景气泡，否则原生。
    return _hasThemeImage(theme)
        ? BubbleVisualKind.scene
        : BubbleVisualKind.native;
  }

  static bool _hasThemeImage(CustomTheme? theme) =>
      theme != null &&
      (theme.hasBackground || (theme.bundledAsset ?? '').trim().isNotEmpty);

  /// 按当前主题 / 角色 / 亮度解析 Flutter 气泡。
  ///
  /// [hasBackground] 表示这段聊天有背景图（决定清爽 / 高亮的 wash base）；
  /// [darkBackdrop] 表示聊天背景层是深色（场景图 / 深色主题），用来在浅色
  /// 主题下仍给半透明深色气泡配浅色文字。
  static FlutterBubbleStyle resolve({
    required CustomTheme? theme,
    required bool isUser,
    required ColorScheme scheme,
    required Brightness brightness,
    required bool advancedRenderingEnabled,
    required ChatLayout layout,
    required bool hasBackground,
    required double fontSize,
    bool darkBackdrop = false,
  }) {
    if (!advancedRenderingEnabled || theme == null) {
      return _native(
        isUser: isUser,
        scheme: scheme,
        layout: layout,
        fontSize: fontSize,
      );
    }
    return switch (kindFor(theme)) {
      BubbleVisualKind.native => _native(
        isUser: isUser,
        scheme: scheme,
        layout: layout,
        fontSize: fontSize,
      ),
      BubbleVisualKind.scene => _scene(
        isUser: isUser,
        scheme: scheme,
        brightness: brightness,
        fontSize: fontSize,
        darkBackdrop: darkBackdrop,
      ),
      BubbleVisualKind.fresh => _fresh(
        isUser: isUser,
        scheme: scheme,
        fontSize: fontSize,
        hasBackground: hasBackground,
      ),
      BubbleVisualKind.novel => _novel(
        isUser: isUser,
        scheme: scheme,
        brightness: brightness,
        fontSize: fontSize,
        hasBackground: hasBackground,
      ),
      BubbleVisualKind.highlight => _highlight(
        isUser: isUser,
        scheme: scheme,
        brightness: brightness,
        fontSize: fontSize,
        hasBackground: hasBackground,
      ),
      BubbleVisualKind.custom =>
        _hasThemeImage(theme)
            ? _scene(
                isUser: isUser,
                scheme: scheme,
                brightness: brightness,
                fontSize: fontSize,
                darkBackdrop: darkBackdrop,
              )
            : _native(
                isUser: isUser,
                scheme: scheme,
                layout: layout,
                fontSize: fontSize,
              ),
    };
  }

  static FlutterBubbleStyle _native({
    required bool isUser,
    required ColorScheme scheme,
    required ChatLayout layout,
    required double fontSize,
  }) {
    final isNovelLayout = layout == ChatLayout.novel;
    return FlutterBubbleStyle(
      kind: BubbleVisualKind.native,
      background: isNovelLayout
          ? null
          : (isUser ? scheme.primary.withValues(alpha: 0.10) : scheme.surface),
      border: isNovelLayout
          ? (isUser
                ? Border(
                    left: BorderSide(
                      color: scheme.primary.withValues(alpha: 0.35),
                      width: 3,
                    ),
                  )
                : null)
          : (isUser ? null : Border.all(color: scheme.outline)),
      borderRadius: isNovelLayout
          ? BorderRadius.zero
          : BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(isUser ? 16 : 4),
              bottomRight: Radius.circular(isUser ? 4 : 16),
            ),
      padding: isNovelLayout
          ? EdgeInsets.symmetric(horizontal: isUser ? 12 : 2, vertical: 2)
          : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      textColor: scheme.onSurface,
      fontWeight: FontWeight.w400,
      height: 1.5,
    );
  }

  static FlutterBubbleStyle _scene({
    required bool isUser,
    required ColorScheme scheme,
    required Brightness brightness,
    required double fontSize,
    required bool darkBackdrop,
  }) {
    final textColor = darkBackdrop && brightness == Brightness.light
        ? const Color(0xFFEDEAE4)
        : scheme.onSurface;
    return FlutterBubbleStyle(
      kind: BubbleVisualKind.scene,
      background: isUser
          ? scheme.primary.withValues(alpha: 0.42)
          : const Color(0x9E100E12),
      border: isUser ? null : Border.all(color: const Color(0x24FFFFFF)),
      borderRadius: BorderRadius.only(
        topLeft: const Radius.circular(16),
        topRight: const Radius.circular(16),
        bottomLeft: Radius.circular(isUser ? 16 : 4),
        bottomRight: Radius.circular(isUser ? 4 : 16),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      textColor: textColor,
      fontWeight: FontWeight.w400,
      height: 1.5,
    );
  }

  static FlutterBubbleStyle _fresh({
    required bool isUser,
    required ColorScheme scheme,
    required double fontSize,
    required bool hasBackground,
  }) {
    final userBg = _mix(scheme.primary, 0.40, scheme.surface, hasBackground);
    final assistantBg = _mix(
      scheme.surface,
      0.48,
      scheme.surface,
      hasBackground,
    );
    return FlutterBubbleStyle(
      kind: BubbleVisualKind.fresh,
      background: isUser ? userBg : assistantBg,
      border: isUser ? null : Border.all(color: const Color(0x21FFFFFF)),
      borderRadius: BorderRadius.only(
        topLeft: const Radius.circular(20),
        topRight: const Radius.circular(20),
        bottomLeft: Radius.circular(isUser ? 20 : 6),
        bottomRight: Radius.circular(isUser ? 6 : 20),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      textColor: scheme.onSurface,
      fontWeight: FontWeight.w400,
      height: 1.8,
      letterSpacing: 0.01,
    );
  }

  static FlutterBubbleStyle _novel({
    required bool isUser,
    required ColorScheme scheme,
    required Brightness brightness,
    required double fontSize,
    required bool hasBackground,
  }) {
    final base = hasBackground && brightness == Brightness.light
        ? const Color(0xFFEDEAE4)
        : scheme.onSurface;
    final userColor = Color.alphaBlend(
      scheme.primary.withValues(alpha: 0.42),
      base,
    );
    return FlutterBubbleStyle(
      kind: BubbleVisualKind.novel,
      background: null,
      border: null,
      borderRadius: BorderRadius.zero,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      textColor: isUser ? userColor : base,
      fontWeight: isUser ? FontWeight.w500 : FontWeight.w400,
      height: 1.95,
      letterSpacing: 0.01,
      pageWash: novelPageWash,
    );
  }

  static FlutterBubbleStyle _highlight({
    required bool isUser,
    required ColorScheme scheme,
    required Brightness brightness,
    required double fontSize,
    required bool hasBackground,
  }) {
    final accent = brightness == Brightness.dark
        ? const Color(0xFFD7A6FF)
        : const Color(0xFF7B2FA8);
    final userBg = _mix(accent, 0.38, scheme.surface, hasBackground);
    final assistantBg = _mix(accent, 0.12, scheme.surface, hasBackground);
    return FlutterBubbleStyle(
      kind: BubbleVisualKind.highlight,
      background: isUser ? userBg : assistantBg,
      border: isUser ? null : Border.all(color: accent.withValues(alpha: 0.48)),
      borderRadius: BorderRadius.only(
        topLeft: const Radius.circular(16),
        topRight: const Radius.circular(16),
        bottomLeft: Radius.circular(isUser ? 16 : 4),
        bottomRight: Radius.circular(isUser ? 4 : 16),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      textColor: scheme.onSurface,
      fontWeight: FontWeight.w400,
      height: 1.5,
      accentColor: accent,
    );
  }

  /// CSS `color-mix(in srgb, color X%, wash-base)`。
  ///
  /// wash base 透明时保留颜色 alpha；wash base 不透明时按 srgb 混合成实色。
  static Color _mix(
    Color color,
    double amount,
    Color washBase,
    bool hasBackground,
  ) {
    if (hasBackground) return color.withValues(alpha: amount);
    return Color.alphaBlend(color.withValues(alpha: amount), washBase);
  }
}
