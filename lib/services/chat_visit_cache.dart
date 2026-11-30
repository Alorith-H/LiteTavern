import 'package:flutter/foundation.dart';

import '../models/chat_message.dart';

/// 上次进入某段聊天时已经画出来的消息快照（只在内存里）。
///
/// 只用来让重进聊天时第一帧先有内容，不做磁盘持久化；`_load` 完成后
/// 聊天页仍以文件内容为准整体替换。最多保留 [maxChats] 段聊天，按最近
/// 使用淘汰最早的条目。
class ChatVisitCache {
  ChatVisitCache._();

  static final ChatVisitCache instance = ChatVisitCache._();

  static const int maxChats = 48;

  final Map<String, List<ChatMessage>> _lastByChat =
      <String, List<ChatMessage>>{};

  /// 读出快照并刷新 LRU 顺序；返回副本，调用方随便改不会污染缓存。
  List<ChatMessage>? read(String convId) {
    final key = convId.trim();
    if (key.isEmpty) return null;
    final messages = _lastByChat.remove(key);
    if (messages == null) return null;
    _lastByChat[key] = messages;
    return List<ChatMessage>.of(messages);
  }

  /// 记住这次成功加载 / 离开页面时的消息列表。
  ///
  /// 空列表表示这段聊天已经没有快照：清掉旧条目，避免清空对话后重进
  /// 还先闪一遍旧消息。
  void remember(String convId, List<ChatMessage> messages) {
    final key = convId.trim();
    if (key.isEmpty) return;
    _lastByChat.remove(key);
    if (messages.isEmpty) return;
    _lastByChat[key] = List<ChatMessage>.unmodifiable(messages);
    while (_lastByChat.length > maxChats) {
      _lastByChat.remove(_lastByChat.keys.first);
    }
  }

  @visibleForTesting
  int get length => _lastByChat.length;

  @visibleForTesting
  void clear() => _lastByChat.clear();
}
