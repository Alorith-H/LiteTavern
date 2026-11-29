// 消息回收站（v0.48.0）。
//
// 删除一条、删除这条及以后、清空对话、删除整段聊天，都先把消息写进
// `conversations/<会话 id>.trash.json`，再从会话里拿掉。还原时按种类放回：
// - 单条 / 从这里往后：插回原来的位置；
// - 清空：整段换回清空前的内容（当前内容会先再进一次回收站）；
// - 删除的聊天：把会话文件和聊天列表项建回来。
//
// 每个会话最多留 30 批、合计 400 条，超过 30 天的在下次写入时丢掉。
import 'dart:convert';
import 'dart:io';

import '../models/chat_message.dart';
import 'hit_stats.dart';
import 'storage.dart';
import 'summarize.dart';

/// 这一批是怎么被删掉的。
enum TrashKind { single, range, clear, chat }

/// 回收站里的一批消息。
class TrashBatch {
  const TrashBatch({
    required this.id,
    required this.convId,
    required this.ownerId,
    required this.chatName,
    required this.deletedAt,
    required this.kind,
    required this.insertAt,
    required this.messages,
    this.summary,
    this.hitStats,
    this.parentId,
    this.forkIndex,
  });

  final String id;
  final String convId;
  final String ownerId;
  final String chatName;
  final int deletedAt;
  final TrashKind kind;

  /// 单条 / 区间删除时，原来的起始下标。
  final int insertAt;
  final List<ChatMessage> messages;
  final ChatSummary? summary;
  final HitStats? hitStats;
  final String? parentId;
  final int? forkIndex;

  String get kindLabel => switch (kind) {
        TrashKind.single => '删除了 1 条',
        TrashKind.range => '删除了 ${messages.length} 条',
        TrashKind.clear => '清空前的 ${messages.length} 条',
        TrashKind.chat => '删除的聊天',
      };

