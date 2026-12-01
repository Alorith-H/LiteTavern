import 'dart:async';

import 'package:flutter/material.dart';

import '../services/chat_background_cache.dart';
import '../services/html_bubble_renderer.dart';
import '../services/storage.dart';

/// 聊天页路由的 convId 规则，必须与 `ChatScreenState._convId` 保持一致：
/// 显式 convId 优先；群聊 = `group_<群id>`；单聊 = 角色 id。
String chatConvIdFor({String? convId, String? charId, String? groupId}) {
  final explicit = convId?.trim();
  if (explicit != null && explicit.isNotEmpty) return explicit;
  if (groupId != null && groupId.isNotEmpty) {
    return Storage.groupConvId(groupId);
  }
  return charId ?? '';
}

/// 进入这段聊天时是否已经确定要铺背景层。
///
/// 只看首帧缓存 [ChatBackgroundCache.initialFor]：默认图书馆、上次的场景
/// 或用户背景都算 active；显式「不用主题」记成 [ChatBackground.none] 则
/// 不算。AR 关着时永远不铺，保持 v0.47 的透明路由行为。
bool chatRouteNeedsOpaqueBackground({
  required String convId,
  bool? advancedRenderingEnabled,
  ChatBackgroundCache? cache,
}) {
  final advanced =
      advancedRenderingEnabled ?? AppSettings.advancedRenderingEnabled;
  if (!advanced) return false;
  return (cache ?? ChatBackgroundCache.instance).initialFor(convId).active;
}

/// 有背景聊天页的推入 / 退出时长，和 Material 标准转场一致。
const Duration kChatOpaqueSlideDuration = Duration(milliseconds: 300);

/// 构建推入 ChatScreen 的路由。
///
/// AR 开着且这段聊天首帧会铺背景时，路由必须 `opaque: true` 且转场不改
/// 透明度：第一帧进来就已经画着图书馆 / 上次背景，浅色 HomeScreen 不能
/// 从下面透出来。转场只滑动 [Offset]（从右侧滑入，退出时滑回右侧），
/// 不做淡入淡出；路由保持不透明到转场结束。
///
/// AR 关着或聊天记住「没有背景」时回退 `MaterialPageRoute`，保留 v0.47
/// 的标准 Material 转场（不透明主题 scaffold，没有图书馆）。
Route<T> buildChatRoute<T>({
  required WidgetBuilder builder,
  required String convId,
  bool? advancedRenderingEnabled,
  ChatBackgroundCache? cache,
}) {
  final opaqueBackground = chatRouteNeedsOpaqueBackground(
    convId: convId,
    advancedRenderingEnabled: advancedRenderingEnabled,
    cache: cache,
  );
  if (!opaqueBackground) {
    return MaterialPageRoute<T>(builder: builder);
  }
  // 300ms 不透明滑入期间先开始首帧背景解码（以及 HTML 气泡磁盘图 hydrate），
  // 不等 ChatScreen.initState 才动手；不能阻塞路由 / 首帧。
  _warmInitialBackground(
    (cache ?? ChatBackgroundCache.instance).initialFor(convId),
  );
  unawaited(HtmlBubbleImageCache.instance.hydrateChat(convId));
  return PageRouteBuilder<T>(
    opaque: true,
    transitionDuration: kChatOpaqueSlideDuration,
    reverseTransitionDuration: kChatOpaqueSlideDuration,
    pageBuilder: (context, animation, secondaryAnimation) => builder(context),
    transitionsBuilder: (_, animation, _, child) {
      final slide = Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero)
          .animate(
            CurvedAnimation(parent: animation, curve: Curves.fastOutSlowIn),
          );
      return SlideTransition(position: slide, child: child);
    },
  );
}

/// 路由滑入时提前解码首帧背景：内置场景走 [ChatBackgroundCache.decodeAsset]，
/// 用户背景已有字节时走 [ChatBackgroundCache.decodeBytes]。
void _warmInitialBackground(ChatBackground background) {
  final asset = (background.bundledAsset ?? '').trim();
  if (asset.isNotEmpty) {
    unawaited(ChatBackgroundCache.instance.decodeAsset(asset));
    return;
  }
  final provider = background.provider;
  final sourceKey = background.sourceKey.trim();
  if (provider is MemoryImage && sourceKey.isNotEmpty) {
    unawaited(
      ChatBackgroundCache.instance.decodeBytes(sourceKey, provider.bytes),
    );
  }
}
