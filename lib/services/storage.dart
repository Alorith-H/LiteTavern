import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_message.dart';
import '../models/chat_group.dart';
import '../models/character_card.dart';
import 'chat_layout.dart';
import '../models/world_info.dart';
import 'hit_stats.dart';
import 'api_presets.dart';
import 'sampling_params.dart';
import 'summarize.dart';

/// 会话文件内容：消息列表 + 可选的早期摘要 + 可选的世界书命中率统计。
class ConversationData {
  final List<ChatMessage> messages;
  final ChatSummary? summary;

  /// 旧会话无此字段 → null（界面不显示命中率，不迁移）。
  final HitStats? hitStats;

  const ConversationData({required this.messages, this.summary, this.hitStats});
}

/// 文件存储：角色 / 对话 / 世界书 / 群聊（纯 JSON，无数据库）。
class Storage {
  static late Directory _docs;

  /// 文档目录是否已经就绪。备份弹层在测试里可能还没初始化存储。
  static bool isReady = false;

  static Future<void> init() async {
    _docs = await getApplicationDocumentsDirectory();
    for (final dir in ['characters', 'conversations', 'worldbooks', 'groups']) {
      await Directory('${_docs.path}/$dir').create(recursive: true);
    }
    isReady = true;
  }

  /// 测试用：跳过 path_provider，直接指定文档根目录。
  @visibleForTesting
  static void initForTest(Directory docs) {
    _docs = docs;
    _convMem.clear();
    isReady = true;
  }

  /// 文档根目录（整库备份用）。
  static Directory get docsDir => _docs;

  static Directory get _charRoot => Directory('${_docs.path}/characters');
  static Directory get _convRoot => Directory('${_docs.path}/conversations');
  static Directory get _wbRoot => Directory('${_docs.path}/worldbooks');
  static Directory get _groupRoot => Directory('${_docs.path}/groups');

  /// id 用时间戳字符串
  static String newId() => DateTime.now().millisecondsSinceEpoch.toString();

  // ------------------------------------------------------------ 角色 --

  static Directory _charDir(String id) => Directory('${_charRoot.path}/$id');

  /// 读取全部角色卡（id 倒序，新的在前）。
  static Future<List<CharacterCard>> loadCharacters() async {
    final result = <CharacterCard>[];
    if (!await _charRoot.exists()) return result;
    await for (final entity in _charRoot.list()) {
      if (entity is! Directory) continue;
      final id = entity.path.split(Platform.pathSeparator).last;
      final file = File('${entity.path}${Platform.pathSeparator}card.json');
      if (!await file.exists()) continue;
      try {
        final json =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        result.add(CharacterCard.fromJson(json).withId(id));
      } catch (_) {
        // 损坏的角色卡跳过
      }
    }
    result.sort((a, b) {
      final ia = int.tryParse(a.id) ?? 0;
      final ib = int.tryParse(b.id) ?? 0;
      return ib.compareTo(ia);
    });
    return result;
  }

  static Future<CharacterCard?> loadCharacter(String id) async {
    final file = File('${_charDir(id).path}${Platform.pathSeparator}card.json');
    if (!await file.exists()) return null;
    try {
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return CharacterCard.fromJson(json).withId(id);
    } catch (_) {
      return null;
    }
  }

  /// 保存角色卡；id 为空时生成新 id。返回带 id 的卡。
  static Future<CharacterCard> saveCharacter(CharacterCard card) async {
    final id = card.id.isEmpty ? newId() : card.id;
    final saved = card.withId(id);
    final dir = _charDir(id);
    await dir.create(recursive: true);
    await File('${dir.path}${Platform.pathSeparator}card.json')
        .writeAsString(jsonEncode(saved.toJson()), flush: true);
    return saved;
  }

  /// 导入 PNG 卡时保存原图为头像。
  static Future<void> saveAvatar(String id, Uint8List bytes) async {
    final dir = _charDir(id);
    await dir.create(recursive: true);
    await File('${dir.path}${Platform.pathSeparator}avatar.png')
        .writeAsBytes(bytes, flush: true);
  }

  /// 头像文件（不存在返回 null）。同步返回供 Image.file 直接用。
  static File? avatarFile(String id) {
    final f = File('${_charDir(id).path}${Platform.pathSeparator}avatar.png');
    return f.existsSync() ? f : null;
  }

  static Future<void> deleteCharacter(String id) async {
    final dir = _charDir(id);
    if (await dir.exists()) await dir.delete(recursive: true);
    await deleteConversation(id);
    await removeWorldBookMounts(id);
  }

  // ---------------------------------------------------------- 对话 --

  static File _convFile(String charId) =>
      File('${_convRoot.path}${Platform.pathSeparator}$charId.json');

  /// 增量日志文件（v0.42.0）：会话变大后，每次保存只追加变化的那几条，
  /// 累积到一定量再合并回快照，避免每次都重写几 MB 的 JSON 卡住主线程。
  static File _journalFile(String convId) =>
      File('${_convRoot.path}${Platform.pathSeparator}$convId.journal');

  /// 每个会话在本进程内的增量状态。
  static final Map<String, _ConvMem> _convMem = {};

  /// 合并阈值：日志超过以下任一条件就重写快照。
  static const int _journalCompactLines = 400;
  static const int _journalCompactBytes = 512 * 1024;

