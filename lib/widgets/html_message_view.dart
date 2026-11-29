import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/advanced_rendering.dart';

/// 单条消息的 HTML 气泡（v0.50.0）。
///
/// 只要「高级前端渲染」打开、且这条消息被判定走 HTML 就会被创建；
/// 主题绑定后纯文本也会进来，由主题 CSS 决定气泡外观。
///
/// JS 模式始终打开：App 自己的测高脚本要跑。页面脚本是否允许由 CSP 决定，
/// `enableJs` 只控制「用户 / 主题 / 消息脚本」能不能执行。
class HtmlMessageView extends StatefulWidget {
  const HtmlMessageView({
    super.key,
    required this.html,
    required this.themeCss,
    required this.enableJs,
    required this.textStyle,
    required this.backgroundColor,
    required this.textColor,
    this.role = 'assistant',
    this.surfaceColor,
    this.primaryColor,
    this.outlineColor,
    this.userBackgroundColor,
    this.assistantBackgroundColor,
    this.assetDataUris = const <String, String>{},
    this.hasBackground = false,
  });

  final String html;
  final String themeCss;
  final bool enableJs;
  final TextStyle textStyle;

  /// 主题色 / 表面色 / 描边色；用于默认气泡 CSS 变量。
  final Color backgroundColor;
  final Color textColor;
  final Color? surfaceColor;
  final Color? primaryColor;
  final Color? outlineColor;
  final Color? userBackgroundColor;
  final Color? assistantBackgroundColor;

  /// `user` / `assistant`，对应 `.lt-message.lt-user` / `.lt-assistant`。
  final String role;

  /// 主题资源相对路径 → `data:` URI，用来重写 CSS 里的 `url(...)`。
  final Map<String, String> assetDataUris;

  /// 当前主题带聊天背景图时，默认气泡改用半透明变量。
  final bool hasBackground;

  @override
  State<HtmlMessageView> createState() => _HtmlMessageViewState();
}

class _HtmlMessageViewState extends State<HtmlMessageView> {
  late final WebViewController _controller = _createController();
  double? _measuredHeight;

  static const double _maxMeasuredHeight = 4000;

  String _buildDocument() {
    final surface = widget.surfaceColor ?? widget.backgroundColor;
    return AdvancedRendering.buildMessageDocument(
      messageHtml: widget.html,
      role: widget.role,
      textColor: AdvancedRendering.cssColor(widget.textColor.toARGB32()),
      backgroundColor: AdvancedRendering.cssColor(surface.toARGB32()),
      surfaceColor: AdvancedRendering.cssColor(surface.toARGB32()),
      primaryColor: AdvancedRendering.cssColor(
        (widget.primaryColor ?? widget.textColor).toARGB32(),
      ),
      outlineColor: AdvancedRendering.cssColor(
        (widget.outlineColor ?? widget.textColor).toARGB32(),
      ),
      userBackgroundColor: AdvancedRendering.cssColor(
        (widget.userBackgroundColor ?? surface).toARGB32(),
      ),
      assistantBackgroundColor: AdvancedRendering.cssColor(
        (widget.assistantBackgroundColor ?? surface).toARGB32(),
      ),
      fontSize: widget.textStyle.fontSize ?? 15,
      themeCss: widget.themeCss,
      allowScripts: widget.enableJs,
      assetDataUris: widget.assetDataUris,
      hasBackground: widget.hasBackground,
    );
  }

  WebViewController _createController() {
    final controller = WebViewController()
      // 始终打开 JS 模式：CSP 仍是真正的脚本闸门。
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.transparent)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: _guardNavigation,
          onPageFinished: (_) => _measureHeight(),
        ),
      );
    controller.loadHtmlString(_buildDocument());
    return controller;
  }

  @override
  void didUpdateWidget(covariant HtmlMessageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed =
        oldWidget.html != widget.html ||
        oldWidget.themeCss != widget.themeCss ||
        oldWidget.enableJs != widget.enableJs ||
        oldWidget.backgroundColor != widget.backgroundColor ||
        oldWidget.textColor != widget.textColor ||
        oldWidget.surfaceColor != widget.surfaceColor ||
        oldWidget.primaryColor != widget.primaryColor ||
        oldWidget.outlineColor != widget.outlineColor ||
        oldWidget.userBackgroundColor != widget.userBackgroundColor ||
        oldWidget.assistantBackgroundColor != widget.assistantBackgroundColor ||
        oldWidget.role != widget.role ||
        oldWidget.textStyle != widget.textStyle ||
        !mapEquals(oldWidget.assetDataUris, widget.assetDataUris) ||
        oldWidget.hasBackground != widget.hasBackground;
    if (!changed) return;
    _measuredHeight = null;
    _controller.loadHtmlString(_buildDocument());
  }

  /// 只允许当前 loadHtmlString 文档自身；外链、file/content/intent、
  /// javascript: 与新窗口一律拦下。
  NavigationDecision _guardNavigation(NavigationRequest request) {
    final url = request.url.trim();
    if (url.isEmpty ||
        url.startsWith('about:blank') ||
        url.startsWith('data:text/html')) {
      return NavigationDecision.navigate;
    }
    return NavigationDecision.prevent;
  }

  /// 页面加载后用 App 自己的脚本实测高度。
  ///
  /// - 不再依赖「气泡内 JavaScript」开关；
  /// - 不再夹到 420px（小说长段 / blockquote 会被裁）；
  /// - 测量脚本由 CSP 的一次性 nonce 放行，页面里的普通 `<script>` 仍被挡。
  Future<void> _measureHeight({int attempt = 0}) async {
    if (!mounted) return;
    try {
      // 首帧后再量一次，等 WebView 完成 layout / 字体 settle。
      await Future<void>.delayed(
        Duration(milliseconds: attempt == 0 ? 16 : 80),
      );
      if (!mounted) return;
      final script =
          'window.${AdvancedRendering.measureHeightFunction}'
          ' ? window.${AdvancedRendering.measureHeightFunction}()'
          ' : Math.max(document.body.scrollHeight,'
          'document.documentElement.scrollHeight)';
      final raw = await _controller.runJavaScriptReturningResult(script);
      final text = '$raw'.replaceAll('"', '').trim();
      final value = raw is num ? raw.toDouble() : double.tryParse(text);
      if (value == null || value <= 0) {
        if (attempt < 2) await _measureHeight(attempt: attempt + 1);
        return;
      }
      final clamped = value.clamp(24.0, _maxMeasuredHeight).toDouble();
      if (!mounted) return;
      if (_measuredHeight == null || (_measuredHeight! - clamped).abs() > 3) {
        setState(() => _measuredHeight = clamped);
      }
    } catch (_) {
      // 测量失败就退回内容长度估算，不挡住气泡显示
      if (attempt < 2) await _measureHeight(attempt: attempt + 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final fontSize = widget.textStyle.fontSize ?? 15;
    return LayoutBuilder(
      builder: (context, constraints) {
        final fallbackWidth = MediaQuery.sizeOf(context).width * 0.7;
        final width = constraints.maxWidth.isFinite && constraints.maxWidth > 0
            ? constraints.maxWidth
            : fallbackWidth;
        final height =
            _measuredHeight ??
            AdvancedRendering.estimateHeight(
              widget.html,
              width: width,
              fontSize: fontSize,
            );
        // 不再用 ClipRRect：圆角交给主题 CSS，避免裁掉阴影 / 尾巴 / 背景图。
        return SizedBox(
          width: width,
          height: height,
          child: WebViewWidget(controller: _controller),
        );
      },
    );
  }
}
