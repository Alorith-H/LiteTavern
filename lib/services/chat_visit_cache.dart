import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/chat_message.dart';
import 'storage.dart';

/// 上次离开聊天时的列表滚动位置，用来让再次进入时第一帧就落在同一处。
@immutable
class ChatVisitLayout {
  const ChatVisitLayout({required this.maxScrollExtent, required this.pixels});

  /// 上次布局完成时的最大滚动范围。
  final double maxScrollExtent;

  /// 上次离开时的滚动位置。
  final double pixels;

  Map<String, dynamic> toJson() => {
    'maxScrollExtent': maxScrollExtent,
    'pixels': pixels,
  };

  static ChatVisitLayout? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final max = (raw['maxScrollExtent'] as num?)?.toDouble();
    final pixels = (raw['pixels'] as num?)?.toDouble();
    if (max == null || pixels == null) return null;
    if (!max.isFinite || !pixels.isFinite) return null;
    return ChatVisitLayout(
      maxScrollExtent: max < 0 ? 0 : max,
      pixels: pixels < 0 ? 0 : pixels,
    );
  }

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

/// 上次进入某段聊天时已经画出来的消息快照和滚动布局。
///
/// 内存里最多保留 [maxChats] 段聊天，按最近使用淘汰最早的条目；同时把
/// 快照（每段只留最后 [maxMessagesPerChat] 条）和布局落到
/// `Storage.docsDir/chat_visit_cache.json`，进程被杀后重开也能在第一帧
/// 先画出上次的底部，不必等文件读取。
///
/// 写盘是防抖的：`remember` / `rememberLayout` 只更新内存并排一次 300ms
/// 后的写入，测试或退出前可用 [persistNow] 立即落盘。所有磁盘 I/O 失败
/// 都只记录日志，绝不把异常抛回 UI。
class ChatVisitCache {
  ChatVisitCache._();

  static final ChatVisitCache instance = ChatVisitCache._();

  static const int maxChats = 48;

  /// 每段聊天最多落盘的消息数，与聊天页一次渲染的 [_pageSize] 一致。
  static const int maxMessagesPerChat = 200;

  /// 快照文件名（位于 [Storage.docsDir] 下）。
  static const String fileName = 'chat_visit_cache.json';

  static const Duration _persistDebounce = Duration(milliseconds: 300);

  final Map<String, _ChatVisitEntry> _lastByChat = <String, _ChatVisitEntry>{};

  Timer? _persistTimer;

  /// 串行化所有磁盘 I/O：clear 的删除不会被稍后 persistNow 的写入反超，
  /// 也不会出现两次写文件交叉。
  Future<void> _io = Future<void>.value();