  /// 读会话（含可选摘要）。兼容两种格式：
  /// 旧 = 消息数组；新 = `{messages, summary?, hitStats?, gen?}`。
  /// v0.42.0 起还会重放增量日志（.journal），把上次快照之后的改动叠加上去。
  static Future<ConversationData> loadConversationData(String convId) async {
    final file = _convFile(convId);
    var messages = <ChatMessage>[];
    ChatSummary? summary;
    HitStats? hitStats;
    var gen = 0;
    // 回归：fallback 必须是可增长列表 —— const 空列表不可 add，
    // 会话页拿到后 _doSend 落消息时抛 Unsupported operation。
    if (await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is List) {
          messages = decoded
              .whereType<Map<String, dynamic>>()
              .map(ChatMessage.fromJson)
              .toList();
        } else if (decoded is Map<String, dynamic>) {
          final raw = decoded['messages'];
          messages = raw is List
              ? raw
                    .whereType<Map<String, dynamic>>()
                    .map(ChatMessage.fromJson)
                    .toList()
              : <ChatMessage>[];
          final summaryRaw = decoded['summary'];
          summary = summaryRaw is Map<String, dynamic>
              ? ChatSummary.fromJson(summaryRaw)
              : null;
          final statsRaw = decoded['hitStats'];
          hitStats = statsRaw is Map<String, dynamic>
              ? HitStats.fromJson(statsRaw)
              : null;
          final genRaw = decoded['gen'];
          if (genRaw is int) gen = genRaw;
        }
      } catch (_) {
        messages = <ChatMessage>[];
      }
    }
    // 重放增量日志（坏行跳过，坏日志不影响主文件）。
    messages = await _replayJournal(convId, messages, gen, (s, h) {
      summary = s ?? summary;
      hitStats = h ?? hitStats;
    });
    final cleanSummary = summary != null && summary!.isEmpty ? null : summary;
    final cleanStats = hitStats != null && hitStats!.isEmpty ? null : hitStats;
    _convMem[convId] = _ConvMem(
      messages: List<ChatMessage>.of(messages),
      gen: gen,
      summary: cleanSummary,
      hitStats: cleanStats,
      journalLines: await _journalLineCount(convId),
    );
    return ConversationData(
      messages: messages,
      summary: cleanSummary,
      hitStats: cleanStats,
    );
  }

  static Future<List<ChatMessage>> loadConversation(String convId) async =>
      (await loadConversationData(convId)).messages;

  /// 写会话。
  ///
  /// v0.42.0 起改为「快照 + 增量日志」：
  /// - 第一次保存（或本进程内没有缓存）仍写完整快照，格式与旧版一致
  ///   （无摘要/统计 → 数组；有 → 对象），保证旧测试与旧文件兼容；
  /// - 之后的保存只把「新增/改动/截断」写成日志行追加到 `.journal`；
  /// - 日志行数或体积超过阈值时，合并成新快照（带 `gen` 代号）并清空日志。
  static Future<void> saveConversation(
    String convId,
    List<ChatMessage> messages, {
    ChatSummary? summary,
    HitStats? hitStats,
  }) async {
    final file = _convFile(convId);
    final hasSummary = summary != null && !summary.isEmpty;
    final hasStats = hitStats != null && !hitStats.isEmpty;
    final mem = _convMem[convId];

    // 目录可能还没建（新用户 / 测试环境）——落盘前保证父目录存在。
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }

    if (mem == null) {
      // 首次落盘：保持旧格式（数组 / 对象），不引入 gen。
      final data = !hasSummary && !hasStats
          ? messages.map((m) => m.toJson()).toList()
          : <String, dynamic>{
              'messages': [for (final m in messages) m.toJson()],
              if (hasSummary) 'summary': summary.toJson(),
              if (hasStats) 'hitStats': hitStats.toJson(),
            };
      await file.writeAsString(jsonEncode(data), flush: true);
      _convMem[convId] = _ConvMem(
        messages: List<ChatMessage>.of(messages),
        gen: 0,
        summary: hasSummary ? summary : null,
        hitStats: hasStats ? hitStats : null,
        journalLines: 0,
      );
      return;
    }

    final ops = _buildJournalOps(mem, messages, summary, hitStats);
    if (ops.isEmpty) return;

    final journal = _journalFile(convId);
    final buffer = StringBuffer();
    for (final op in ops) {
      op['g'] = mem.gen;
      buffer.writeln(jsonEncode(op));
    }
    await journal.writeAsString(
      buffer.toString(),
      mode: FileMode.append,
      flush: true,
    );
    mem.messages = List<ChatMessage>.of(messages);
    mem.summary = hasSummary ? summary : null;
    mem.hitStats = hasStats ? hitStats : null;
    mem.journalLines += ops.length;

    final size = await journal.length();
    if (mem.journalLines >= _journalCompactLines ||
        size >= _journalCompactBytes) {
      await _compactConversation(convId, mem);
    }
  }

  /// 生成增量操作（不含 `g`，由调用方补当前代号）。
  static List<Map<String, Object?>> _buildJournalOps(
    _ConvMem mem,
    List<ChatMessage> messages,
    ChatSummary? summary,
    HitStats? hitStats,
  ) {
    final ops = <Map<String, Object?>>[];
    final old = mem.messages;
    final common = _commonPrefix(old, messages);
    if (messages.length < old.length) {
      ops.add(<String, Object?>{'o': 't', 'n': messages.length});
    }
    for (var i = common; i < messages.length; i++) {
      final append = i >= old.length && common >= old.length;
      ops.add(<String, Object?>{
        'o': append ? 'a' : 'u',
        if (!append) 'i': i,
        'm': messages[i].toJson(),
      });
    }
    final nextSummary = summary != null && !summary.isEmpty ? summary : null;
    final oldSummary = mem.summary;
    final summaryChanged =
        nextSummary?.text != oldSummary?.text ||
        nextSummary?.updatedAt != oldSummary?.updatedAt;
    if (summaryChanged) {
      ops.add(<String, Object?>{'o': 's', 'v': nextSummary?.toJson()});
    }
    final nextStats = hitStats != null && !hitStats.isEmpty ? hitStats : null;
    final oldStatsJson = mem.hitStats?.toJson().toString();
    final statsChanged = nextStats?.toJson().toString() != oldStatsJson;
    if (statsChanged) {
      ops.add(<String, Object?>{'o': 'h', 'v': nextStats?.toJson()});
    }
    return ops;
  }

  static int _commonPrefix(List<ChatMessage> a, List<ChatMessage> b) {
    final n = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      if (!_sameMessage(a[i], b[i])) return i;
    }
    return n;
  }

  static bool _sameMessage(ChatMessage a, ChatMessage b) {
    if (identical(a, b)) return true;
    if (a.role != b.role ||
        a.timestamp != b.timestamp ||
        a.content != b.content ||
        a.hidden != b.hidden ||
        a.error != b.error ||
        a.variantIndex != b.variantIndex ||
        a.variants.length != b.variants.length) {
      return false;
    }
    for (var i = 0; i < a.variants.length; i++) {
      if (a.variants[i] != b.variants[i]) return false;
    }
    return true;
  }

  /// 合并：写新快照（带 gen+1），成功后删日志。旧代号的残留日志会被忽略。
  static Future<void> _compactConversation(String convId, _ConvMem mem) async {
    final file = _convFile(convId);
    final hasSummary = mem.summary != null;
    final hasStats = mem.hitStats != null;
    final data = <String, dynamic>{
      'messages': [for (final m in mem.messages) m.toJson()],
      if (hasSummary) 'summary': mem.summary!.toJson(),
      if (hasStats) 'hitStats': mem.hitStats!.toJson(),
      'gen': mem.gen + 1,
    };
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    if (await file.exists()) await file.delete();
    await tmp.rename(file.path);
    final journal = _journalFile(convId);
    if (await journal.exists()) await journal.delete();
    mem.gen += 1;
    mem.journalLines = 0;
  }

  /// 读取并重放日志；坏行跳过，返回重放后的消息列表。
  static Future<List<ChatMessage>> _replayJournal(
    String convId,
    List<ChatMessage> base,
    int gen,
    void Function(ChatSummary?, HitStats?) onMeta,
  ) async {
    final journal = _journalFile(convId);
    if (!await journal.exists()) return base;
    final out = List<ChatMessage>.of(base);
    try {
      final lines = await journal.readAsLines();
      for (final line in lines) {
        if (line.trim().isEmpty) continue;
        try {
          final op = jsonDecode(line);
          if (op is! Map<String, dynamic>) continue;
          if ((op['g'] as int? ?? 0) != gen) continue;
          switch (op['o']) {
            case 'a':
              final m = op['m'];
              if (m is Map<String, dynamic>) out.add(ChatMessage.fromJson(m));
            case 'u':
              final i = op['i'];
              final m = op['m'];
              if (i is int &&
                  i >= 0 &&
                  i < out.length &&
                  m is Map<String, dynamic>) {
                out[i] = ChatMessage.fromJson(m);
              }
            case 't':
              final n = op['n'];
              if (n is int && n >= 0 && n < out.length)
                out.removeRange(n, out.length);
            case 's':
              final v = op['v'];
              onMeta(
                v is Map<String, dynamic> ? ChatSummary.fromJson(v) : null,
                null,
              );
            case 'h':
              final v = op['v'];
              onMeta(
                null,
                v is Map<String, dynamic> ? HitStats.fromJson(v) : null,
              );
          }
        } catch (_) {
          // 单行损坏（例如进程被杀在写一半）→ 跳过，不影响其它行。
        }
      }
    } catch (_) {
      return out;
    }
    return out;
  }

  static Future<int> _journalLineCount(String convId) async {
    final journal = _journalFile(convId);
    try {
      if (!await journal.exists()) return 0;
      return (await journal.readAsLines())
          .where((l) => l.trim().isNotEmpty)
          .length;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> deleteConversation(String convId) async {
    final file = _convFile(convId);
    if (await file.exists()) await file.delete();
    final journal = _journalFile(convId);
    if (await journal.exists()) await journal.delete();
    _convMem.remove(convId);
  }

  // ---------------------------------------------------------- 群聊 --

  static File _groupFile(String groupId) =>
      File('${_groupRoot.path}${Platform.pathSeparator}$groupId.json');

  /// 群聊会话 id（与单聊共用 conversations 目录）。
  static String groupConvId(String groupId) => 'group_$groupId';

  /// 读取全部群聊（创建时间倒序，新的在前）。
  static Future<List<ChatGroup>> loadGroups() async {
    final result = <ChatGroup>[];
    if (!await _groupRoot.exists()) return result;
    await for (final entity in _groupRoot.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final json =
            jsonDecode(await entity.readAsString()) as Map<String, dynamic>;
        final g = ChatGroup.fromJson(json);
        if (g.id.isNotEmpty) result.add(g);
      } catch (_) {
        // 损坏的群文件跳过
      }
    }
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return result;
  }

  static Future<ChatGroup?> loadGroup(String id) async {
    final file = _groupFile(id);
    if (!await file.exists()) return null;
    try {
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final g = ChatGroup.fromJson(json);
      return g.id.isEmpty ? null : g;
    } catch (_) {
      return null;
    }
  }

  /// 保存群聊（含轮转指针）；id 为空时生成新 id。返回带 id 的群。
  static Future<ChatGroup> saveGroup(ChatGroup group) async {
    final id = group.id.isEmpty ? newId() : group.id;
    final saved = group.id.isEmpty
        ? ChatGroup(
            id: id,
            name: group.name,
            memberIds: group.memberIds,
            createdAt: group.createdAt,
            turnIndex: group.turnIndex,
          )
        : group;
    await _groupRoot.create(recursive: true);
    await _groupFile(id).writeAsString(jsonEncode(saved.toJson()), flush: true);
    return saved;
  }

  /// 删除群聊：群文件 + 级联删除其会话。
  static Future<void> deleteGroup(String id) async {
    final file = _groupFile(id);
    if (await file.exists()) await file.delete();
    await deleteConversation(groupConvId(id));
  }

  // -------------------------------------------------------- 世界书 --

  /// 保存世界书，返回其 id。
  static Future<String> saveWorldBook(WorldInfo book) async {
    final id = newId();
    final file = File('${_wbRoot.path}${Platform.pathSeparator}$id.json');
    await file.writeAsString(jsonEncode(book.toSTJson()), flush: true);
    return id;
  }

  /// 加载全部世界书，返回 (id, 世界书)。
  static Future<List<(String, WorldInfo)>> loadWorldBooks() async {
    final result = <(String, WorldInfo)>[];
    if (!await _wbRoot.exists()) return result;
    await for (final entity in _wbRoot.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      final id = entity.path
          .split(Platform.pathSeparator)
          .last
          .replaceAll('.json', '');
      if (id == 'mounts') continue; // 挂载关系文件，不是世界书
      try {
        final json =
            jsonDecode(await entity.readAsString()) as Map<String, dynamic>;
        result.add((id, WorldInfo.fromJson(json)));
      } catch (_) {
        // 损坏的文件跳过
      }
    }
    result.sort((a, b) {
      final ia = int.tryParse(a.$1) ?? 0;
      final ib = int.tryParse(b.$1) ?? 0;
      return ib.compareTo(ia);
    });
    return result;
  }

  /// 更新已存在世界书的内容（写回原 id 文件）。
  static Future<void> updateWorldBook(String id, WorldInfo book) async {
    final file = File('${_wbRoot.path}${Platform.pathSeparator}$id.json');
    await file.writeAsString(jsonEncode(book.toSTJson()), flush: true);
  }

  static Future<void> deleteWorldBook(String id) async {
    final file = File('${_wbRoot.path}${Platform.pathSeparator}$id.json');
    if (await file.exists()) await file.delete();
    await unmountWorldBook(id);
  }

  // --------------------------------------------------- 世界书挂载 --

  /// 每角色挂载关系：`{ charId: [{id, enabled}] }`，存 worldbooks/mounts.json。
  static File get _mountsFile =>
      File('${_wbRoot.path}${Platform.pathSeparator}mounts.json');

  static Future<Map<String, List<({String id, bool enabled})>>>
  _readAllMounts() async {
    if (!await _mountsFile.exists()) return {};
    try {
      final decoded = jsonDecode(await _mountsFile.readAsString());
      if (decoded is! Map<String, dynamic>) return {};
      final result = <String, List<({String id, bool enabled})>>{};
      decoded.forEach((charId, v) {
        if (v is! List) return;
        final items = <({String id, bool enabled})>[];
        for (final e in v) {
          if (e is Map && e['id'] is String) {
            items.add((id: e['id'] as String, enabled: e['enabled'] != false));
          }
        }
        result[charId] = items;
      });
      return result;
    } catch (_) {
      return {};
    }
  }

  static Future<void> _writeAllMounts(
    Map<String, List<({String id, bool enabled})>> all,
  ) async {
    final data = <String, dynamic>{
      for (final e in all.entries)
        e.key: [
          for (final m in e.value) {'id': m.id, 'enabled': m.enabled},
        ],
    };
    // v0.27.0：绑定页可能在任何世界书之前就写配置，目录不一定存在
    final parent = _mountsFile.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    await _mountsFile.writeAsString(jsonEncode(data), flush: true);
  }

  /// 该角色的挂载配置；null 表示从未配置过（调用方回退到全局默认挂载）。
  static Future<List<({String id, bool enabled})>?> worldBookMountsFor(
    String charId,
  ) async {
    final all = await _readAllMounts();
    return all[charId];
  }

  static Future<void> saveWorldBookMounts(
    String charId,
    List<({String id, bool enabled})> mounts,
  ) async {
    final all = await _readAllMounts();
    all[charId] = mounts;
    await _writeAllMounts(all);
  }

  static Future<void> removeWorldBookMounts(String charId) async {
    final all = await _readAllMounts();
    if (all.remove(charId) == null) return;
    await _writeAllMounts(all);
  }

  /// 世界书被删除时，从所有角色的挂载里移除。
  static Future<void> unmountWorldBook(String worldId) async {
    final all = await _readAllMounts();
    var changed = false;
    for (final e in all.entries) {
      final filtered = e.value.where((m) => m.id != worldId).toList();
      if (filtered.length != e.value.length) {
        all[e.key] = filtered;
        changed = true;
      }
    }
    if (changed) await _writeAllMounts(all);
  }

  // ------------------------------------------- 世界书四范围绑定（v0.27.0） --

  /// 某个范围在 mounts.json 里的键名。
  ///
  /// 兼容旧数据：角色范围优先读 `char:<id>`，没有则回退到裸 `<charId>`。
  static String worldBookMountKey(WorldBookScope scope, String? ownerId) {
    switch (scope) {
      case WorldBookScope.global:
        return 'global';
      case WorldBookScope.character:
        return 'char:${ownerId ?? ''}';
      case WorldBookScope.chat:
        return 'chat:${ownerId ?? ''}';
      case WorldBookScope.persona:
        return 'persona:${ownerId ?? ''}';
    }
  }

  /// 指定范围 + 归属者的挂载；null = 从未配置。
  static Future<List<({String id, bool enabled})>?> worldBookMountsForScope(
    WorldBookScope scope,
    String? ownerId,
  ) async {
    final all = await _readAllMounts();
    final key = worldBookMountKey(scope, ownerId);
    if (all.containsKey(key)) return all[key];
    if (scope == WorldBookScope.character &&
        ownerId != null &&
        all.containsKey(ownerId)) {
      return all[ownerId];
    }
    return null;
  }

  static Future<void> saveWorldBookMountsForScope(
    WorldBookScope scope,
    String? ownerId,
    List<({String id, bool enabled})> mounts,
  ) async {
    final all = await _readAllMounts();
    all[worldBookMountKey(scope, ownerId)] = mounts;
    await _writeAllMounts(all);
  }

  static Future<void> removeWorldBookMountsForScope(
    WorldBookScope scope,
    String? ownerId,
  ) async {
    final all = await _readAllMounts();
    final key = worldBookMountKey(scope, ownerId);
    var changed = all.remove(key) != null;
    if (scope == WorldBookScope.character &&
        ownerId != null &&
        all.remove(ownerId) != null) {
      changed = true;
    }
    if (changed) await _writeAllMounts(all);
  }

  /// 合并四个范围后「这次聊天实际会用到」的世界书（v0.27.0）。
  ///
  /// 顺序：全局 → 人设 → 角色 → 这段聊天；同一本书只要任一范围开启就算开启
  /// （关闭某个范围不会关掉其它范围已开启的同一本）。
  static Future<List<({String id, WorldBookScope scope})>>
  effectiveWorldBookMounts({
    String? charId,
    String? convId,
    String? personaId,
  }) async {
    final all = await _readAllMounts();
    final merged = <String, WorldBookScope>{};

    // 全局：设置里的开关（prefs）+ mounts.json 的 global 键
    for (final id in AppSettings.mountedWorldBookIds) {
      merged[id] = WorldBookScope.global;
    }
    for (final m in all[worldBookMountKey(WorldBookScope.global, null)] ?? []) {
      if (m.enabled) {
        merged[m.id] = WorldBookScope.global;
      }
    }

    Future<void> addScope(WorldBookScope scope, String? ownerId) async {
      if (ownerId == null || ownerId.isEmpty) return;
      final key = worldBookMountKey(scope, ownerId);
      var items = all[key];
      if (items == null && scope == WorldBookScope.character) {
        items = all[ownerId];
      }
      if (items == null) return;
      for (final m in items) {
        if (m.enabled) merged[m.id] = scope;
      }
    }

    await addScope(WorldBookScope.persona, personaId);
    await addScope(WorldBookScope.character, charId);
    await addScope(WorldBookScope.chat, convId);

    return [for (final e in merged.entries) (id: e.key, scope: e.value)];
  }
}

