// 回收站底部弹层（v0.48.0）。
//
// 只负责把一批批已删除的内容列出来。还原和彻底删除由调用方完成，
// 这样聊天页可以改内存里的消息，聊天列表可以重建被删掉的会话文件。
import 'package:flutter/material.dart';

import '../services/message_trash.dart';
import 'common.dart';

Future<void> showMessageTrashSheet({
  required BuildContext context,
  required Future<List<TrashBatch>> Function() load,
  required Future<void> Function(TrashBatch batch) onRestore,
  required Future<void> Function(TrashBatch batch) onPurge,
  String title = '回收站',
  String emptyHint = '回收站是空的。删掉的消息会在这里留 30 天。',
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => MessageTrashSheet(
      load: load,
      onRestore: onRestore,
      onPurge: onPurge,
      title: title,
      emptyHint: emptyHint,
    ),
  );
}

class MessageTrashSheet extends StatefulWidget {
  const MessageTrashSheet({
    super.key,
    required this.load,
    required this.onRestore,
    required this.onPurge,
    required this.title,
    required this.emptyHint,
  });

  final Future<List<TrashBatch>> Function() load;
  final Future<void> Function(TrashBatch batch) onRestore;
  final Future<void> Function(TrashBatch batch) onPurge;
  final String title;
  final String emptyHint;

  @override
  State<MessageTrashSheet> createState() => _MessageTrashSheetState();
}

class _MessageTrashSheetState extends State<MessageTrashSheet> {
  List<TrashBatch>? _batches;
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final batches = await widget.load();
    if (!mounted) return;
    setState(() => _batches = batches);
  }

  Future<void> _restore(TrashBatch batch) async {
    setState(() => _busyId = batch.id);
    try {
      await widget.onRestore(batch);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('还原失败：$e')),
        );
      }
    }
    if (!mounted) return;
    setState(() => _busyId = null);
    await _reload();
  }

  Future<void> _purge(TrashBatch batch) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('彻底删除？'),
        content: const Text('从回收站删掉之后就不能还原了。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('彻底删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyId = batch.id);
    try {
      await widget.onPurge(batch);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('删除失败：$e')),
        );
      }
    }
    if (!mounted) return;
    setState(() => _busyId = null);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final batches = _batches;
    final height = MediaQuery.sizeOf(context).height * 0.62;
    return SafeArea(
      child: SizedBox(
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Text(
                batches == null
                    ? widget.title
                    : '${widget.title}（${batches.length}）',
                style: const TextStyle(
                  fontSize: AppType.section,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                '还原会放回原来的位置。清空前的内容还原时，会换回整段对话。',
                style: TextStyle(
                  fontSize: AppType.caption,
                  height: 1.4,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            Expanded(
              child: batches == null
                  ? const Center(child: CircularProgressIndicator())
                  : batches.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              widget.emptyHint,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: AppType.body,
                                height: 1.45,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : ListView.separated(
                          itemCount: batches.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final batch = batches[i];
                            final busy = _busyId != null;
                            return ListTile(
                              title: Text(
                                batch.kind == TrashKind.chat
                                    ? batch.chatName
                                    : batch.kindLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${_fmtTime(batch.deletedAt)} · ${batch.preview}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: AppType.caption),
                              ),
                              trailing: busy
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        TextButton(
                                          onPressed: () => _restore(batch),
                                          child: const Text('还原'),
                                        ),
                                        IconButton(
                                          tooltip: '彻底删除',
                                          onPressed: () => _purge(batch),
                                          icon: Icon(
                                            Icons.delete_outline,
                                            color: scheme.error,
                                          ),
                                        ),
                                      ],
                                    ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

String _fmtTime(int ms) {
  if (ms <= 0) return '更早';
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  String p2(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${p2(t.month)}-${p2(t.day)} ${p2(t.hour)}:${p2(t.minute)}';
}