  File get _file => File('${Storage.docsDir.path}/$fileName');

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
    if (messages.isEmpty) {
      _schedulePersist();
      return;
    }
    final capped = messages.length > maxMessagesPerChat
        ? messages.sublist(messages.length - maxMessagesPerChat)
        : messages;
    _lastByChat[key] = _ChatVisitEntry(
      List<ChatMessage>.unmodifiable(capped),
      layout ?? previousLayout,
    );
    while (_lastByChat.length > maxChats) {
      _lastByChat.remove(_lastByChat.keys.first);
    }
    _schedulePersist();
  }

  /// 只更新滚动布局（离开页面时调用）；没有消息条目的聊天直接忽略。
  void rememberLayout(String convId, ChatVisitLayout layout) {
    final key = convId.trim();
    if (key.isEmpty) return;
    final entry = _lastByChat[key];
    if (entry == null) return;
    _lastByChat[key] = _ChatVisitEntry(entry.messages, layout);
    _schedulePersist();
  }

  /// 从磁盘读回快照（启动时在 `Storage.init()` 之后调用）。
  ///
  /// 文件不存在 / 解析失败时保持空缓存，不抛异常。内存里原有的条目会被
  /// 磁盘内容整体替换，保证“冷启动”语义与测试里的重开一致。
  Future<void> hydrate() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    await _io;
    _lastByChat.clear();
    if (!Storage.isReady) return;
    try {
      final file = _file;
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      final chats = decoded is Map<String, dynamic>
          ? decoded['chats']
          : decoded;
      if (chats is! List) return;
      for (final raw in chats) {
        if (raw is! Map<String, dynamic>) continue;
        final id = raw['id'];
        if (id is! String || id.trim().isEmpty) continue;
        final key = id.trim();
        final rawMessages = raw['messages'];
        if (rawMessages is! List) continue;
        final messages = <ChatMessage>[];
        for (final messageRaw in rawMessages) {
          if (messageRaw is! Map<String, dynamic>) continue;
          try {
            messages.add(ChatMessage.fromJson(messageRaw));
          } catch (_) {
            // 单条损坏 → 跳过，不影响同文件的其它消息。
          }
        }
        if (messages.isEmpty) continue;
        final capped = messages.length > maxMessagesPerChat
            ? messages.sublist(messages.length - maxMessagesPerChat)
            : messages;
        // 重复 key 以文件中靠后的条目为准，并刷新 LRU 顺序。
        _lastByChat.remove(key);
        _lastByChat[key] = _ChatVisitEntry(
          List<ChatMessage>.unmodifiable(capped),
          ChatVisitLayout.fromJson(raw['layout']),
        );
        while (_lastByChat.length > maxChats) {
          _lastByChat.remove(_lastByChat.keys.first);
        }
      }
    } catch (e) {
      // 文件损坏 / 权限问题：当作没有缓存，绝不影响启动。
      _lastByChat.clear();
      debugPrint('ChatVisitCache hydrate skipped: $e');
    }
  }

  /// 兼容别名：测试里常用 loadFromDisk 表达“模拟冷启动读盘”。
  Future<void> loadFromDisk() => hydrate();

  /// 立即把当前内存快照写到磁盘（测试用；生产走 300ms 防抖）。
  Future<void> persistNow() {
    _persistTimer?.cancel();
    _persistTimer = null;
    return _enqueueIo(_writeToDisk);
  }

  void _schedulePersist() {
    if (!Storage.isReady) return;
    _persistTimer?.cancel();
    _persistTimer = Timer(_persistDebounce, () {
      _persistTimer = null;
      unawaited(_enqueueIo(_writeToDisk));
    });
  }

  Future<void> _enqueueIo(Future<void> Function() action) {
    final next = _io.then((_) async {
      try {
        await action();
      } catch (e) {
        // 落盘失败只影响下次是否能直接画快照，不允许冒泡到 UI。
        debugPrint('ChatVisitCache persist skipped: $e');
      }
    });
    _io = next;
    return next;
  }

  Future<void> _writeToDisk() async {
    if (!Storage.isReady) return;
    final payload = jsonEncode(<String, dynamic>{
      'version': 1,
      'chats': [
        for (final entry in _lastByChat.entries)
          <String, dynamic>{
            'id': entry.key,
            'messages': [
              for (final message in entry.value.messages) message.toJson(),
            ],
            'layout': entry.value.layout?.toJson(),
          },
      ],
    });
    final file = _file;
    final parent = file.parent;
    if (!await parent.exists()) await parent.create(recursive: true);
    // 先写临时文件再替换，避免进程在写一半时被杀留下半个 JSON。
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(payload, flush: true);
    if (await file.exists()) await file.delete();
    await tmp.rename(file.path);
  }

  Future<void> _deleteFromDisk() async {
    if (!Storage.isReady) return;
    try {
      final file = _file;
      if (await file.exists()) await file.delete();
      final tmp = File('${file.path}.tmp');
      if (await tmp.exists()) await tmp.delete();
    } catch (e) {
      debugPrint('ChatVisitCache clear skipped: $e');
    }
  }

  @visibleForTesting
  int get length => _lastByChat.length;

  /// 只清内存，保留磁盘缓存（模拟“进程被杀但文件还在”，测试用）。
  @visibleForTesting
  void clearMemory() {
    _persistTimer?.cancel();
    _persistTimer = null;
    _lastByChat.clear();
  }

  /// 清空内存，并在 Storage 就绪时删除磁盘缓存文件。
  @visibleForTesting
  void clear() {
    clearMemory();
    unawaited(_enqueueIo(_deleteFromDisk));
  }
}