/// 世界书绑定范围（v0.27.0）。
enum WorldBookScope { global, character, chat, persona }

extension WorldBookScopeLabel on WorldBookScope {
  String get label {
    switch (this) {
      case WorldBookScope.global:
        return '全局';
      case WorldBookScope.character:
        return '角色';
      case WorldBookScope.chat:
        return '这段聊天';
      case WorldBookScope.persona:
        return '人设';
    }
  }

  /// 除全局外都需要选一个归属者。
  bool get needsOwner => this != WorldBookScope.global;
}

/// 一套 API 配置（v0.7.0 多配置）。存 SharedPreferences JSON 数组。
class ApiConfig {
  final String id;
  final String name;
  final String baseUrl;
  final String key;
  final String model;

  /// 上下文长度（token）。0 = 按模型自动（v0.20.0）。
  final int contextWindow;

  const ApiConfig({
    required this.id,
    required this.name,
    this.baseUrl = '',
    this.key = '',
    this.model = '',
    this.contextWindow = 0,
  });

  factory ApiConfig.fromJson(Map<String, dynamic> json) => ApiConfig(
    id: json['id'] is String ? json['id'] as String : '',
    name: json['name'] is String ? json['name'] as String : '',
    baseUrl: json['baseUrl'] is String ? json['baseUrl'] as String : '',
    key: json['key'] is String ? json['key'] as String : '',
    model: json['model'] is String ? json['model'] as String : '',
    contextWindow: json['contextWindow'] is int
        ? (json['contextWindow'] as int).clamp(0, 1 << 30)
        : 0,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'key': key,
    'model': model,
    'contextWindow': contextWindow,
  };

  ApiConfig copyWith({
    String? name,
    String? baseUrl,
    String? key,
    String? model,
    int? contextWindow,
  }) => ApiConfig(
    id: id,
    name: name ?? this.name,
    baseUrl: baseUrl ?? this.baseUrl,
    key: key ?? this.key,
    model: model ?? this.model,
    contextWindow: contextWindow ?? this.contextWindow,
  );
}

/// 一套生成参数预设（v0.7.0，v0.9.0 扩展高级采样字段）。
/// 存 SharedPreferences JSON 数组；旧 JSON 缺新字段 → 读取时默认补齐。
class GenPreset {
  final String id;
  final String name;

  /// 0–2，默认 0.8
  final double temperature;

  /// 0–1，默认 1.0
  final double topP;

  /// 0 = 不限（请求不带该字段）
  final int maxTokens;

