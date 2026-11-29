import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/advanced_rendering.dart';

/// 单条消息的 HTML 气泡（v0.50.0）。
///
/// 只有「高级前端渲染」打开、且消息看起来确实带 HTML 标签时才会被创建；
/// JS 模式只看气泡 JS 开关，绝不因为 HTML 里出现 `<script>` 就自动打开。
class HtmlMessageView extends StatefulWidget {
  const HtmlMessageView({
    super.key,
    required this.html,
    required this.themeCss,
    required this.enableJs,
    required this.textStyle,
    required this.backgroundColor,
    required this.textColor,
  });

  final String html;
  final String themeCss;
  final bool enableJs;
  final TextStyle textStyle;
  final Color backgroundColor;
  final Color textColor;

  @override
  State<HtmlMessageView> createState() => _HtmlMessageViewState();
}

class _HtmlMessageViewState extends State<HtmlMessageView> {
  late WebViewController _controller;
  double? _measuredHeight;

  @override
  void initState() {
    super.initState();
    _createController();
  }

  @override
  void didUpdateWidget(covariant HtmlMessageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.html != widget.html ||
        oldWidget.themeCss != widget.themeCss ||
        oldWidget.enableJs != widget.enableJs ||
        oldWidget.backgroundColor != widget.backgroundColor ||
        oldWidget.textColor != widget.textColor ||
        oldWidget.textStyle != widget.textStyle) {
      _measuredHeight = null;
      _controller.loadHtmlString(_buildDocument());
    }
  }

  String _buildDocument() => AdvancedRendering.buildMessageDocument(
        messageHtml: widget.html,
        textColor: AdvancedRendering.cssColor(widget.textColor.toARGB32()),
        backgroundColor:
            AdvancedRendering.cssColor(widget.backgroundColor.toARGB32()),
        fontSize: widget.textStyle.fontSize ?? 15,
        themeCss: widget.themeCss,
        allowScripts: widget.enableJs,
      );

  void _createController() {
    _controller = WebViewController()
      ..setJavaScriptMode(
        widget.enableJs ? JavaScriptMode.unrestricted : JavaScriptMode.disabled,
      )
      ..setBackgroundColor(widget.backgroundColor)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: _guardNavigation,
        onPageFinished: (_) => _measureHeight(),
      ))
      ..loadHtmlString(_buildDocument());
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

  Future<void> _measureHeight() async {
    if (!mounted || !widget.enableJs) return;
    try {
      final raw = await _controller.runJavaScriptReturningResult(
        'Math.max(document.body.scrollHeight,'
        'document.documentElement.scrollHeight)',
      );
      final text = '$raw'.replaceAll('"', '').trim();
      final value = raw is num ? raw.toDouble() : double.tryParse(text);
      if (value == null || value <= 0) return;
      final clamped = value.clamp(24.0, 420.0).toDouble();
      if (!mounted) return;
      if (_measuredHeight == null || (_measuredHeight! - clamped).abs() > 3) {
        setState(() => _measuredHeight = clamped);
      }
    } catch (_) {
      // 测量失败就退回内容长度估算，不挡住气泡显示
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
        final height = _measuredHeight ??
            AdvancedRendering.estimateHeight(
              widget.html,
              width: width,
              fontSize: fontSize,
            );
        return ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: width,
            height: height,
            child: WebViewWidget(controller: _controller),
          ),
        );
      },
    );
  }
}