  /// 列表里给用户看的第一句正文。
  String get preview {
    for (final message in messages) {
      final text = message.content.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isEmpty) continue;
      if (text.length <= 42) return text;
      return '${text.substring(0, 42)}…';
    }
    return messages.isEmpty ? '（没有消息）' : '（空消息）';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'convId': convId,
        'ownerId': ownerId,
        'chatName': chatName,
        'deletedAt': deletedAt,
        'kind': kind.name,
        'insertAt': insertAt,
        'messages': [for (final m in messages) m.toJson()],
        if (summary != null) 'summary': summary!.toJson(),
        if (hitStats != null && !hitStats!.isEmpty) 'hitStats': hitStats!.toJson(),
        if (parentId != null) 'parentId': parentId,
        if (forkIndex != null) 'forkIndex': forkIndex,
      };

  static TrashBatch? tryParse(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString();
    final convId = (json['convId'] ?? '').toString();
    if (id.isEmpty || convId.isEmpty) return null;
    final rawMessages = json['messages'];
    final messages = <ChatMessage>[];
    if (rawMessages is List) {
      for (final item in rawMessages) {
        if (item is Map) {
          messages.add(ChatMessage.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final summaryRaw = json['summary'];
    final statsRaw = json['hitStats'];
    final parent = (json['parentId'] as String?)?.trim();
    return TrashBatch(
      id: id,
      convId: convId,
      ownerId: (json['ownerId'] ?? '').toString(),
      chatName: (json['chatName'] ?? '').toString(),
      deletedAt: (json['deletedAt'] as num?)?.toInt() ?? 0,
      kind: _kindOf(json['kind'] as String?),
      insertAt: (json['insertAt'] as num?)?.toInt() ?? 0,
      messages: messages,
      summary: summaryRaw is Map<String, dynamic>
          ? ChatSummary.fromJson(summaryRaw)
          : null,
      hitStats: statsRaw is Map<String, dynamic>
          ? HitStats.fromJson(statsRaw)
          : null,
      parentId: (parent == null || parent.isEmpty) ? null : parent,
      forkIndex: (json['forkIndex'] as num?)?.toInt(),
    );
  }
}

TrashKind _kindOf(String? raw) => switch (raw) {
      'range' => TrashKind.range,
      'clear' => TrashKind.clear,
      'chat' => TrashKind.chat,
      _ => TrashKind.single,
    };

/// 把 [incoming] 插进 [current] 的 [index]（超出范围就钳到两端）。
List<ChatMessage> insertMessages(
  List<ChatMessage> current,
  int index,
  List<ChatMessage> incoming,
) {
  if (incoming.isEmpty) return List<ChatMessage>.of(current);
  final at = index < 0
      ? 0
      : (index > current.length ? current.length : index);
  return <ChatMessage>[
    ...current.take(at),
    ...incoming,
    ...current.skip(at),
  ];
}

/// 回收站读写。文件坏了当空，不抛给界面。
class MessageTrash {
  MessageTrash._();

  static const int maxBatches = 30;
  static const int maxMessages = 400;
  static const Duration maxAge = Duration(days: 30);

  static File fileFor(Directory docs, String convId) => File(
        '${docs.path}${Platform.pathSeparator}conversations'
        '${Platform.pathSeparator}$convId.trash.json',
      );

  static Future<TrashBatch?> add({
    required String convId,
    required String ownerId,
    required String chatName,
    required TrashKind kind,
    required int insertAt,
    required List<ChatMessage> messages,
    ChatSummary? summary,
    HitStats? hitStats,
    String? parentId,
    int? forkIndex,
    DateTime? now,
    Directory? docs,
    String? id,
  }) async {
    if (!_safeId(convId)) return null;
    final keepSummary = summary != null && !summary.isEmpty ? summary : null;
    final keepStats = hitStats != null && !hitStats.isEmpty ? hitStats : null;
    if (messages.isEmpty &&
        keepSummary == null &&
        keepStats == null &&
        kind != TrashKind.chat) {
      return null;
    }
    final root = docs ?? Storage.docsDir;
    final at = now ?? DateTime.now();
    final batch = TrashBatch(
      id: (id == null || id.isEmpty)
          ? at.microsecondsSinceEpoch.toRadixString(36)
          : id,
      convId: convId,
      ownerId: ownerId,
      chatName: chatName.trim().isEmpty ? '未命名聊天' : chatName.trim(),
      deletedAt: at.millisecondsSinceEpoch,
      kind: kind,
      insertAt: insertAt < 0 ? 0 : insertAt,
      messages: List<ChatMessage>.of(messages),
      summary: keepSummary,
      hitStats: keepStats,
      parentId: parentId,
      forkIndex: forkIndex,
    );
    final existing = await load(convId, docs: root, now: at);
    final next = [batch, ...existing];
    await _write(root, convId, _prune(next, at));
    return batch;
  }

  static Future<List<TrashBatch>> load(
    String convId, {
    Directory? docs,
    DateTime? now,
  }) async {
    if (!_safeId(convId)) return const [];
    final root = docs ?? Storage.docsDir;
    final file = fileFor(root, convId);
    if (!await file.exists()) return const [];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return const [];
      final raw = decoded['batches'];
      if (raw is! List) return const [];
      final out = <TrashBatch>[];
      for (final item in raw) {
        if (item is Map) {
          final batch = TrashBatch.tryParse(Map<String, dynamic>.from(item));
          if (batch != null && batch.convId == convId) out.add(batch);
        }
      }
      return _fresh(out, now ?? DateTime.now());
    } catch (_) {
      return const [];
    }
  }

  /// 某个角色 / 群下被整段删掉的聊天（或全部批次）。
  static Future<List<TrashBatch>> loadForOwner(
    String ownerId, {
    Directory? docs,
    TrashKind? kind,
    DateTime? now,
  }) async {
    if (ownerId.isEmpty) return const [];
    final root = docs ?? Storage.docsDir;
    final dir = Directory(
      '${root.path}${Platform.pathSeparator}conversations',
    );
    if (!await dir.exists()) return const [];
    final out = <TrashBatch>[];
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!name.endsWith('.trash.json')) continue;
      final convId = name.substring(0, name.length - '.trash.json'.length);
      final batches = await load(convId, docs: root, now: now);
      for (final batch in batches) {
        if (batch.ownerId != ownerId) continue;
        if (kind != null && batch.kind != kind) continue;
        out.add(batch);
      }
    }
    out.sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
    return out;
  }

  static Future<void> remove(
    String convId,
    String batchId, {
    Directory? docs,
  }) async {
    if (!_safeId(convId) || batchId.isEmpty) return;
    final root = docs ?? Storage.docsDir;
    final left = (await load(convId, docs: root))
        .where((b) => b.id != batchId)
        .toList();
    await _write(root, convId, left);
  }

  static Future<void> _write(
    Directory docs,
    String convId,
    List<TrashBatch> batches,
  ) async {
    final file = fileFor(docs, convId);
    if (batches.isEmpty) {
      if (await file.exists()) await file.delete();
      return;
    }
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'version': 1,
        'batches': [for (final b in batches) b.toJson()],
      }),
      flush: true,
    );
  }

  static List<TrashBatch> _fresh(List<TrashBatch> batches, DateTime now) {
    final cutoff = now.subtract(maxAge).millisecondsSinceEpoch;
    return batches.where((b) => b.deletedAt >= cutoff).toList();
  }

  static List<TrashBatch> _prune(List<TrashBatch> batches, DateTime now) {
    final fresh = _fresh(batches, now);
    final kept = <TrashBatch>[];
    var messages = 0;
    for (final batch in fresh) {
      if (kept.length >= maxBatches) break;
      if (kept.isNotEmpty && messages + batch.messages.length > maxMessages) {
        continue;
      }
      kept.add(batch);
      messages += batch.messages.length;
    }
    return kept;
  }

  /// 会话 id 会进文件名，拒绝路径分隔和 `..`。
  static bool _safeId(String convId) {
    if (convId.isEmpty) return false;
    if (convId.contains('/') || convId.contains('\\') || convId.contains('..')) {
      return false;
    }
    return true;
  }
}
