import 'package:flutter/material.dart';

import '../services/chat_background_cache.dart';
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

/// 构建推入 ChatScreen 的路由。
///
/// AR 开着且这段聊天首帧会铺背景时，路由必须 `opaque: true` 且转场不改
/// 透明度：第一帧进来就已经画着图书馆 / 上次背景，浅色 HomeScreen 不能
/// 从下面透出来。这里用零时长、只返回 child 的转场（瞬间切换），退场时
/// 聊天页也一直不透明到路由消失。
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
  return PageRouteBuilder<T>(
    opaque: true,
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
    pageBuilder: (context, animation, secondaryAnimation) => builder(context),
    transitionsBuilder: (_, _, _, child) => child,
  );
}
