import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/html_plugins.dart';
import '../services/storage.dart';
import '../widgets/common.dart';

/// 聊天页插件（v0.50.0）：导入 zip / .ltp、启用停用、删除。
///
/// 插件只能挂 HTML 片段，不支持 inputActions / sidebar / TavoJS 这些能力。
class HtmlPluginsScreen extends StatefulWidget {
  const HtmlPluginsScreen({super.key});

  @override
  State<HtmlPluginsScreen> createState() => _HtmlPluginsScreenState();
}

class _HtmlPluginsScreenState extends State<HtmlPluginsScreen> {
  List<HtmlPlugin> _plugins = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!AppSettings.initialized) await AppSettings.init();
    if (!mounted) return;
    final items = await HtmlPluginStore.list();
    if (!mounted) return;
    setState(() => _plugins = items);
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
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
      final plugin = await HtmlPluginStore.importZipBytes(
        Uint8List.fromList(bytes),
      );
      await _load();
      _toast('已导入「${plugin.name}」，默认不启用');
    } catch (e) {
      _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggle(HtmlPlugin plugin, bool value) async {
    await HtmlPluginStore.setEnabled(plugin.id, value);
    await _load();
  }

  Future<void> _delete(HtmlPlugin plugin) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除插件'),
        content: Text('删除「${plugin.name}」？它的文件会一起删掉。'),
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
    await HtmlPluginStore.delete(plugin.id);
    await _load();
    _toast('已删除');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hint = TextStyle(
      fontSize: AppType.caption,
      height: 1.5,
      color: scheme.onSurfaceVariant,
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('聊天页插件'),
        actions: [
          IconButton(
            tooltip: '导入插件包',
            onPressed: _busy ? null : _import,
            icon: const Icon(Icons.file_download_outlined),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Text(
            '插件包根目录放 manifest.json，用 htmlFragments 声明 HTML 片段。'
            '支持 /chat/head/start、/chat/body/end 做状态栏或浮层，'
            '/messages/end?role=character&position=last 挂到气泡末尾。',
            style: hint,
          ),
          const SizedBox(height: 8),
          Text(
            '插件页面可用变量：--lt-inset-top-bar、--lt-inset-bottom-input、'
            '--lt-inset-top-safe、--lt-inset-bottom-safe，用来避开顶栏和输入框。',
            style: hint,
          ),
          const SizedBox(height: 4),
          Text(
            '只有「高级前端渲染」打开、且插件在这里启用时才会加载。'
            '插件脚本不受「气泡内 JavaScript」开关控制；每个片段单独一个 WebView，'
            '读不到应用文件、密钥和其他聊天。',
            style: hint,
          ),
          const SizedBox(height: 14),
          if (_plugins.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Column(
                children: [
                  Icon(Icons.extension_outlined,
                      size: 42, color: scheme.onSurfaceVariant),
                  const SizedBox(height: 12),
                  Text(
                    '还没有插件',
                    style: TextStyle(
                      fontSize: AppType.body,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '点右上角导入 .zip / .ltp',
                    style: TextStyle(
                      fontSize: AppType.caption,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            )
          else
            for (final plugin in _plugins) ...[
              Row(
                children: [
                  Icon(Icons.extension_outlined,
                      size: 20, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          plugin.name,
                          style: const TextStyle(
                            fontSize: AppType.body,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'v${plugin.version} · ${plugin.fragments.length} 个片段'
                          '${plugin.enabled ? ' · 已启用' : ' · 未启用'}',
                          style: TextStyle(
                            fontSize: AppType.caption,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: plugin.enabled,
                    onChanged: (v) => _toggle(plugin, v),
                  ),
                  IconButton(
                    tooltip: '删除',
                    icon: const Icon(Icons.delete_outline, size: 20),
                    onPressed: () => _delete(plugin),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(left: 30, bottom: 4),
                child: Text(
                  plugin.fragments
                      .map((f) => '${f.mount.surface} ← ${f.src}')
                      .join('\n'),
                  style: TextStyle(
                    fontSize: AppType.meta,
                    height: 1.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const Divider(height: 1),
            ],
        ],
      ),
    );
  }
}
