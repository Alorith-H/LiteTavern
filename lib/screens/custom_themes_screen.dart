import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/custom_themes.dart';
import '../services/storage.dart';
import '../widgets/common.dart';

/// 自定义主题库（v0.50.0）：新建 / 编辑 / 删除 / 导入，CSS + 可选 JS。
///
/// 主题不会自动套到聊天上；在聊天页右上角菜单「自定义主题」里选择。
class CustomThemesScreen extends StatefulWidget {
  const CustomThemesScreen({super.key});

  @override
  State<CustomThemesScreen> createState() => _CustomThemesScreenState();
}

class _CustomThemesScreenState extends State<CustomThemesScreen> {
  List<CustomTheme> _themes = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!AppSettings.initialized) await AppSettings.init();
    if (!mounted) return;
    final items = await CustomThemeStore.list();
    if (!mounted) return;
    setState(() => _themes = items);
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _create() async {
    final created = await showDialog<CustomTheme>(
      context: context,
      builder: (_) => _ThemeEditDialog(
        initial: CustomTheme(
          id: CustomThemeStore.newThemeId(),
          name: '',
        ),
      ),
    );
    if (created == null) return;
    await CustomThemeStore.save(created);
    await _load();
    _toast('已添加「${created.name}」，去聊天菜单里套用');
  }

  Future<void> _edit(CustomTheme theme) async {
    final edited = await showDialog<CustomTheme>(
      context: context,
      builder: (_) => _ThemeEditDialog(initial: theme),
    );
    if (edited == null) return;
    await CustomThemeStore.save(edited);
    await _load();
    _toast('已保存「${edited.name}」');
  }

  Future<void> _delete(CustomTheme theme) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除主题'),
        content: Text('删除「${theme.name}」？已经套用它的聊天会回到默认外观。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await CustomThemeStore.delete(theme.id);
    await _load();
    _toast('已删除');
  }

  Future<void> _import() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['zip', 'ltp'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final bytes = result.files.first.bytes;
      if (bytes == null) {
        _toast('读不到文件内容，试试重新选一次');
        return;
      }
      final theme = await CustomThemeStore.importZipBytes(Uint8List.fromList(bytes));
      await _load();
      _toast('已导入「${theme.name}」');
    } catch (e) {
      _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('自定义主题'),
        actions: [
          IconButton(
            tooltip: '导入主题包',
            onPressed: _busy ? null : _import,
            icon: const Icon(Icons.file_download_outlined),
          ),
          IconButton(
            tooltip: '新建主题',
            onPressed: _create,
            icon: const Icon(Icons.add_outlined),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Text(
            '主题就是一段 CSS + 可选 JS。先在聊天页右上角菜单「自定义主题」里套到某段聊天，'
            '并打开「高级前端渲染」，CSS 才会注入气泡和插件页面。',
            style: TextStyle(
              fontSize: AppType.caption,
              height: 1.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          if (_themes.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Column(
                children: [
                  Icon(Icons.palette_outlined,
                      size: 42, color: scheme.onSurfaceVariant),
                  const SizedBox(height: 12),
                  Text(
                    '还没有自定义主题',
                    style: TextStyle(
                      fontSize: AppType.body,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '点右上角 + 新建，或导入含 custom.css 的 zip',
                    style: TextStyle(
                      fontSize: AppType.caption,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            )
          else
            for (final theme in _themes) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.palette_outlined,
                    color: scheme.onSurfaceVariant),
                title: Text(
                  theme.name,
                  style: const TextStyle(
                    fontSize: AppType.body,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                subtitle: Text(
                  '${theme.hasCss ? '${theme.customCss.length} 字 CSS' : '无 CSS'}'
                  '${theme.hasJs ? ' · 有 JS' : ' · 无 JS'}',
                  style: TextStyle(
                    fontSize: AppType.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                trailing: PopupMenuButton<String>(
                  tooltip: '更多',
                  onSelected: (value) {
                    if (value == 'edit') _edit(theme);
                    if (value == 'delete') _delete(theme);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('编辑')),
                    PopupMenuItem(value: 'delete', child: Text('删除')),
                  ],
                ),
                onTap: () => _edit(theme),
              ),
              const Divider(height: 1),
            ],
        ],
      ),
    );
  }
}

class _ThemeEditDialog extends StatefulWidget {
  const _ThemeEditDialog({required this.initial});

  final CustomTheme initial;

  @override
  State<_ThemeEditDialog> createState() => _ThemeEditDialogState();
}

class _ThemeEditDialogState extends State<_ThemeEditDialog> {
  late final TextEditingController _nameCtrl =
      TextEditingController(text: widget.initial.name);
  late final TextEditingController _cssCtrl =
      TextEditingController(text: widget.initial.customCss);
  late final TextEditingController _jsCtrl =
      TextEditingController(text: widget.initial.customJs);

  @override
  void dispose() {
    _nameCtrl.dispose();
    _cssCtrl.dispose();
    _jsCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) return;
    Navigator.pop(
      context,
      widget.initial.copyWith(
        name: name,
        customCss: _cssCtrl.text,
        customJs: _jsCtrl.text,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hint = TextStyle(
      fontSize: AppType.caption,
      height: 1.45,
      color: scheme.onSurfaceVariant,
    );
    return AlertDialog(
      title: Text(widget.initial.name.isEmpty ? '新建主题' : '编辑主题'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _nameCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '主题名',
                  hintText: '例如：夜雨霓虹',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _cssCtrl,
                minLines: 5,
                maxLines: 10,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'custom.css',
                  hintText: '.bubble { border-radius: 14px; }',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _jsCtrl,
                minLines: 3,
                maxLines: 8,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                decoration: const InputDecoration(
                  labelText: 'custom.js（可选）',
                  hintText: 'document.documentElement.style.setProperty(…)',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'CSS 只作用于气泡和插件里的 HTML，改不了原生顶栏、输入框和按钮。'
                'JS 要在设置里打开「高级前端渲染」和「主题脚本」才运行；'
                '它在独立页面里，读不到应用文件、密钥或其他聊天。',
                style: hint,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}

/// 聊天页「自定义主题」选择器：套用 / 清除这段聊天的主题。
///
/// 返回 true 表示绑定有变化，调用方需要重载主题与消息缓存。
Future<bool> showChatThemePicker(BuildContext context, String chatId) async {
  final themes = await CustomThemeStore.list();
  final current = await CustomThemeStore.themeIdForChat(chatId);
  if (!context.mounted) return false;
  const clearValue = '__lt_clear_theme__';
  final selected = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text(
              '这段聊天的自定义主题',
              style: const TextStyle(
                fontSize: AppType.body,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '只影响气泡和插件里的 HTML；默认外观不受影响。需要打开「高级前端渲染」。',
              style: TextStyle(
                fontSize: AppType.caption,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('不使用自定义主题'),
              subtitle: const Text('回到默认紫色外观'),
              trailing: current == null
                  ? Icon(Icons.check, color: scheme.primary, size: 20)
                  : null,
              onTap: () => Navigator.pop(ctx, clearValue),
            ),
            const Divider(height: 1),
            if (themes.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  '主题库是空的，先到「设置 → 外观与显示 → 自定义主题」新建一个。',
                  style: TextStyle(
                    fontSize: AppType.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final theme in themes)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(theme.name),
                  subtitle: Text(
                    '${theme.hasCss ? '有 CSS' : '无 CSS'}'
                    '${theme.hasJs ? ' · 有 JS' : ''}',
                  ),
                  trailing: current == theme.id
                      ? Icon(Icons.check, color: scheme.primary, size: 20)
                      : null,
                  onTap: () => Navigator.pop(ctx, theme.id),
                ),
          ],
        ),
      );
    },
  );
  if (selected == null) return false;
  if (selected == clearValue) {
    await CustomThemeStore.bindChat(chatId, null);
    return true;
  }
  await CustomThemeStore.bindChat(chatId, selected);
  return true;
}