  /// 频率惩罚 0–2，默认 0 = 请求不带
  final double frequencyPenalty;

  /// 存在惩罚 0–2，默认 0 = 请求不带
  final double presencePenalty;

  /// 重复惩罚 1.0–2.0，默认 1.0 = 请求不带（部分后端支持）
  final double repetitionPenalty;

  /// Top K，默认 0 = 关闭 = 请求不带（部分后端支持）
  final int topK;

  /// Min P 0–0.5，默认 0 = 关闭 = 请求不带（部分后端支持）
  final double minP;

  /// 随机种子，null = 随机 = 请求不带
  final int? seed;

  /// 停止词（≤4，读取时归一化）；空列表 = 请求不带
  final List<String> stop;

  const GenPreset({
    required this.id,
    required this.name,
    required this.temperature,
    required this.topP,
    required this.maxTokens,
    this.frequencyPenalty = SamplingParams.defaultFrequencyPenalty,
    this.presencePenalty = SamplingParams.defaultPresencePenalty,
    this.repetitionPenalty = SamplingParams.defaultRepetitionPenalty,
    this.topK = SamplingParams.defaultTopK,
    this.minP = SamplingParams.defaultMinP,
    this.seed,
    this.stop = const [],
  });

  /// 读取时补齐：v0.8 及更早的预设 JSON 没有高级字段 → 全部落默认值。
  factory GenPreset.fromJson(Map<String, dynamic> json) => GenPreset(
    id: json['id'] is String ? json['id'] as String : '',
    name: json['name'] is String ? json['name'] as String : '',
    temperature: (json['temperature'] as num?)?.toDouble() ?? 0.8,
    topP: (json['topP'] as num?)?.toDouble() ?? 1.0,
    maxTokens: (json['maxTokens'] as num?)?.toInt() ?? 0,
    frequencyPenalty:
        (json['frequencyPenalty'] as num?)?.toDouble() ??
        SamplingParams.defaultFrequencyPenalty,
    presencePenalty:
        (json['presencePenalty'] as num?)?.toDouble() ??
        SamplingParams.defaultPresencePenalty,
    repetitionPenalty:
        (json['repetitionPenalty'] as num?)?.toDouble() ??
        SamplingParams.defaultRepetitionPenalty,
    topK: (json['topK'] as num?)?.toInt() ?? SamplingParams.defaultTopK,
    minP: (json['minP'] as num?)?.toDouble() ?? SamplingParams.defaultMinP,
    seed: (json['seed'] as num?)?.toInt(),
    stop: SamplingParams.normalizeStop(
      (json['stop'] as List?)?.whereType<String>() ?? const [],
    ),
  );

  /// 保存时带上补齐的新字段（seed 为 null 时写 null，读回仍是 null）。
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'temperature': temperature,
    'topP': topP,
    'maxTokens': maxTokens,
    'frequencyPenalty': frequencyPenalty,
    'presencePenalty': presencePenalty,
    'repetitionPenalty': repetitionPenalty,
    'topK': topK,
    'minP': minP,
    'seed': seed,
    'stop': stop,
  };

  /// 高级采样参数视图（请求组装与"是否带了非默认项"判断共用）。
  SamplingParams get sampling => SamplingParams(
    frequencyPenalty: frequencyPenalty,
    presencePenalty: presencePenalty,
    repetitionPenalty: repetitionPenalty,
    topK: topK,
    minP: minP,
    seed: seed,
    stop: stop,
  );

  /// seed 用哨兵区分"不改"与"清空为随机"（传 null = 清空）。
  static const Object _keepSeed = Object();

  GenPreset copyWith({
    String? name,
    double? temperature,
    double? topP,
    int? maxTokens,
    double? frequencyPenalty,
    double? presencePenalty,
    double? repetitionPenalty,
    int? topK,
    double? minP,
    Object? seed = _keepSeed,
    List<String>? stop,
  }) => GenPreset(
    id: id,
    name: name ?? this.name,
    temperature: temperature ?? this.temperature,
    topP: topP ?? this.topP,
    maxTokens: maxTokens ?? this.maxTokens,
    frequencyPenalty: frequencyPenalty ?? this.frequencyPenalty,
    presencePenalty: presencePenalty ?? this.presencePenalty,
    repetitionPenalty: repetitionPenalty ?? this.repetitionPenalty,
    topK: topK ?? this.topK,
    minP: minP ?? this.minP,
    seed: identical(seed, _keepSeed) ? this.seed : seed as int?,
    stop: stop ?? this.stop,
  );
}

/// 输入辅助方式（v0.18.0）：输入栏左侧只放一种辅助按钮，二选一或都关。
/// - [suggestions]：AI 回复后给 3 条「你可发送的话」（也可手动刷新）
/// - [impersonate]：「替我说一句」按需生成一条填进输入框
/// - [off]：两个功能都关掉，输入栏左侧不显示任何按钮
enum AssistMode {
  suggestions,
  impersonate,
  off;

  /// 旧开关（auto_reply_candidates）到新模式的映射。
  static AssistMode fromLegacy(bool enabled) =>
      enabled ? AssistMode.suggestions : AssistMode.off;

  String get label => switch (this) {
    AssistMode.suggestions => '生成建议回复',
    AssistMode.impersonate => '替我说一句',
    AssistMode.off => '都关闭',
  };

  String get summary => switch (this) {
    AssistMode.suggestions => 'AI 每次回复后自动给 3 条你可发送的话，点一条即发出（会多消耗 token）',
    AssistMode.impersonate => '想不出说什么时，点输入栏左侧按钮让模型以「你」的口吻写一句，只填进输入框',
    AssistMode.off => '输入栏左侧不显示辅助按钮，最省 token',
  };
}

/// 应用设置（shared_preferences）。
/// 下载源策略：自动挑最快的源 / 只走 GitHub / 自定义加速前缀优先。
enum UpdateSourceMode { auto, githubOnly, custom }

extension UpdateSourceModeLabel on UpdateSourceMode {
  String get label => switch (this) {
    UpdateSourceMode.auto => '自动（推荐）',
    UpdateSourceMode.githubOnly => '只走 GitHub',
    UpdateSourceMode.custom => '自定义加速前缀',
  };

  String get description => switch (this) {
    UpdateSourceMode.auto => '先测一下各个源的速度，挑最快的下；一个不行自动换下一个',
    UpdateSourceMode.githubOnly => '只从 GitHub 官方地址下，不走第三方加速',
    UpdateSourceMode.custom => '用你填的加速前缀拼出地址，失败再退回 GitHub 和内置镜像',
  };
}

class AppSettings {
  static late SharedPreferences _sp;
  static bool _ready = false;

  static Future<void> init() async {
    _sp = await SharedPreferences.getInstance();
    _migrateApiConfig();
    _migrateGenPreset();
    _migrateContextWindow1M();
    _ready = true;
  }

  // ------------------------------------------------------------ 迁移 --

