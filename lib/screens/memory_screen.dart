// 长期记忆页（v0.49.0）。看、改、删，也可以让模型从最近对话里抽几条。
import 'package:flutter/material.dart';

import '../models/chat_message.dart';
import '../services/api_client.dart';
import '../services/long_memory.dart';
import '../services/storage.dart';
import '../services/summarize.dart';
import '../widgets/common.dart';

class MemoryScreen extends StatefulWidget {
  const MemoryScreen({
    super.key,
    required this.isGroup,
    required this.ownerId,
    required this.title,
    required this.recent,
    required this.userName,
    required this.nameOf,
  });

  final bool isGroup;
  final String ownerId;
  final String title;
  final List<ChatMessage> recent;
  final String userName;
  final String Function(ChatMessage message) nameOf;

  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  List<MemoryFact>? _facts;
  var _busy = false;
  final _draft = TextEditingController();

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final facts = await MemoryStore.load(
      docs: Storage.docsDir,
      isGroup: widget.isGroup,
      ownerId: widget.ownerId,
    );
    if (!mounted) return;
    setState(() => _facts = facts);
  }

  Future<void> _save(List<MemoryFact> facts) async {
    await MemoryStore.save(
      docs: Storage.docsDir,
      isGroup: widget.isGroup,
      ownerId: widget.ownerId,
      facts: facts,
    );
    if (!mounted) return;
    setState(() => _facts = facts);
  }

  Future<void> _add() async {
    final text = _draft.text.trim();
    if (text.isEmpty) return;
    final facts = List<MemoryFact>.of(_facts ?? const []);
    facts.add(MemoryFact(
      id: DateTime.now().microsecondsSinceEpoch.toRadixString(36),
      text: text.length > 80 ? text.substring(0, 80) : text,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      manual: true,
    ));
    _draft.clear();
    await _save(facts);
  }

  Future<void> _edit(MemoryFact fact) async {
    final ctrl = TextEditingController(text: fact.text);
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('改这条记忆'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(hintText: '一句事实'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (text == null) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final facts = [
      for (final item in _facts ?? const <MemoryFact>[])
        item.id == fact.id
            ? MemoryFact(
                id: item.id,
                text: trimmed.length > 80 ? trimmed.substring(0, 80) : trimmed,
                createdAt: item.createdAt,
                manual: true,
              )
            : item,
    ];
    await _save(facts);
  }

  Future<void> _extract() async {
    final recent = widget.recent.where((m) => m.content.trim().isNotEmpty).toList();
    if (recent.isEmpty) {
      _toast('这段聊天里还没有可以记的内容');
      return;
    }
    if (!AppSettings.apiConfigured) {
      _toast('先配置模型服务，才能让模型帮你记');
      return;
    }
    final window = recent.length > 16 ? recent.sublist(recent.length - 16) : recent;
    final transcript = buildSummaryTranscript(
      early: window,
      userName: widget.userName,
      nameOf: widget.nameOf,
    );
    final prompt = buildMemoryExtractPrompt(
      existing: _facts ?? const [],
      transcript: transcript,
    );
    setState(() => _busy = true);
    final client = ApiClient();
    try {
      final raw = await client
          .summarize(
            baseUrl: AppSettings.baseUrl,
            apiKey: AppSettings.apiKey,
            model: AppSettings.model,
            system: prompt.system,
            user: prompt.user,
            temperature: 0.2,
            topP: AppSettings.topP,
            maxTokens: 400,
            sampling: AppSettings.activePreset.sampling,
          )
          .timeout(const Duration(seconds: 40));
      final lines = parseMemoryLines(raw);
      final merged = mergeMemoryFacts(_facts ?? const [], lines);
      await _save(merged);
      if (!mounted) return;
      _toast(lines.isEmpty ? '没有新的事实要记' : '记下了 ${lines.length} 条');
    } catch (e) {
      if (mounted) _toast('没记成：$e');
    } finally {
      client.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final facts = _facts;
    final where = widget.isGroup ? '这个群的目录里' : '这个角色的目录里';
    return Scaffold(
      appBar: AppBar(title: Text('${widget.title}的记忆')),
      body: facts == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                Text(
                  '这些事实存在这台手机上，$where。换一段聊天也还在，备份会一起带走。'
                  '早期摘要只压缩当前这段对话，不会代替这里的条目。',
                  style: TextStyle(
                    fontSize: AppType.caption,
                    height: 1.45,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _draft,
                        maxLength: 80,
                        decoration: const InputDecoration(
                          hintText: '自己写一条，例如：用户养了一只猫',
                          counterText: '',
                        ),
                        onSubmitted: (_) => _add(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: '添加',
                      onPressed: _add,
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _extract,
                  icon: _busy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.psychology_alt_outlined, size: 18),
                  label: const Text('从最近对话记下'),
                ),
                const SizedBox(height: 12),
                if (facts.isEmpty)
                  Text(
                    '还没有记忆。写一条，或让模型从最近的对话里抽。',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  )
                else
                  for (final fact in facts)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(fact.text),
                      subtitle: Text(
                        fact.manual ? '自己写的' : '从对话里记下的',
                        style: const TextStyle(fontSize: AppType.caption),
                      ),
                      onTap: () => _edit(fact),
                      trailing: IconButton(
                        tooltip: '删除',
                        onPressed: () => _save([
                          for (final item in facts)
                            if (item.id != fact.id) item,
                        ]),
                        icon: Icon(Icons.close, size: 18, color: scheme.onSurfaceVariant),
                      ),
                    ),
              ],
            ),
    );
  }
}
