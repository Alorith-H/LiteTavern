import 'package:flutter/foundation.dart';

import '../models/chat_message.dart';

/// 上次离开聊天时的列表滚动位置，用来让再次进入时第一帧就落在同一处。
@immutable
class ChatVisitLayout {
  const ChatVisitLayout({
    required this.maxScrollExtent,
    required this.pixels,
  });

  /// 上次布局完成时的最大滚动范围。
  final double maxScrollExtent;

  /// 上次离开时的滚动位置。
  final double pixels;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatVisitLayout &&
          other.maxScrollExtent == maxScrollExtent &&
          other.pixels == pixels;

  @override
  int get hashCode => Object.hash(maxScrollExtent, pixels);

  @override
  String toString() =>
      'ChatVisitLayout(maxScrollExtent: $maxScrollExtent, pixels: $pixels)';
}

class _ChatVisitEntry {
  const _ChatVisitEntry(this.messages, this.layout);

  final List<ChatMessage> messages;
  final ChatVisitLayout? layout;
}

/// 上次进入某段聊天时已经画出来的消息快照（只在内存里）。
///
/// 只用来让重进聊天时第一帧先有内容，不做磁盘持久化；`_load` 完成后
/// 聊天页仍以文件内容为准整体替换。最多保留 [maxChats] 段聊天，按最近
/// 使用淘汰最早的条目。每条消息快照同时记住上次的滚动布局，再次进入
/// 时第一帧就能落在底部或用户上次停下的位置。
class ChatVisitCache {
  ChatVisitCache._();

  static final ChatVisitCache instance = ChatVisitCache._();

  static const int maxChats = 48;

  final Map<String, _ChatVisitEntry> _lastByChat =
      <String, _ChatVisitEntry>{};

  /// 读出快照并刷新 LRU 顺序；返回副本，调用方随便改不会污染缓存。
  List<ChatMessage>? read(String convId) {
    final key = convId.trim();
    if (key.isEmpty) return null;
    final entry = _lastByChat.remove(key);
    if (entry == null) return null;
    _lastByChat[key] = entry;
    return List<ChatMessage>.of(entry.messages);
  }

  /// 读出上次的滚动布局；没有消息快照时就是 null。
  ///
  /// 不做单独的 LRU 刷新：调用方总是先 [read] 再读布局，顺序已经更新。
  ChatVisitLayout? readLayout(String convId) {
    final key = convId.trim();
    if (key.isEmpty) return null;
    return _lastByChat[key]?.layout;
  }

  /// 记住这次成功加载 / 离开页面时的消息列表和可选布局。
  ///
  /// 空列表表示这段聊天已经没有快照：清掉旧条目（消息和布局一起），
  /// 避免清空对话后重进还先闪一遍旧消息。
  ///
  /// [layout] 省略且已有条目时保留上一次的布局，供 `_load` 只更新消息
  /// 内容时继续沿用。
  void remember(
    String convId,
    List<ChatMessage> messages, {
    ChatVisitLayout? layout,
  }) {
    final key = convId.trim();
    if (key.isEmpty) return;
    final previousLayout = _lastByChat.remove(key)?.layout;
    if (messages.isEmpty) return;
    _lastByChat[key] = _ChatVisitEntry(
      List<ChatMessage>.unmodifiable(messages),
      layout ?? previousLayout,
    );
    while (_lastByChat.length > maxChats) {
      _lastByChat.remove(_lastByChat.keys.first);
    }
  }

  /// 只更新滚动布局（离开页面时调用）；没有消息条目的聊天直接忽略。
  void rememberLayout(String convId, ChatVisitLayout layout) {
    final key = convId.trim();
    if (key.isEmpty) return;
    final entry = _lastByChat[key];
    if (entry == null) return;
    _lastByChat[key] = _ChatVisitEntry(entry.messages, layout);
  }

  @visibleForTesting
  int get length => _lastByChat.length;

  @visibleForTesting
  void clear() => _lastByChat.clear();
}
