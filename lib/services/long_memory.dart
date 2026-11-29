// 长期记忆（v0.49.0）。
//
// 和「早期对话摘要」不是一回事：摘要压在这一段聊天里，用来腾上下文；
// 长期记忆是一条条事实，写在角色目录（群聊写在群目录）里，
// 换一段聊天、甚至摘要把原文挤掉之后，仍然会放进系统提示。
//
// 文件：
// - 单聊 `characters/<角色 id>/memory.json`
// - 群聊 `groups/<群 id>/memory.json`
// 整库备份本来就会带走这两个目录。
import 'dart:convert';
import 'dart:io';

class MemoryFact {
  const MemoryFact({
    required this.id,
    required this.text,
    required this.createdAt,
    this.manual = false,
  });

  final String id;
  final String text;
  final int createdAt;

  /// 用户亲手写的，自动合并时不删。
  final bool manual;

  MemoryFact copyWith({String? text}) => MemoryFact(
        id: id,
        text: text ?? this.text,
        createdAt: createdAt,
        manual: manual,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'createdAt': createdAt,
        if (manual) 'manual': true,
      };

  static MemoryFact? tryParse(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString();
    final text = (json['text'] ?? '').toString().trim();
    if (id.isEmpty || text.isEmpty) return null;
    return MemoryFact(
      id: id,
      text: text,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      manual: json['manual'] == true,
    );
  }
}

/// 放进系统提示的那段。空记忆返回空串。
String memoryPromptBlock(List<MemoryFact> facts, {int maxChars = 1500}) {
  if (facts.isEmpty) return '';
  final buf = StringBuffer(
    '【长期记忆】这些是你记得的事实。回答时可以自然用上，不要逐条复述，也不要编造列表之外的经历：',
  );
  for (final fact in facts) {
    final line = '\n- ${fact.text}';
    if (buf.length + line.length > maxChars) break;
    buf.write(line);
  }
  return buf.toString();
}

/// 模型抽出事实时用的提示。已有记忆会附上，避免重复。
({String system, String user}) buildMemoryExtractPrompt({
  required List<MemoryFact> existing,
  required String transcript,
}) {
  const system = '你在帮一个角色记下长期事实。'
      '只保留稳定的信息：用户是谁、偏好、关系、已经发生的事、约定。'
      '每行一条，简短，用中文，不要编号，不要解释。'
      '不要重复已有记忆。没有值得新记的，只输出：无';
  final known = existing.map((f) => '- ${f.text}').join('\n');
  final user = StringBuffer();
  if (known.isNotEmpty) {
    user.writeln('已有记忆：');
    user.writeln(known);
    user.writeln();
  }
  user.writeln('对话：');
  user.write(transcript.trim());
  return (system: system, user: user.toString());
}

/// 把模型输出收成事实句子。
List<String> parseMemoryLines(String raw) {
  final out = <String>[];
  final seen = <String>{};
  for (final line in raw.split(RegExp(r'\r?\n'))) {
    var text = line.trim();
    if (text.isEmpty) continue;
    text = text.replaceFirst(RegExp(r'^([-*•]|\d+[.)、])\s*'), '');
    text = text.trim();
    if (text.isEmpty) continue;
    if (text == '无' || text == '没有' || text == '无。' || text == '没有。') {
      continue;
    }
    if (text.length > 80) text = text.substring(0, 80);
    final key = text.replaceAll(RegExp(r'\s+'), '');
    if (!seen.add(key)) continue;
    out.add(text);
  }
  return out;
}

/// 合并新事实。手动写的不删；超过 [maxFacts] 时丢掉最早的自动事实。
List<MemoryFact> mergeMemoryFacts(
  List<MemoryFact> existing,
  List<String> incoming, {
  int maxFacts = 40,
  int? nowMs,
  String Function()? newId,
}) {
  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  var seq = 0;
  String mintId() => newId != null
      ? newId()
      : '${now.toRadixString(36)}_${seq++}';
  final known = <String>{
    for (final fact in existing) fact.text.replaceAll(RegExp(r'\s+'), ''),
  };
  final next = List<MemoryFact>.of(existing);
  for (final text in incoming) {
    final key = text.replaceAll(RegExp(r'\s+'), '');
    if (key.isEmpty || !known.add(key)) continue;
    next.add(MemoryFact(id: mintId(), text: text, createdAt: now));
  }
  while (next.length > maxFacts) {
    final auto = next.indexWhere((f) => !f.manual);
    if (auto < 0) break;
    next.removeAt(auto);
  }
  return next;
}

class MemoryStore {
  MemoryStore._();

  static File file({
    required Directory docs,
    required bool isGroup,
    required String ownerId,
  }) {
    final root = isGroup ? 'groups' : 'characters';
    return File(
      '${docs.path}${Platform.pathSeparator}$root'
      '${Platform.pathSeparator}$ownerId'
      '${Platform.pathSeparator}memory.json',
    );
  }

  static Future<List<MemoryFact>> load({
    required Directory docs,
    required bool isGroup,
    required String ownerId,
  }) async {
    if (ownerId.isEmpty || ownerId.contains('..') || ownerId.contains('/')) {
      return const [];
    }
    final target = file(docs: docs, isGroup: isGroup, ownerId: ownerId);
    if (!await target.exists()) return const [];
    try {
      final decoded = jsonDecode(await target.readAsString());
      if (decoded is! Map) return const [];
      final raw = decoded['facts'];
      if (raw is! List) return const [];
      final out = <MemoryFact>[];
      for (final item in raw) {
        if (item is Map) {
          final fact = MemoryFact.tryParse(Map<String, dynamic>.from(item));
          if (fact != null) out.add(fact);
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static Future<void> save({
    required Directory docs,
    required bool isGroup,
    required String ownerId,
    required List<MemoryFact> facts,
  }) async {
    if (ownerId.isEmpty || ownerId.contains('..') || ownerId.contains('/')) {
      return;
    }
    final target = file(docs: docs, isGroup: isGroup, ownerId: ownerId);
    if (facts.isEmpty) {
      if (await target.exists()) await target.delete();
      return;
    }
    await target.parent.create(recursive: true);
    await target.writeAsString(
      jsonEncode({
        'version': 1,
        'facts': [for (final fact in facts) fact.toJson()],
      }),
      flush: true,
    );
  }
}
