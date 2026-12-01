import 'package:flutter/material.dart';

import '../services/html_bubble_renderer.dart';

/// 列表里的 HTML 气泡：有渲染图就显示图片，没有就显示 Flutter 占位外观。
///
/// 这个 widget 永远不会创建 WebViewWidget。Android 真机上真正渲染发生在
/// 原生隐藏 WebView 里（MethodChannel `litetavern/html_bubble_capture`）；
/// 非 Android / 测试环境由聊天页 Stack 的 [HtmlBubbleRenderHost] 托管。
/// 图片到达后通过 [HtmlBubbleRenderer] 通知替换。
class HtmlBubbleImage extends StatefulWidget {
  const HtmlBubbleImage({
    super.key,
    required this.renderer,
    required this.request,
    required this.width,
    required this.estimatedHeight,
    required this.fallback,
    this.onTap,
    this.enabled = true,
    this.useCachedImage = true,
  });

  final HtmlBubbleRenderer renderer;
  final HtmlBubbleRequest request;
  final double width;
  final double estimatedHeight;
  final Widget fallback;
  final VoidCallback? onTap;

  /// false 时只显示占位 / 已有图片，不再排队渲染（气泡 JS 或截屏不支持时）。
  final bool enabled;

  /// 气泡 JS 打开时忽略旧图片，非选中的 HTML 消息只显示 Flutter 占位。
  final bool useCachedImage;

  @override
  State<HtmlBubbleImage> createState() => _HtmlBubbleImageState();
}

class _HtmlBubbleImageState extends State<HtmlBubbleImage> {
  /// 只订阅自己 key 的落定通知；别的气泡出图不会重建这一行。
  late Listenable _keyListenable;

  @override
  void initState() {
    super.initState();
    _bindKeyListenable();
    _enqueueIfNeeded();
  }

  @override
  void didUpdateWidget(covariant HtmlBubbleImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.renderer != widget.renderer ||
        oldWidget.request.key != widget.request.key) {
      _bindKeyListenable();
    }
    if (oldWidget.request.key != widget.request.key ||
        oldWidget.enabled != widget.enabled) {
      _enqueueIfNeeded();
    }
  }

  void _bindKeyListenable() {
    _keyListenable = widget.renderer.listenKey(widget.request.key);
  }

  void _enqueueIfNeeded() {
    if (!widget.enabled) return;
    widget.renderer.enqueue(widget.request);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _keyListenable,
      builder: (context, _) {
        final entry = widget.useCachedImage
            ? widget.renderer.cache.get(widget.request.key)
            : null;
        if (entry != null) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: SizedBox(
              width: widget.width,
              height: entry.height,
              child: RawImage(
                image: entry.image,
                width: widget.width,
                height: entry.height,
                fit: BoxFit.fill,
                filterQuality: FilterQuality.medium,
              ),
            ),
          );
        }
        // 还没渲染好：显示 Flutter 气泡，至少占住估算 / 上次实测高度。
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: widget.estimatedHeight),
          child: SizedBox(width: widget.width, child: widget.fallback),
        );
      },
    );
  }
}
