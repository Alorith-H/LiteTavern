import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/advanced_rendering.dart';
import '../services/custom_themes.dart';
import '../services/html_plugins.dart';

/// 聊天气泡 / 插件片段的隔离 WebView（v0.50.0）。
///
/// 每个实例一个 controller、一个文档；不共享 cookie / JS 状态，
/// 也不暴露任何 JavaScriptChannel。
class HtmlPluginView extends StatefulWidget {
  const HtmlPluginView({
    super.key,
    required this.document,
    required this.enableJs,
    this.height,
    this.fill = false,
    this.ignorePointer = false,
  });

  final String document;
  final bool enableJs;
  final double? height;
  final bool fill;
  final bool ignorePointer;

  @override
  State<HtmlPluginView> createState() => _HtmlPluginViewState();
}

class _HtmlPluginViewState extends State<HtmlPluginView> {
  late final WebViewController _controller = _create();

  WebViewController _create() {
    final controller = WebViewController()
      ..setJavaScriptMode(
        widget.enableJs ? JavaScriptMode.unrestricted : JavaScriptMode.disabled,
      )
      ..setBackgroundColor(Colors.transparent)
      ..setNavigationDelegate(
        NavigationDelegate(onNavigationRequest: _guardNavigation),
      );
    controller.loadHtmlString(widget.document);
    return controller;
  }

  NavigationDecision _guardNavigation(NavigationRequest request) {
    final url = request.url.trim();
    if (url.isEmpty ||
        url.startsWith('about:blank') ||
        url.startsWith('data:text/html')) {
      return NavigationDecision.navigate;
    }
    return NavigationDecision.prevent;
  }

  @override
  void didUpdateWidget(covariant HtmlPluginView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 聊天背景文档只由 CSS / URI 决定（不含视口像素高度），所以这里的
    // 字符串比较就是「有意义的内容有没有变」；布局 / 流式刷新不会重载。
    if (oldWidget.document != widget.document ||
        oldWidget.enableJs != widget.enableJs) {
      _controller.setJavaScriptMode(
        widget.enableJs ? JavaScriptMode.unrestricted : JavaScriptMode.disabled,
      );
      _controller.loadHtmlString(widget.document);
    }
  }

  @override
  Widget build(BuildContext context) {
    // fill 必须把平台 WebView 拉满父约束。Android WebView 默认会
    // 按文档内容收高度，聊天背景就会只铺到半屏。
    Widget view = widget.fill
        ? SizedBox.expand(child: WebViewWidget(controller: _controller))
        : SizedBox(
            height: widget.height,
            width: double.infinity,
            child: WebViewWidget(controller: _controller),
          );
    if (widget.ignorePointer) view = IgnorePointer(child: view);
    return view;
  }
}

/// 页面级 `/chat` 插件挂载 + 主题 JS 隔离帧（v0.50.0）。
///
/// - 状态栏 / 浮动面板按挂载面贴在消息区上，尺寸默认紧凑；
///   只有片段自己声明 `position: fixed; inset: 0`（或 manifest 的
///   `fullscreen: true`）时才铺满整页。
/// - 主题 JS 只放在右下角 1×1 的透明帧里，并套 [IgnorePointer]，
///   不会吃掉聊天手势；原生输入框 / 顶栏也不受主题影响。
class ChatHtmlOverlay extends StatelessWidget {
  const ChatHtmlOverlay({
    super.key,
    required this.fragments,
    required this.theme,
    required this.themeJsEnabled,
    required this.textColor,
    required this.backgroundColor,
    this.bottomInset = 0,
  });

  final List<LoadedHtmlFragment> fragments;
  final CustomTheme? theme;
  final bool themeJsEnabled;
  final Color textColor;
  final Color backgroundColor;

  /// 输入栏 + 键盘占用的高度；`/chat/body/end` 从这里往上排。
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    final activeTheme = theme;
    if (activeTheme != null && activeTheme.hasJs && themeJsEnabled) {
      final document = AdvancedRendering.buildThemeDocument(
        themeCss: activeTheme.customCss,
        themeJs: activeTheme.customJs,
        textColor: AdvancedRendering.cssColor(textColor.toARGB32()),
        backgroundColor: 'transparent',
      );
      children.add(
        Positioned(
          left: 0,
          top: 0,
          width: 1,
          height: 1,
          child: IgnorePointer(
            child: Opacity(
              opacity: 0.01,
              child: HtmlPluginView(
                document: document,
                enableJs: true,
                height: 1,
              ),
            ),
          ),
        ),
      );
    }

    var headCursor = 0.0;
    var bodyTopCursor = 0.0;
    var bottomCursor = bottomInset;
    for (final fragment in fragments) {
      final surface = fragment.mount.surface;
      final height = fragment.height;
      if (fragment.fullscreen) {
        children.add(
          Positioned.fill(
            child: HtmlPluginView(
              document: fragment.document,
              enableJs: true,
              fill: true,
            ),
          ),
        );
        continue;
      }
      switch (surface) {
        case '/chat/head/start':
        case '/chat/head/end':
          children.add(
            Positioned(
              left: 0,
              right: 0,
              top: headCursor,
              height: height,
              child: HtmlPluginView(
                document: fragment.document,
                enableJs: true,
                height: height,
              ),
            ),
          );
          headCursor += height;
        case '/chat/body/start':
          final top = headCursor > bodyTopCursor ? headCursor : bodyTopCursor;
          children.add(
            Positioned(
              left: 0,
              right: 0,
              top: top,
              height: height,
              child: HtmlPluginView(
                document: fragment.document,
                enableJs: true,
                height: height,
              ),
            ),
          );
          bodyTopCursor = top + height;
        case '/chat/body/end':
          children.add(
            Positioned(
              left: 0,
              right: 0,
              bottom: bottomCursor,
              height: height,
              child: HtmlPluginView(
                document: fragment.document,
                enableJs: true,
                height: height,
              ),
            ),
          );
          bottomCursor += height;
        case '/chat':
          children.add(
            Positioned(
              left: 0,
              right: 0,
              bottom: bottomCursor,
              height: height,
              child: HtmlPluginView(
                document: fragment.document,
                enableJs: true,
                height: height,
              ),
            ),
          );
          bottomCursor += height;
        default:
          break;
      }
    }

    if (children.isEmpty) return const SizedBox.shrink();
    return Stack(children: children);
  }
}