  /// 配置/预设 id：微秒时间戳 + 进程内序号（避免同毫秒碰撞）。
  static int _idSeq = 0;
  static String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}_${_idSeq++}';

  /// 供界面新建配置/预设时取 id。
  static String newConfigId() => _newId();

  /// 旧的单套 baseUrl/key/model → 名为「默认」的配置并激活（一次性）。
  /// `api_configs` 存在即已迁移过，不重复迁；旧字段迁完即删。
  /// 全新安装（无旧字段）也建一套空的「默认」，保证列表至少 1 套。
  static void _migrateApiConfig() {
    if (!_sp.containsKey(_kApiConfigs)) {
      final cfg = ApiConfig(
        id: _newId(),
        name: '默认',
        baseUrl: _sp.getString(_kBaseUrl) ?? '',
        key: _sp.getString(_kApiKey) ?? '',
        model: _sp.getString(_kModel) ?? '',
      );
      _sp.setString(_kApiConfigs, jsonEncode([cfg.toJson()]));
      _sp.setString(_kActiveApiCfg, cfg.id);
    }
    _sp.remove(_kBaseUrl);
    _sp.remove(_kApiKey);
    _sp.remove(_kModel);
  }

  /// 旧的 temperature/topP/maxTokens → 名为「默认」的预设（一次性）。
  /// 逻辑同上；全新安装默认 0.8 / 1.0 / 0。
  static void _migrateGenPreset() {
    if (!_sp.containsKey(_kGenPresets)) {
      final preset = GenPreset(
        id: _newId(),
        name: '默认',
        temperature: _sp.getDouble(_kTemperature) ?? 0.8,
        topP: _sp.getDouble(_kTopP) ?? 1.0,
        maxTokens: _sp.getInt(_kMaxTokens) ?? 0,
      );
      _sp.setString(_kGenPresets, jsonEncode([preset.toJson()]));
      _sp.setString(_kActivePreset, preset.id);
    }
    _sp.remove(_kTemperature);
    _sp.remove(_kTopP);
    _sp.remove(_kMaxTokens);
  }

  /// v0.14.1 遗留：上下文窗口曾全局默认 1M。
  ///
  /// v0.20.0 起上下文长度跟着「模型配置」走（[ApiConfig.contextWindow]，
  /// 0 = 按模型自动），旧的全局键只清掉，不再参与计算。
  static void _migrateContextWindow1M() {
    if (_sp.getBool(_kCtxWindow1MMigrated) ?? false) return;
    _sp.remove(_kContextWindow);
    _sp.setBool(_kCtxWindow1MMigrated, true);
  }

  // ------------------------------------------------------ API 配置 --

  static const _kApiConfigs = 'api_configs';
  static const _kActiveApiCfg = 'active_api_config_id';

  static List<ApiConfig> get apiConfigs {
    try {
      final raw = _sp.getString(_kApiConfigs);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final list = decoded
              .whereType<Map<String, dynamic>>()
              .map(ApiConfig.fromJson)
              .where((c) => c.id.isNotEmpty)
              .toList();
          if (list.isNotEmpty) return list;
        }
      }
    } catch (_) {
      // 数据损坏时回落到默认单套
    }
    return const [ApiConfig(id: 'default', name: '默认')];
  }

  static set apiConfigs(List<ApiConfig> v) =>
      _sp.setString(_kApiConfigs, jsonEncode([for (final c in v) c.toJson()]));

  static ApiConfig get activeApiConfig {
    final list = apiConfigs;
    final id = _sp.getString(_kActiveApiCfg);
    for (final c in list) {
      if (c.id == id) return c;
    }
    return list.first;
  }

  /// 激活 id；不存在的 id 忽略（调用方读 activeApiConfig 拿到的是第一套）。
  static set activeApiConfigId(String v) {
    for (final c in apiConfigs) {
      if (c.id == v) {
        _sp.setString(_kActiveApiCfg, v);
        return;
      }
    }
  }

  /// 改写激活配置的字段（列表里原位替换）。
  static void _updateActiveApi(ApiConfig Function(ApiConfig) f) {
    final list = List.of(apiConfigs);
    final active = activeApiConfig;
    final i = list.indexWhere((c) => c.id == active.id);
    final updated = f(active);
    if (i < 0) {
      list.add(updated);
      _sp.setString(_kActiveApiCfg, updated.id);
    } else {
      list[i] = updated;
    }
    apiConfigs = list;
  }

  /// 删除配置：至少保留 1 套（剩最后一套时不生效）；
  /// 删掉激活项 → 自动激活第一套。
  static void deleteApiConfig(String id) {
    final list = apiConfigs;
    if (list.length <= 1) return;
    final next = list.where((c) => c.id != id).toList();
    if (next.length == list.length) return; // id 不存在
    apiConfigs = next;
    if (_sp.getString(_kActiveApiCfg) == id) {
      _sp.setString(_kActiveApiCfg, next.first.id);
    }
  }

  /// 出网统一读激活配置（聊天/继续/摘要/测试共用）。
  static String get baseUrl => activeApiConfig.baseUrl;
  static set baseUrl(String v) =>
      _updateActiveApi((c) => c.copyWith(baseUrl: v.trim()));

  static String get apiKey => activeApiConfig.key;
  static set apiKey(String v) =>
      _updateActiveApi((c) => c.copyWith(key: v.trim()));

  static String get model => activeApiConfig.model;
  static set model(String v) =>
      _updateActiveApi((c) => c.copyWith(model: v.trim()));

  // ------------------------------------------------------ 生成参数 --

  static const _kGenPresets = 'gen_presets';
  static const _kActivePreset = 'active_preset_id';

  // 旧的单套生成参数字段（仅迁移时读取，迁完即删）
  static const _kTemperature = 'temperature';
  static const _kTopP = 'top_p';
  static const _kMaxTokens = 'max_tokens';

  static List<GenPreset> get genPresets {
    try {
      final raw = _sp.getString(_kGenPresets);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final list = decoded
              .whereType<Map<String, dynamic>>()
              .map(GenPreset.fromJson)
              .where((p) => p.id.isNotEmpty)
              .toList();
          if (list.isNotEmpty) return list;
        }
      }
    } catch (_) {
      // 数据损坏时回落到默认单套
    }
    return const [
      GenPreset(
        id: 'default',
        name: '默认',
        temperature: 0.8,
        topP: 1.0,
        maxTokens: 0,
      ),
    ];
  }

  static set genPresets(List<GenPreset> v) =>
      _sp.setString(_kGenPresets, jsonEncode([for (final p in v) p.toJson()]));

  static GenPreset get activePreset {
    final list = genPresets;
    final id = _sp.getString(_kActivePreset);
    for (final p in list) {
      if (p.id == id) return p;
    }
    return list.first;
  }

  static set activePresetId(String v) {
    for (final p in genPresets) {
      if (p.id == v) {
        _sp.setString(_kActivePreset, v);
        return;
      }
    }
  }

  static void _updateActivePreset(GenPreset Function(GenPreset) f) {
    final list = List.of(genPresets);
    final active = activePreset;
    final i = list.indexWhere((p) => p.id == active.id);
    if (i < 0) {
      list.add(f(active));
    } else {
      list[i] = f(active);
    }
    genPresets = list;
  }

  /// 删除预设：至少保留 1 套；删掉激活项 → 自动激活第一套。
  static void deletePreset(String id) {
    final list = genPresets;
    if (list.length <= 1) return;
    final next = list.where((p) => p.id != id).toList();
    if (next.length == list.length) return;
    genPresets = next;
    if (_sp.getString(_kActivePreset) == id) {
      _sp.setString(_kActivePreset, next.first.id);
    }
  }

  /// 生成温度，0–2，默认 0.8（读写都落在激活预设上）。
  static double get temperature => activePreset.temperature;
  static set temperature(double v) =>
      _updateActivePreset((p) => p.copyWith(temperature: v));

  /// Top-p，0–1，默认 1.0（同上）。
  static double get topP => activePreset.topP;
  static set topP(double v) => _updateActivePreset((p) => p.copyWith(topP: v));

  /// 最大回复长度；0 = 不限（请求里不带该字段，同上）。
  static int get maxTokens => activePreset.maxTokens;
  static set maxTokens(int v) =>
      _updateActivePreset((p) => p.copyWith(maxTokens: v));

  // ---------------------------------------------- 高级采样（v0.9.0） --
  // 与温度/TopP 同一套"改动即存入激活预设"语义；默认值 = 请求不发送。

  /// 频率惩罚 0–2，默认 0（= 请求不带）。
  static double get frequencyPenalty => activePreset.frequencyPenalty;
  static set frequencyPenalty(double v) =>
      _updateActivePreset((p) => p.copyWith(frequencyPenalty: v));

  /// 存在惩罚 0–2，默认 0（= 请求不带）。
  static double get presencePenalty => activePreset.presencePenalty;
  static set presencePenalty(double v) =>
      _updateActivePreset((p) => p.copyWith(presencePenalty: v));

  /// 重复惩罚 1.0–2.0，默认 1.0（= 请求不带，部分后端支持）。
  static double get repetitionPenalty => activePreset.repetitionPenalty;
  static set repetitionPenalty(double v) =>
      _updateActivePreset((p) => p.copyWith(repetitionPenalty: v));

  /// Top K，默认 0 = 关闭（= 请求不带，部分后端支持）。
  static int get topK => activePreset.topK;
  static set topK(int v) => _updateActivePreset((p) => p.copyWith(topK: v));

  /// Min P 0–0.5，默认 0 = 关闭（= 请求不带，部分后端支持）。
  static double get minP => activePreset.minP;
  static set minP(double v) => _updateActivePreset((p) => p.copyWith(minP: v));

  /// 随机种子，null = 随机（= 请求不带）。
  static int? get seed => activePreset.seed;
  static set seed(int? v) => _updateActivePreset((p) => p.copyWith(seed: v));

  /// 停止词（≤4，调用方先归一化）；空列表 = 请求不带。
  static List<String> get stop => activePreset.stop;
  static set stop(List<String> v) =>
      _updateActivePreset((p) => p.copyWith(stop: v));

  /// 流式传输（v0.9.0）：关掉则整段生成完一次性显示。默认开。
  static bool get streaming => _sp.getBool(_kStreaming) ?? true;
  static set streaming(bool v) => _sp.setBool(_kStreaming, v);
  static const _kStreaming = 'streaming';

  /// 输入辅助方式（v0.18.0）：建议回复 / 替我说一句 / 都关闭，三选一。
  /// 未设置过时回退到旧开关 auto_reply_candidates（v0.12–v0.17）。
  static AssistMode get assistMode {
    final raw = _sp.getString(_kAssistMode);
    if (raw != null) {
      for (final m in AssistMode.values) {
        if (m.name == raw) return m;
      }
    }
    return AssistMode.fromLegacy(_sp.getBool(_kAutoReplyCandidates) ?? false);
  }

  static set assistMode(AssistMode v) => _sp.setString(_kAssistMode, v.name);
  static const _kAssistMode = 'assist_mode';

  /// 旧名（v0.12–v0.17）保留给老代码/老测试：等价于「是否建议回复模式」。
  static bool get autoReplyCandidates => assistMode == AssistMode.suggestions;
  static set autoReplyCandidates(bool v) =>
      assistMode = AssistMode.fromLegacy(v);
  static const _kAutoReplyCandidates = 'auto_reply_candidates';

  /// 角色卡市场是否显示全部内容（v0.15.1）：默认**关**，
  /// 关掉时向市场请求 `nsfw=false`，只返回全年龄（SFW）内容。
  ///
  /// v0.44.2 起还要求 [nsfwUnlocked] 为真：开关默认不在设置里显示，
  /// 未解锁时即使旧数据里存过 `true` 也按关闭处理。
  static bool get showNsfw =>
      nsfwUnlocked && (_sp.getBool(_kShowNsfw) ?? false);
  static set showNsfw(bool v) => _sp.setBool(_kShowNsfw, v);
  static const _kShowNsfw = 'show_nsfw';

  /// 内容开关是否已解锁（v0.44.2 隐藏功能）：默认 false。
  ///
  /// 解锁方式：设置 → 帮助与关于，连续点「LiteTavern v…」5 下。
  /// 解锁状态持久化，之后开关出现在「角色卡市场」里。
  static bool get nsfwUnlocked => _sp.getBool(_kNsfwUnlocked) ?? false;
  static set nsfwUnlocked(bool v) => _sp.setBool(_kNsfwUnlocked, v);
  static const _kNsfwUnlocked = 'nsfw_unlocked';

  // ------------------------------------------------------ 自动更新 --

  /// 启动时自动检查更新（v0.23.0）：默认**开**，一天最多查一次。
  static bool get autoCheckUpdates => _sp.getBool(_kAutoCheckUpdates) ?? true;
  static set autoCheckUpdates(bool v) => _sp.setBool(_kAutoCheckUpdates, v);
  static const _kAutoCheckUpdates = 'auto_check_updates';

  /// 从 dev 渠道更新（预发布 Release）：默认**关**。
  ///
  /// 未存过值时按关闭处理（`null → false`），不迁移、不推断为开；
  /// 打开后检查更新会多看 GitHub 的 prerelease。
  static bool get updateFromDevChannel =>
      _sp.getBool(_kUpdateFromDevChannel) ?? false;
  static set updateFromDevChannel(bool v) =>
      _sp.setBool(_kUpdateFromDevChannel, v);
  static const _kUpdateFromDevChannel = 'update_from_dev_channel';

  /// 上次检查更新的时间（毫秒）；0 = 从未检查。
  static int get lastUpdateCheckMs => _sp.getInt(_kLastUpdateCheck) ?? 0;
  static set lastUpdateCheckMs(int v) => _sp.setInt(_kLastUpdateCheck, v);
  static const _kLastUpdateCheck = 'last_update_check_ms';

  /// 更新下载源策略（0 自动 / 1 只走 GitHub / 2 自定义前缀）。
  static UpdateSourceMode get updateSourceMode {
    final raw = _sp.getInt(_kUpdateSourceMode) ?? 0;
    return UpdateSourceMode.values[raw.clamp(
      0,
      UpdateSourceMode.values.length - 1,
    )];
  }

  static set updateSourceMode(UpdateSourceMode v) =>
      _sp.setInt(_kUpdateSourceMode, v.index);
  static const _kUpdateSourceMode = 'update_source_mode';

  /// 自定义加速前缀，例如 https://gh-proxy.com/（也可以是自己服务器上的地址）。
  static String get updateCustomMirror =>
      _sp.getString(_kUpdateCustomMirror) ?? '';
  static set updateCustomMirror(String v) =>
      _sp.setString(_kUpdateCustomMirror, v.trim());
  static const _kUpdateCustomMirror = 'update_custom_mirror';

  /// 用户点了「忽略此版本」的版本号：自动检查不再提醒这一个版本。
  /// 更新的版本仍会提醒；手动检查不受影响。空 = 没有忽略。
  static String get skippedUpdateVersion =>
      _sp.getString(_kSkippedUpdateVersion) ?? '';
  static set skippedUpdateVersion(String v) => v.trim().isEmpty
      ? _sp.remove(_kSkippedUpdateVersion)
      : _sp.setString(_kSkippedUpdateVersion, v.trim());
  static const _kSkippedUpdateVersion = 'skipped_update_version';

  /// 必应（Azure 翻译）Key / 区域：填了就优先用它翻译，留空则用免费源。
  static String get azureTranslatorKey => _sp.getString(_kAzureKey) ?? '';
  static set azureTranslatorKey(String v) => v.trim().isEmpty
      ? _sp.remove(_kAzureKey)
      : _sp.setString(_kAzureKey, v.trim());
  static const _kAzureKey = 'azure_translator_key';

  static String get azureTranslatorRegion => _sp.getString(_kAzureRegion) ?? '';
  static set azureTranslatorRegion(String v) => v.trim().isEmpty
      ? _sp.remove(_kAzureRegion)
      : _sp.setString(_kAzureRegion, v.trim());
  static const _kAzureRegion = 'azure_translator_region';

  /// 本地 / 自建 LibreTranslate 地址（v0.22.0）：例如 http://192.168.0.10:5000。
  /// 填了就把它排在免费源第一位（不用 Key、不限额度）；留空则跳过它。
  static String get libreTranslateUrl => _sp.getString(_kLibreUrl) ?? '';
  static set libreTranslateUrl(String v) => v.trim().isEmpty
      ? _sp.remove(_kLibreUrl)
      : _sp.setString(_kLibreUrl, v.trim());
  static const _kLibreUrl = 'libre_translate_url';

  /// LibreTranslate 的 api_key（自建实例一般不用填；公共实例可能要求）。
  static String get libreTranslateKey => _sp.getString(_kLibreKey) ?? '';
  static set libreTranslateKey(String v) => v.trim().isEmpty
      ? _sp.remove(_kLibreKey)
      : _sp.setString(_kLibreKey, v.trim());
  static const _kLibreKey = 'libre_translate_key';

  /// 用户人设列表（v0.16.0）：JSON 数组；null = 未配置。
  static String? get personasJson => _sp.getString(_kPersonas);
  static set personasJson(String? v) {
    if (v == null || v.isEmpty) {
      _sp.remove(_kPersonas);
    } else {
      _sp.setString(_kPersonas, v);
    }
  }

  static const _kPersonas = 'user_personas';

  /// 当前选中的用户人设 id（null = 未选）。
  static String? get activePersonaId => _sp.getString(_kActivePersona);
  static set activePersonaId(String? v) {
    if (v == null || v.isEmpty) {
      _sp.remove(_kActivePersona);
    } else {
      _sp.setString(_kActivePersona, v);
    }
  }

  static const _kActivePersona = 'active_persona_id';

  /// 作者注释（v0.16.0）：按会话 id 的 JSON map；null = 全部用默认。
  static String? get authorNotesJson => _sp.getString(_kAuthorNotes);
  static set authorNotesJson(String? v) {
    if (v == null || v.isEmpty) {
      _sp.remove(_kAuthorNotes);
    } else {
      _sp.setString(_kAuthorNotes, v);
    }
  }

  static const _kAuthorNotes = 'author_notes';

  /// 默认作者注释（新会话的初始值），JSON 对象；null = 无。
  static String? get defaultAuthorNoteJson =>
      _sp.getString(_kAuthorNoteDefault);
  static set defaultAuthorNoteJson(String? v) {
    if (v == null || v.isEmpty) {
      _sp.remove(_kAuthorNoteDefault);
    } else {
      _sp.setString(_kAuthorNoteDefault, v);
    }
  }

  static const _kAuthorNoteDefault = 'author_note_default';

  /// 每聊天生成参数覆盖（v0.34.0）：JSON map，{convId: {...}}；null = 无覆盖。
  static String? get chatPresetOverridesJson =>
      _sp.getString(_kChatPresetOverrides);

  static Future<void> setChatPresetOverridesJson(String? v) async {
    if (v == null || v.isEmpty) {
      await _sp.remove(_kChatPresetOverrides);
    } else {
      await _sp.setString(_kChatPresetOverrides, v);
    }
  }

  static const _kChatPresetOverrides = 'chat_preset_overrides';

  /// 费用估算单价（v0.35.0）：每 100 万 token 的价格；0 = 没填。
  static double get priceInputPerMillion => _sp.getDouble(_kPriceInput) ?? 0;

  static set priceInputPerMillion(double v) => _sp.setDouble(_kPriceInput, v);

  static const _kPriceInput = 'price_input_per_million';

  static double get priceOutputPerMillion => _sp.getDouble(_kPriceOutput) ?? 0;

  static set priceOutputPerMillion(double v) => _sp.setDouble(_kPriceOutput, v);

  static const _kPriceOutput = 'price_output_per_million';

  /// 缓存命中的输入单价；0 = 跟输入价一样。
  static double get priceCachedPerMillion => _sp.getDouble(_kPriceCached) ?? 0;

  static set priceCachedPerMillion(double v) => _sp.setDouble(_kPriceCached, v);

  static const _kPriceCached = 'price_cached_per_million';

  /// 上次看过「更新说明」的版本（v0.43.0）。用于更新后只提示一次。
  static const _kLastSeenVersion = 'last_seen_version';

  static String? get lastSeenVersion => _sp.getString(_kLastSeenVersion);

  static Future<void> setLastSeenVersion(String version) async {
    if (version.isEmpty) {
      await _sp.remove(_kLastSeenVersion);
    } else {
      await _sp.setString(_kLastSeenVersion, version);
    }
  }

  /// 显示正则库（JSON 数组，v0.29.0）；null = 空库。
  static String? get displayRegexesJson => _sp.getString(_kDisplayRegexes);
  static Future<void> setDisplayRegexesJson(String? v) async {
    if (v == null || v.isEmpty) {
      await _sp.remove(_kDisplayRegexes);
    } else {
      await _sp.setString(_kDisplayRegexes, v);
    }
  }

  static const _kDisplayRegexes = 'display_regexes';

  /// 导入的 SillyTavern 预设（JSON 字符串，v0.30.0）；null = 没导入过。
  static String? get stPresetJson => _sp.getString(_kStPreset);
  static Future<void> setStPresetJson(String? v) async {
    if (v == null || v.isEmpty) {
      await _sp.remove(_kStPreset);
    } else {
      await _sp.setString(_kStPreset, v);
    }
  }

  static const _kStPreset = 'st_preset';

  /// ST 兼容模式（v0.31.0）：把导入预设里启用的提示词真正发出去。
  static bool get stCompatEnabled => _sp.getBool(_kStCompat) ?? false;
  static set stCompatEnabled(bool v) => _sp.setBool(_kStCompat, v);

  static const _kStCompat = 'st_compat_enabled';

  /// 设置是否已加载（未初始化时读取默认值，供纯逻辑模块兜底）
  static bool get initialized => _ready;

  // ------------------------------------------------- 备份与恢复（v0.26.0） --

  /// 导出全部设置项（供整库备份）。只收 prefs 里能序列化的基础类型。
  static Map<String, Object?> exportPrefs() {
    final out = <String, Object?>{};
    for (final key in _sp.getKeys()) {
      final value = _sp.get(key);
      if (value is bool || value is int || value is double || value is String) {
        out[key] = value;
      } else if (value is List) {
        if (value.every((e) => e is String)) {
          out[key] = List<String>.from(value);
        }
      }
    }
    return out;
  }

  /// 恢复设置项（覆盖同名键）。用于备份恢复，不做迁移逻辑。
  static Future<void> importPrefs(Map<String, Object?> data) async {
    for (final entry in data.entries) {
      final v = entry.value;
      if (v is bool) {
        await _sp.setBool(entry.key, v);
      } else if (v is int) {
        await _sp.setInt(entry.key, v);
      } else if (v is double) {
        await _sp.setDouble(entry.key, v);
      } else if (v is String) {
        await _sp.setString(entry.key, v);
      } else if (v is List) {
        await _sp.setStringList(
          entry.key,
          v.map((e) => e.toString()).toList(growable: false),
        );
      }
    }
  }

  static const _kBaseUrl = 'api_base_url';
  static const _kApiKey = 'api_key';
  static const _kModel = 'model';
  static const _kUserName = 'user_name';
  static const _kTheme = 'theme_mode';
  static const _kOnboarding = 'onboarding_done';
  static const _kMountedWb = 'mounted_worldbooks';

  static String get userName => _sp.getString(_kUserName) ?? '你';
  static set userName(String v) => _sp.setString(_kUserName, v);

  /// 'system' | 'light' | 'dark'
  static String get themeMode => _sp.getString(_kTheme) ?? 'system';
  static set themeMode(String v) => _sp.setString(_kTheme, v);

  /// 主题色 seed（0xFFRRGGBB）：从未设置过时用赤陶酒红默认值，
  /// 用户已选过的颜色保留在 prefs 不受影响。
  /// 默认主题色（v0.46.1 起为紫色）。
  static const int kDefaultThemeSeed = 0xFF9C27B0;

  /// v0.46.1 之前的默认主题色（棕色），需要一次性迁移到紫色。
  static const int _kOldDefaultThemeSeed = 0xFF9C4632;

  static int get themeSeed {
    final stored = _sp.getInt(_kThemeSeed);
    if (stored == null) return kDefaultThemeSeed;
    // 旧默认值一次性迁移；用户自己挑的其它颜色保持不动。
    if (stored == _kOldDefaultThemeSeed) {
      _sp.setInt(_kThemeSeed, kDefaultThemeSeed);
      return kDefaultThemeSeed;
    }
    return stored;
  }

  static set themeSeed(int v) => _sp.setInt(_kThemeSeed, v);
  static const _kThemeSeed = 'theme_seed';

  /// 快捷回复文本列表；从未管理过时给预置两条，
  /// 主动删到空后存空列表（聊天页据此隐藏快捷回复排）。
  static List<String> get quickReplies =>
      _sp.getStringList(_kQuickReplies) ?? const ['继续', '换个说法'];
  static set quickReplies(List<String> v) =>
      _sp.setStringList(_kQuickReplies, v);
  static const _kQuickReplies = 'quick_replies';

  /// 聊天页是否显示快捷回复排，默认关闭（无记录 = 关）。
  /// 关闭时输入框上方完全不渲染 chips 行；已存的快捷回复数据不动。
  static bool get showQuickReplies => _sp.getBool(_kShowQuickReplies) ?? false;
  static set showQuickReplies(bool v) => _sp.setBool(_kShowQuickReplies, v);
  static const _kShowQuickReplies = 'show_quick_replies';

  static bool get onboardingDone => _sp.getBool(_kOnboarding) ?? false;
  static set onboardingDone(bool v) => _sp.setBool(_kOnboarding, v);

  /// 已挂载（启用）的用户世界书 id 列表（角色未单独配置时的全局默认）
  static List<String> get mountedWorldBookIds =>
      _sp.getStringList(_kMountedWb) ?? const [];
  static set mountedWorldBookIds(List<String> v) =>
      _sp.setStringList(_kMountedWb, v);

  static const _kChatFontSize = 'chat_font_size';
  static const _kHistoryLimit = 'context_history_limit';
  static const _kShowTimestamps = 'show_timestamps';
  static const _kContextWindow = 'model_context_window';
  static const _kCtxWindow1MMigrated = 'context_window_1m_migrated';

  /// 模型上下文窗口（token）。
  ///
  /// v0.20.0 起跟着「模型配置」走：配置里显式填了就用自己的值，
  /// 留空（0）就按模型名自动推断（[contextWindowForModel]）。
  /// 0 = 关闭上下文占用%显示与发送前自动压缩（用户显式设 0 时的兼容语义）。
  static int get contextWindow {
    final cfg = activeApiConfig;
    if (cfg.contextWindow > 0) return cfg.contextWindow.clamp(0, 1 << 30);
    return contextWindowForModel(cfg.model).clamp(0, 1 << 30);
  }

  static set contextWindow(int v) => _updateActiveApi(
    (c) => c.copyWith(contextWindow: v.clamp(0, 1 << 30).toInt()),
  );

  /// 该模型「自动」算出的上下文长度（配置页展示用）。
  static int autoContextWindowFor(String model) => contextWindowForModel(model);

  /// 聊天气泡字号（sp），13–20，默认 15（读取时钳制为整数步进值）
  static double get chatFontSize {
    final v = _sp.getDouble(_kChatFontSize) ?? 15;
    return v.roundToDouble().clamp(13, 20).toDouble();
  }

  static set chatFontSize(double v) => _sp.setDouble(_kChatFontSize, v);

  /// 上下文保留的历史条数，10–100，默认 40
  static int get contextHistoryLimit => _sp.getInt(_kHistoryLimit) ?? 40;
  static set contextHistoryLimit(int v) => _sp.setInt(_kHistoryLimit, v);

  /// 消息时间戳显示开关，默认关
  static bool get showTimestamps => _sp.getBool(_kShowTimestamps) ?? false;
  static set showTimestamps(bool v) => _sp.setBool(_kShowTimestamps, v);

  static const _kChatLayout = 'chat_layout';

  /// 对话排版（v0.37.0）：气泡（默认）/ 小说。只影响显示。
  static ChatLayout get chatLayout =>
      chatLayoutFromId(_sp.getString(_kChatLayout));
  static set chatLayout(ChatLayout v) => _sp.setString(_kChatLayout, v.id);

  static const _kRichText = 'rich_text_enabled';

  /// 富文本渲染（v0.47.0）：把 *动作*、「台词」、列表、代码块等排出来。
  static bool get richTextEnabled => _sp.getBool(_kRichText) ?? true;
  static set richTextEnabled(bool v) => _sp.setBool(_kRichText, v);

  // -------------------------------------------------- 高级前端渲染（v0.50） --

  /// 高级前端渲染总开关：默认**开**。已显式存过 false 的仍是关，不做迁移。
  /// 关着时聊天页完全走原来的富文本 / 纯文本气泡，不创建 WebView。
  static bool get advancedRenderingEnabled =>
      _sp.getBool(_kAdvancedRendering) ?? true;
  static set advancedRenderingEnabled(bool v) =>
      _sp.setBool(_kAdvancedRendering, v);
  static const _kAdvancedRendering = 'advanced_rendering_enabled';

  /// 气泡内 JavaScript：默认**开**，且必须总开关也开才生效。
  static bool get bubbleJavascriptEnabled =>
      _sp.getBool(_kBubbleJavascript) ?? true;
  static set bubbleJavascriptEnabled(bool v) =>
      _sp.setBool(_kBubbleJavascript, v);
  static const _kBubbleJavascript = 'bubble_javascript_enabled';

  /// 主题脚本：默认**开**，与气泡 JS 独立；运行主题自带 customJs。
  static bool get themeJavascriptEnabled =>
      _sp.getBool(_kThemeJavascript) ?? true;
  static set themeJavascriptEnabled(bool v) =>
      _sp.setBool(_kThemeJavascript, v);
  static const _kThemeJavascript = 'theme_javascript_enabled';

  /// 应用默认背景（场景 / 主题 id），默认图书馆。
  static const String kDefaultBackgroundId = 'builtin_bg_library';

  /// 首页壁纸默认教室；与聊天默认背景（图书馆）独立。
  static const String kDefaultHomeBackgroundId = 'builtin_bg_classroom';

  /// 已移除的内置场景：旧设置 / 旧绑定残留时回落到图书馆。
  static const String kRemovedBackgroundId = 'builtin_bg_tatami';

  static String _backgroundIdOrFallback(String value) =>
      value == kRemovedBackgroundId ? kDefaultBackgroundId : value;

  static const _kDefaultBackgroundId = 'appearance_default_background_id';
  static const _kDefaultBubblesId = 'appearance_default_bubbles_id';
  static const _kDefaultChromeId = 'appearance_default_chrome_id';
  static const _kDefaultRichTextId = 'appearance_default_rich_text_id';
  static const _kHomeBackgroundId = 'home_background_id';

  static String get defaultBackgroundId {
    final v = (_sp.getString(_kDefaultBackgroundId) ?? '').trim();
    return _backgroundIdOrFallback(v.isEmpty ? kDefaultBackgroundId : v);
  }

  static set defaultBackgroundId(String v) {
    final t = v.trim();
    if (t.isEmpty) {
      _sp.remove(_kDefaultBackgroundId);
    } else {
      _sp.setString(_kDefaultBackgroundId, t);
    }
  }

  static String? get defaultBubblesId {
    final v = (_sp.getString(_kDefaultBubblesId) ?? '').trim();
    return v.isEmpty ? null : v;
  }

  static set defaultBubblesId(String? v) {
    final t = (v ?? '').trim();
    if (t.isEmpty) {
      _sp.remove(_kDefaultBubblesId);
    } else {
      _sp.setString(_kDefaultBubblesId, t);
    }
  }

  static String? get defaultChromeId {
    final v = (_sp.getString(_kDefaultChromeId) ?? '').trim();
    return v.isEmpty ? null : v;
  }

  static set defaultChromeId(String? v) {
    final t = (v ?? '').trim();
    if (t.isEmpty) {
      _sp.remove(_kDefaultChromeId);
    } else {
      _sp.setString(_kDefaultChromeId, t);
    }
  }

  static String? get defaultRichTextId {
    final v = (_sp.getString(_kDefaultRichTextId) ?? '').trim();
    return v.isEmpty ? null : v;
  }

  static set defaultRichTextId(String? v) {
    final t = (v ?? '').trim();
    if (t.isEmpty) {
      _sp.remove(_kDefaultRichTextId);
    } else {
      _sp.setString(_kDefaultRichTextId, t);
    }
  }

  /// 首页壁纸，独立于聊天；默认教室；与聊天默认背景独立。
  ///
  /// 残留的已移除场景（和室）继续按聊天默认回落到图书馆，
  /// 只有未设置 / 空白才回落到教室。
  static String get homeBackgroundId {
    final v = (_sp.getString(_kHomeBackgroundId) ?? '').trim();
    return _backgroundIdOrFallback(v.isEmpty ? kDefaultHomeBackgroundId : v);
  }

  static set homeBackgroundId(String v) {
    final t = v.trim();
    if (t.isEmpty) {
      _sp.remove(_kHomeBackgroundId);
    } else {
      _sp.setString(_kHomeBackgroundId, t);
    }
  }

  static const _kChatAnimations = 'chat_animations';

  /// 对话动效（v0.47.0）：流式光标与新消息浮现。默认开。
  static bool get chatAnimations => _sp.getBool(_kChatAnimations) ?? true;
  static set chatAnimations(bool v) => _sp.setBool(_kChatAnimations, v);

  static const _kAutoContinue = 'auto_continue_count';
  static const _kAutoSummarize = 'auto_summarize';

  /// 自动继续次数，0–5，默认 2（0 = 关闭）。
  /// 回复达到长度上限（completion ≥ max_tokens×0.98）时代写续接。
  static int get autoContinueCount =>
      (_sp.getInt(_kAutoContinue) ?? 2).clamp(0, 5).toInt();
  static set autoContinueCount(int v) =>
      _sp.setInt(_kAutoContinue, v.clamp(0, 5));

  /// 长对话自动摘要开关，默认开。
  static bool get autoSummarize => _sp.getBool(_kAutoSummarize) ?? true;
  static set autoSummarize(bool v) => _sp.setBool(_kAutoSummarize, v);

  /// 摘要时顺手抽出长期记忆（v0.49.0）。默认开，会多一次模型调用。
  static bool get autoLongMemory => _sp.getBool(_kAutoLongMemory) ?? true;
  static set autoLongMemory(bool v) => _sp.setBool(_kAutoLongMemory, v);
  static const _kAutoLongMemory = 'auto_long_memory';

  /// 图片怎么发给模型：auto / on / off。
  static String get imageInputModeName =>
      _sp.getString(_kImageInputMode) ?? 'auto';
  static set imageInputModeName(String v) =>
      _sp.setString(_kImageInputMode, v.trim().isEmpty ? 'auto' : v.trim());
  static const _kImageInputMode = 'image_input_mode';

  /// 联网搜索（v0.49.0）。默认关。模型不会自己上网，打开后才会挂工具。
  static bool get webSearchEnabled => _sp.getBool(_kWebSearchEnabled) ?? false;
  static set webSearchEnabled(bool v) => _sp.setBool(_kWebSearchEnabled, v);
  static const _kWebSearchEnabled = 'web_search_enabled';

  /// bocha / tavily / custom。
  static String get webSearchProviderName =>
      _sp.getString(_kWebSearchProvider) ?? 'bocha';
  static set webSearchProviderName(String v) =>
      _sp.setString(_kWebSearchProvider, v.trim().isEmpty ? 'bocha' : v.trim());
  static const _kWebSearchProvider = 'web_search_provider';

  static String get webSearchApiKey => _sp.getString(_kWebSearchKey) ?? '';
  static set webSearchApiKey(String v) => v.trim().isEmpty
      ? _sp.remove(_kWebSearchKey)
      : _sp.setString(_kWebSearchKey, v.trim());
  static const _kWebSearchKey = 'web_search_api_key';

  /// 留空则用所选来源的默认地址。
  static String get webSearchEndpoint =>
      _sp.getString(_kWebSearchEndpoint) ?? '';
  static set webSearchEndpoint(String v) => v.trim().isEmpty
      ? _sp.remove(_kWebSearchEndpoint)
      : _sp.setString(_kWebSearchEndpoint, v.trim());
  static const _kWebSearchEndpoint = 'web_search_endpoint';

  /// 这个接口是否必须带 API Key。
  ///
  /// 本地 / 局域网模型（Ollama 等）通常不校验 Key；只要地址明显指向本机、
  /// 私有网段、`.local` 主机名，或用了 Ollama 默认端口 11434，就视为不需要 Key。
  /// 其余地址（公网服务商）一律需要。
  static bool endpointRequiresApiKey(String baseUrl) {
    final raw = baseUrl.trim();
    if (raw.isEmpty) return true;
    // 用户常常只填 `192.168.0.10:11434/v1`（没有 scheme），补一个 http://
    // 再解析，避免 Uri.tryParse 把冒号当成 scheme 分隔符。
    final hasScheme = raw.contains('://');
    final uri = Uri.tryParse(hasScheme ? raw : 'http://$raw');
    if (uri == null) return true;
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return true;
    if (_isLocalHost(host)) return false;
    if (host.endsWith('.local')) return false;
    if (_isPrivateIpv4(host)) return false;
    if (uri.port == 11434) return false;
    return true;
  }

  static bool _isLocalHost(String host) =>
      host == 'localhost' ||
      host == '127.0.0.1' ||
      host == '::1' ||
      host == '0.0.0.0';

  static bool _isPrivateIpv4(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final octets = <int>[];
    for (final part in parts) {
      if (part.isEmpty || part.length > 3) return false;
      final value = int.tryParse(part);
      if (value == null || value < 0 || value > 255) return false;
      octets.add(value);
    }
    if (octets[0] == 10) return true;
    if (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) return true;
    if (octets[0] == 192 && octets[1] == 168) return true;
    return false;
  }

  /// 聊天等出网功能是否已配置：地址必填；公网服务商还需要 Key，
  /// 本地 / 局域网模型（Ollama）可以只填地址。
  static bool get apiConfigured =>
      baseUrl.trim().isNotEmpty &&
      (apiKey.trim().isNotEmpty || !endpointRequiresApiKey(baseUrl));
}

/// 会话增量存储的进程内状态（v0.42.0）。
class _ConvMem {
  List<ChatMessage> messages;
  int gen;
  ChatSummary? summary;
  HitStats? hitStats;
  int journalLines;

  _ConvMem({
    required this.messages,
    required this.gen,
    this.summary,
    this.hitStats,
    this.journalLines = 0,
  });
}
