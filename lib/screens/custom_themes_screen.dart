import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/custom_themes.dart';
import '../services/file_pick.dart';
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
    final created = await showDialog<ThemeEditResult>(
      context: context,
      builder: (_) => _ThemeEditDialog(
        initial: CustomTheme(id: CustomThemeStore.newThemeId(), name: ''),
      ),
    );
    if (created == null) return;
    await CustomThemeStore.save(
      created.theme,
      backgroundBytes: created.backgroundBytes,
    );
    await _load();
    _toast('已添加「${created.theme.name}」，去聊天菜单里套用');
  }

  Future<void> _edit(CustomTheme theme) async {
    if (theme.isBuiltIn) {
      await _copy(theme);
      return;
    }
    final edited = await showDialog<ThemeEditResult>(
      context: context,
      builder: (_) => _ThemeEditDialog(initial: theme),
    );
    if (edited == null) return;
    await CustomThemeStore.save(
      edited.theme,
      backgroundBytes: edited.backgroundBytes,
    );
    await _load();
    _toast('已保存「${edited.theme.name}」');
  }

  /// 内置 / 用户主题都可以复制；新 id 是普通用户主题，背景资源一起复制。
  Future<void> _copy(CustomTheme theme) async {
    final copy = theme.copyWith(
      id: CustomThemeStore.newThemeId(),
      name: '${theme.name}（副本）',
      builtIn: false,
    );
    final created = await showDialog<ThemeEditResult>(
      context: context,
      builder: (_) =>
          _ThemeEditDialog(initial: copy, backgroundSourceId: theme.id),
    );
    if (created == null) return;
    await CustomThemeStore.copyTheme(
      theme,
      id: created.theme.id,
      name: created.theme.name,
    );
    await CustomThemeStore.save(
      created.theme,
      backgroundBytes: created.backgroundBytes,
    );
    await _load();
    _toast('已复制为「${created.theme.name}」，可以继续编辑');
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
      final theme = await CustomThemeStore.importZipBytes(
        Uint8List.fromList(bytes),
      );
      await _load();
      _toast('已导入「${theme.name}」');
    } catch (e) {
      _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _themeTile(CustomTheme theme, ColorScheme scheme) {
    final builtIn = theme.isBuiltIn;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        builtIn ? Icons.auto_awesome_outlined : Icons.palette_outlined,
        color: scheme.onSurfaceVariant,
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              theme.name,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: AppType.body,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (builtIn) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '预设',
                style: TextStyle(
                  fontSize: 10,
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
      subtitle: Text(
        builtIn
            ? '内置 · 主题 CSS 绘制气泡与背景 · 不可删除，可复制后编辑'
            : '${theme.hasCss ? '${theme.customCss.length} 字 CSS' : '无 CSS'}'
                  '${theme.hasJs ? ' · 有 JS' : ' · 无 JS'}'
                  '${theme.hasBackground ? ' · 有背景' : ''}',
        style: TextStyle(
          fontSize: AppType.caption,
          color: scheme.onSurfaceVariant,
        ),
      ),
      trailing: PopupMenuButton<String>(
        tooltip: '更多',
        onSelected: (value) {
          if (value == 'edit') _edit(theme);
          if (value == 'copy') _copy(theme);
          if (value == 'delete') _delete(theme);
        },
        itemBuilder: (_) => [
          if (builtIn)
            const PopupMenuItem(value: 'copy', child: Text('复制为我的主题'))
          else ...[
            const PopupMenuItem(value: 'edit', child: Text('编辑')),
            const PopupMenuItem(value: 'copy', child: Text('复制为主题')),
            const PopupMenuItem(value: 'delete', child: Text('删除')),
          ],
        ],
      ),
      onTap: () => _edit(theme),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final presets = _themes.where((t) => t.isBuiltIn).toList(growable: false);
    final users = _themes.where((t) => !t.isBuiltIn).toList(growable: false);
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
            '主题就是一段 CSS + 可选 JS + 可选聊天背景图。先在聊天页右上角菜单「自定义主题」里套到某段聊天，'
            '并打开「高级前端渲染」，主题才会绘制 HTML / 纯文本气泡并替换聊天背景。',
            style: TextStyle(
              fontSize: AppType.caption,
              height: 1.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          if (presets.isNotEmpty) ...[
            Text(
              '预设（内置）',
              style: TextStyle(
                fontSize: AppType.caption,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 2),
            for (final theme in presets) ...[
              _themeTile(theme, scheme),
              const Divider(height: 1),
            ],
            const SizedBox(height: 14),
          ],
          if (users.isNotEmpty) ...[
            Text(
              '我的主题',
              style: TextStyle(
                fontSize: AppType.caption,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 2),
            for (final theme in users) ...[
              _themeTile(theme, scheme),
              const Divider(height: 1),
            ],
          ] else if (presets.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Column(
                children: [
                  Icon(
                    Icons.palette_outlined,
                    size: 42,
                    color: scheme.onSurfaceVariant,
                  ),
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
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                '还没有自己的主题。点右上角 + 新建，或导入含 custom.css 的 zip。',
                style: TextStyle(
                  fontSize: AppType.caption,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 编辑对话框的返回值：主题字段 + 新选的背景图片字节。
class ThemeEditResult {
  const ThemeEditResult({required this.theme, this.backgroundBytes});

  final CustomTheme theme;
  final Uint8List? backgroundBytes;
}

class _ThemeEditDialog extends StatefulWidget {
  const _ThemeEditDialog({required this.initial, this.backgroundSourceId});

  final CustomTheme initial;

  /// 复制主题时，背景缩略图仍从源主题资源目录读取。
  final String? backgroundSourceId;

  @override
  State<_ThemeEditDialog> createState() => _ThemeEditDialogState();
}

class _ThemeEditDialogState extends State<_ThemeEditDialog> {
  late final TextEditingController _nameCtrl = TextEditingController(
    text: widget.initial.name,
  );
  late final TextEditingController _cssCtrl = TextEditingController(
    text: widget.initial.customCss,
  );
  late final TextEditingController _jsCtrl = TextEditingController(
    text: widget.initial.customJs,
  );

  late String? _backgroundName = widget.initial.hasBackground
      ? widget.initial.background
      : null;
  Uint8List? _backgroundBytes;

  @override
  void initState() {
    super.initState();
    _loadExistingBackground();
  }

  Future<void> _loadExistingBackground() async {
    if (!widget.initial.hasBackground) return;
    final sourceId = widget.backgroundSourceId ?? widget.initial.id;
    final bytes = await CustomThemeStore.readAssetBytes(
      sourceId,
      widget.initial.background,
    );
    if (!mounted || bytes == null) return;
    setState(() => _backgroundBytes = bytes);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _cssCtrl.dispose();
    _jsCtrl.dispose();
    super.dispose();
  }

  String _extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return 'png';
    final ext = name.substring(dot + 1).toLowerCase();
    return CustomThemeStore.backgroundExtensions.contains(ext) ? ext : 'png';
  }

  Future<void> _pickBackground() async {
    final result = await pickFilesWithExtensions(
      CustomThemeStore.backgroundExtensions,
    );
    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    Uint8List? bytes = file.bytes;
    if (bytes == null && file.path != null) {
      try {
        bytes = await File(file.path!).readAsBytes();
      } catch (_) {
        bytes = null;
      }
    }
    if (bytes == null) return;
    if (bytes.length > CustomThemeStore.maxSingleFileBytes) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('背景图太大，请选择 8MB 以内的图片')));
      return;
    }
    if (!mounted) return;
    setState(() {
      _backgroundName = 'background.${_extensionOf(file.name)}';
      _backgroundBytes = bytes;
    });
  }

  void _clearBackground() {
    setState(() {
      _backgroundName = null;
      _backgroundBytes = null;
    });
  }

  void _save() {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) return;
    Navigator.pop(
      context,
      ThemeEditResult(
        theme: widget.initial.copyWith(
          name: name,
          customCss: _cssCtrl.text,
          customJs: _jsCtrl.text,
          background: _backgroundName,
        ),
        backgroundBytes: _backgroundBytes,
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
                  hintText: '.lt-message { border-radius: 14px; }',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Text(
                    '聊天背景',
                    style: TextStyle(
                      fontSize: AppType.body,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _pickBackground,
                    icon: const Icon(Icons.image_outlined, size: 18),
                    label: Text(_backgroundName == null ? '选择图片' : '更换'),
                  ),
                  if (_backgroundName != null)
                    TextButton(
                      onPressed: _clearBackground,
                      child: const Text('清除'),
                    ),
                ],
              ),
              if (_backgroundBytes != null)
                Container(
                  width: double.infinity,
                  height: 104,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Image.memory(
                    _backgroundBytes!,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Center(
                      child: Icon(
                        Icons.broken_image_outlined,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else if (_backgroundName != null)
                Text('已设置：${_backgroundName!}', style: hint)
              else
                Text(
                  '未设置背景图。也可在 CSS 里用 url(background.png) / '
                  'url(assets/...) 引用主题包内图片。',
                  style: hint,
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
                'CSS 作用于 HTML 气泡、聊天背景和插件里的 HTML，改不了原生顶栏、输入框和按钮。'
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

/// 聊天页外观选择器：背景 / 气泡 / 富文本 / 可选控件可独立设置。
///
/// 返回 true 表示绑定有变化，调用方需要重载主题与消息缓存。
Future<bool> showChatThemePicker(BuildContext context, String chatId) async {
  final themes = await CustomThemeStore.list();
  final override = await CustomThemeStore.partsOverrideForChat(chatId);
  final effective = await CustomThemeStore.resolveForChat(chatId);
  final scenes = themes
      .where((t) => t.id.startsWith('builtin_bg_') || t.hasBackground)
      .toList(growable: true);
  final bubblePresets = themes
      .where(
        (t) =>
            t.id == 'builtin_fresh' ||
            t.id == 'builtin_novel' ||
            t.id == 'builtin_highlight' ||
            (!t.id.startsWith('builtin_bg_') && t.hasCss && !t.hasBackground),
      )
      .toList(growable: false);
  final richTextPresets = themes
      .where((t) => t.hasRichTextCss)
      .toList(growable: false);
  final chromePresets = themes
      .where((t) => t.hasChromeCss)
      .toList(growable: false);
  final hasChromePresets = chromePresets.isNotEmpty;
  if (!context.mounted) return false;

  var changed = false;
  var currentBg = effective.backgroundId;
  var explicitNone = override != null && override.isEmpty;
  final selected = await showModalBottomSheet<_AppearancePick>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setLocal) {
          final scheme = Theme.of(ctx).colorScheme;
          final currentBubbles = effective.bubblesId;
          final currentRichText = effective.richTextId;
          final currentChrome = effective.chromeId;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '这段聊天的外观',
                      style: TextStyle(
                        fontSize: AppType.body,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      hasChromePresets
                          ? '背景、气泡、富文本和其它控件可以分开选，像换壁纸一样。未选的件用应用默认（背景默认图书馆）。'
                          : '背景、气泡和富文本可以分开选，像换壁纸一样。未选的件用应用默认（背景默认图书馆）。',
                      style: TextStyle(
                        fontSize: AppType.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('不使用自定义主题'),
                      subtitle: Text(
                        hasChromePresets
                            ? '不用主题背景、气泡、富文本和控件，回到原来的外观'
                            : '不用主题背景、气泡和富文本，回到原来的外观',
                      ),
                      trailing: explicitNone
                          ? Icon(Icons.check, color: scheme.primary, size: 20)
                          : null,
                      onTap: () =>
                          Navigator.pop(ctx, const _AppearancePick.clearAll()),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.only(top: 14, bottom: 8),
                      child: Text(
                        '背景',
                        style: TextStyle(
                          fontSize: AppType.caption,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: scenes.length + 1,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            childAspectRatio: 0.85,
                          ),
                      itemBuilder: (context, i) {
                        if (i == scenes.length) {
                          return _UploadBackgroundTile(
                            onTap: () async {
                              final uploaded =
                                  await _uploadBackgroundFromAlbum();
                              if (uploaded == null || !ctx.mounted) return;
                              await CustomThemeStore.setChatPart(
                                chatId,
                                backgroundId: uploaded.id,
                              );
                              changed = true;
                              setLocal(() {
                                scenes.removeWhere(
                                  (theme) => theme.id == uploaded.id,
                                );
                                scenes.add(uploaded);
                                currentBg = uploaded.id;
                                explicitNone = false;
                              });
                            },
                          );
                        }
                        final theme = scenes[i];
                        final selectedBg =
                            !explicitNone && currentBg == theme.id;
                        return _BackgroundThumb(
                          theme: theme,
                          selected: selectedBg,
                          onTap: () => Navigator.pop(
                            ctx,
                            _AppearancePick.background(theme.id),
                          ),
                          onLongPress: theme.isBuiltIn
                              ? null
                              : () async {
                                  if (!await _confirmDeleteBackground(
                                    ctx,
                                    theme,
                                  )) {
                                    return;
                                  }
                                  await CustomThemeStore.delete(theme.id);
                                  _clearDeletedBackgroundSetting(theme.id);
                                  if (!ctx.mounted) return;
                                  var next = currentBg;
                                  if (next == theme.id) {
                                    await CustomThemeStore.setChatPart(
                                      chatId,
                                      backgroundId:
                                          CustomThemeStore.defaultChatThemeId,
                                    );
                                    next = CustomThemeStore.defaultChatThemeId;
                                    changed = true;
                                  }
                                  setLocal(() {
                                    scenes.removeWhere(
                                      (item) => item.id == theme.id,
                                    );
                                    currentBg = next;
                                  });
                                },
                        );
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 16, bottom: 4),
                      child: Text(
                        '气泡',
                        style: TextStyle(
                          fontSize: AppType.caption,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('跟随背景 / 默认'),
                      subtitle: const Text('场景背景用半透明气泡；否则用应用默认'),
                      trailing: !explicitNone && currentBubbles == null
                          ? Icon(Icons.check, color: scheme.primary, size: 20)
                          : null,
                      onTap: () => Navigator.pop(
                        ctx,
                        const _AppearancePick.bubbles(null),
                      ),
                    ),
                    for (final theme in bubblePresets)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(theme.name),
                        subtitle: Text(
                          theme.isBuiltIn ? '预设气泡样式' : '我的气泡 CSS',
                          style: TextStyle(
                            fontSize: AppType.caption,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: !explicitNone && currentBubbles == theme.id
                            ? Icon(Icons.check, color: scheme.primary, size: 20)
                            : null,
                        onTap: () => Navigator.pop(
                          ctx,
                          _AppearancePick.bubbles(theme.id),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(top: 16, bottom: 4),
                      child: Text(
                        '富文本',
                        style: TextStyle(
                          fontSize: AppType.caption,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('默认富文本 / 跟随默认'),
                      subtitle: const Text('使用应用默认的富文本样式'),
                      trailing: !explicitNone && currentRichText == null
                          ? Icon(Icons.check, color: scheme.primary, size: 20)
                          : null,
                      onTap: () => Navigator.pop(
                        ctx,
                        const _AppearancePick.richText(null),
                      ),
                    ),
                    for (final theme in richTextPresets)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(theme.name),
                        subtitle: Text(
                          theme.isBuiltIn ? '预设富文本样式' : '我的富文本 CSS',
                          style: TextStyle(
                            fontSize: AppType.caption,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: !explicitNone && currentRichText == theme.id
                            ? Icon(Icons.check, color: scheme.primary, size: 20)
                            : null,
                        onTap: () => Navigator.pop(
                          ctx,
                          _AppearancePick.richText(theme.id),
                        ),
                      ),
                    if (hasChromePresets) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 16, bottom: 4),
                        child: Text(
                          '其它控件',
                          style: TextStyle(
                            fontSize: AppType.caption,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('跟随默认 / 不使用控件皮肤'),
                        subtitle: const Text('使用应用默认的控件样式'),
                        trailing: !explicitNone && currentChrome == null
                            ? Icon(Icons.check, color: scheme.primary, size: 20)
                            : null,
                        onTap: () => Navigator.pop(
                          ctx,
                          const _AppearancePick.chrome(null),
                        ),
                      ),
                      for (final theme in chromePresets)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(theme.name),
                          subtitle: Text(
                            theme.isBuiltIn ? '预设控件样式' : '我的控件 CSS',
                            style: TextStyle(
                              fontSize: AppType.caption,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          trailing: !explicitNone && currentChrome == theme.id
                              ? Icon(
                                  Icons.check,
                                  color: scheme.primary,
                                  size: 20,
                                )
                              : null,
                          onTap: () => Navigator.pop(
                            ctx,
                            _AppearancePick.chrome(theme.id),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );
  if (selected == null) return changed;
  if (selected.clearAll) {
    await CustomThemeStore.bindChat(chatId, CustomThemeStore.noThemeId);
    return true;
  }
  if (selected.backgroundId != null) {
    await CustomThemeStore.setChatPart(
      chatId,
      backgroundId: selected.backgroundId,
    );
    return true;
  }
  if (selected.bubblesId != null || selected.hasBubblesField) {
    await CustomThemeStore.setChatPart(
      chatId,
      bubblesId: selected.bubblesId,
      clearBubbles: selected.bubblesId == null,
    );
    return true;
  }
  if (selected.richTextId != null || selected.hasRichTextField) {
    await CustomThemeStore.setChatPart(
      chatId,
      richTextId: selected.richTextId,
      clearRichText: selected.richTextId == null,
    );
    return true;
  }
  if (selected.chromeId != null || selected.hasChromeField) {
    await CustomThemeStore.setChatPart(
      chatId,
      chromeId: selected.chromeId,
      clearChrome: selected.chromeId == null,
    );
    return true;
  }
  return false;
}

class _AppearancePick {
  const _AppearancePick._({
    this.backgroundId,
    this.bubblesId,
    this.richTextId,
    this.chromeId,
    this.clearAll = false,
    this.hasBubblesField = false,
    this.hasRichTextField = false,
    this.hasChromeField = false,
  });

  const _AppearancePick.clearAll() : this._(clearAll: true);

  const _AppearancePick.background(String id) : this._(backgroundId: id);

  const _AppearancePick.bubbles(String? id)
    : this._(bubblesId: id, hasBubblesField: true);

  const _AppearancePick.richText(String? id)
    : this._(richTextId: id, hasRichTextField: true);

  const _AppearancePick.chrome(String? id)
    : this._(chromeId: id, hasChromeField: true);

  final String? backgroundId;
  final String? bubblesId;
  final String? richTextId;
  final String? chromeId;
  final bool clearAll;
  final bool hasBubblesField;
  final bool hasRichTextField;
  final bool hasChromeField;
}

class _ThemeThumb extends StatelessWidget {
  const _ThemeThumb({required this.theme});

  final CustomTheme theme;

  @override
  Widget build(BuildContext context) {
    final asset = theme.bundledAsset;
    if (asset != null && asset.trim().isNotEmpty) {
      return Image.asset(asset, fit: BoxFit.cover);
    }
    // 用户上传的背景只落在主题资源目录里，没有 bundledAsset；从磁盘直接
    // 预览。文件缺失 / 路径不安全时 helper 返回 null，回落到占位图标。
    final file = CustomThemeStore.backgroundImageFile(theme);
    if (file != null) {
      return Image.file(
        file,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => _placeholder(context),
      );
    }
    return _placeholder(context);
  }

  Widget _placeholder(BuildContext context) => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: const Center(child: Icon(Icons.image_outlined, size: 28)),
  );
}

/// 从相册挑一张图，写进用户主题目录；取消 / 失败返回 null。
Future<CustomTheme?> _uploadBackgroundFromAlbum() async {
  final picked = await FilePicker.platform.pickFiles(
    type: FileType.image,
    withData: false,
  );
  final file = picked?.files.single;
  final path = file?.path;
  if (path == null || path.trim().isEmpty) return null;
  final bytes = await File(path).readAsBytes();
  if (bytes.isEmpty) return null;
  return CustomThemeStore.saveUploadedBackground(
    bytes: bytes,
    fileName: file!.name,
  );
}

/// 删除用户背景后，把仍指向它的应用默认 / 首页壁纸改回各自默认。
void _clearDeletedBackgroundSetting(String id) {
  if (AppSettings.defaultBackgroundId == id) {
    AppSettings.defaultBackgroundId = AppSettings.kDefaultBackgroundId;
  }
  if (AppSettings.homeBackgroundId == id) {
    AppSettings.homeBackgroundId = AppSettings.kDefaultHomeBackgroundId;
  }
}

/// 删除用户上传背景前的确认；内置预设永远返回 false。
Future<bool> _confirmDeleteBackground(
  BuildContext context,
  CustomTheme theme,
) async {
  if (theme.isBuiltIn) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('删除背景'),
      content: Text('删除「${theme.name}」？删除后：聊天默认回图书馆，首页回教室。'),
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
  return ok == true;
}

/// 网格最后一格：上传背景动作，不是场景照片。
class _UploadBackgroundTile extends StatelessWidget {
  const _UploadBackgroundTile({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(_BackgroundThumb._radius),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(_BackgroundThumb._radius),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.add_photo_alternate_outlined,
              size: 28,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 6),
            Text(
              '上传背景',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 三处背景选择网格共用的缩略图，避免「聊天背景 / 应用默认 / 首页壁纸」
/// 各自漂移：选中 = 3dp primary 圆角环 + 右上角 primary 圆底对勾；
/// 未选中只有 1dp 发丝线，不留下像选中一样的粗描边。
class _BackgroundThumb extends StatelessWidget {
  const _BackgroundThumb({
    required this.theme,
    required this.selected,
    required this.onTap,
    this.onLongPress,
  });

  /// 选中环厚度：3dp，明显粗于未选中的 1dp 发丝线。
  static const double selectedRingWidth = 3;
  static const double _radius = 12;

  final CustomTheme theme;
  final bool selected;
  final VoidCallback onTap;

  /// 仅用户上传的背景可长按删除；内置预设传 null。
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(_radius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(_radius),
            child: Stack(
              fit: StackFit.expand,
              children: [
                _ThemeThumb(theme: theme),
                Positioned(
                  left: 6,
                  right: 6,
                  bottom: 6,
                  child: Text(
                    theme.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                      shadows: [Shadow(blurRadius: 6, color: Colors.black54)],
                    ),
                  ),
                ),
                if (selected)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Container(
                      width: 24,
                      height: 24,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        shape: BoxShape.circle,
                        boxShadow: const [
                          BoxShadow(color: Colors.black38, blurRadius: 4),
                        ],
                      ),
                      child: Icon(
                        Icons.check,
                        size: 15,
                        color: scheme.onPrimary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // 环画在不透明缩略图之上，保证 3dp primary 环不会被图片盖住。
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(_radius),
                border: Border.all(
                  color: selected ? scheme.primary : scheme.outlineVariant,
                  width: selected ? selectedRingWidth : 1,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 应用默认外观（背景 / 气泡 / 富文本 / 可选控件）。
Future<void> showAppDefaultAppearancePicker(BuildContext context) async {
  final themes = await CustomThemeStore.list();
  final scenes = themes
      .where((t) => t.id.startsWith('builtin_bg_') || t.hasBackground)
      .toList(growable: true);
  final bubblePresets = themes
      .where(
        (t) =>
            t.id == 'builtin_fresh' ||
            t.id == 'builtin_novel' ||
            t.id == 'builtin_highlight',
      )
      .toList(growable: false);
  final richTextPresets = themes
      .where((t) => t.hasRichTextCss)
      .toList(growable: false);
  final chromePresets = themes
      .where((t) => t.hasChromeCss)
      .toList(growable: false);
  final hasChromePresets = chromePresets.isNotEmpty;
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return SafeArea(
        child: StatefulBuilder(
          builder: (ctx, setLocal) {
            var bg = AppSettings.defaultBackgroundId;
            final bub = AppSettings.defaultBubblesId;
            final rich = AppSettings.defaultRichTextId;
            final chrome = AppSettings.defaultChromeId;
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '默认外观',
                      style: TextStyle(
                        fontSize: AppType.body,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      hasChromePresets
                          ? '新聊天和没有单独覆盖的聊天会用这里的背景、气泡、富文本和其它控件。'
                          : '新聊天和没有单独覆盖的聊天会用这里的背景、气泡和富文本。',
                      style: TextStyle(
                        fontSize: AppType.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 14, bottom: 8),
                      child: Text(
                        '默认背景',
                        style: TextStyle(
                          fontSize: AppType.caption,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: scenes.length + 1,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            childAspectRatio: 0.85,
                          ),
                      itemBuilder: (context, i) {
                        if (i == scenes.length) {
                          return _UploadBackgroundTile(
                            onTap: () async {
                              final uploaded =
                                  await _uploadBackgroundFromAlbum();
                              if (uploaded == null || !ctx.mounted) return;
                              AppSettings.defaultBackgroundId = uploaded.id;
                              setLocal(() {
                                scenes.removeWhere(
                                  (theme) => theme.id == uploaded.id,
                                );
                                scenes.add(uploaded);
                                bg = uploaded.id;
                              });
                            },
                          );
                        }
                        final theme = scenes[i];
                        final selected = bg == theme.id;
                        return _BackgroundThumb(
                          theme: theme,
                          selected: selected,
                          onTap: () {
                            AppSettings.defaultBackgroundId = theme.id;
                            setLocal(() => bg = theme.id);
                          },
                          onLongPress: theme.isBuiltIn
                              ? null
                              : () async {
                                  if (!await _confirmDeleteBackground(
                                    ctx,
                                    theme,
                                  )) {
                                    return;
                                  }
                                  await CustomThemeStore.delete(theme.id);
                                  _clearDeletedBackgroundSetting(theme.id);
                                  if (!ctx.mounted) return;
                                  var next = bg;
                                  if (next == theme.id) {
                                    next = AppSettings.kDefaultBackgroundId;
                                    AppSettings.defaultBackgroundId = next;
                                  }
                                  setLocal(() {
                                    scenes.removeWhere(
                                      (item) => item.id == theme.id,
                                    );
                                    bg = next;
                                  });
                                },
                        );
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 16, bottom: 4),
                      child: Text(
                        '默认气泡',
                        style: TextStyle(
                          fontSize: AppType.caption,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('跟随背景 / 场景半透明'),
                      trailing: bub == null
                          ? Icon(Icons.check, color: scheme.primary, size: 20)
                          : null,
                      onTap: () {
                        AppSettings.defaultBubblesId = null;
                        setLocal(() {});
                      },
                    ),
                    for (final theme in bubblePresets)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(theme.name),
                        trailing: bub == theme.id
                            ? Icon(Icons.check, color: scheme.primary, size: 20)
                            : null,
                        onTap: () {
                          AppSettings.defaultBubblesId = theme.id;
                          setLocal(() {});
                        },
                      ),
                    Padding(
                      padding: const EdgeInsets.only(top: 16, bottom: 4),
                      child: Text(
                        '默认富文本',
                        style: TextStyle(
                          fontSize: AppType.caption,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('内置默认富文本'),
                      subtitle: const Text('使用 App 自带的富文本样式'),
                      trailing: rich == null
                          ? Icon(Icons.check, color: scheme.primary, size: 20)
                          : null,
                      onTap: () {
                        AppSettings.defaultRichTextId = null;
                        setLocal(() {});
                      },
                    ),
                    for (final theme in richTextPresets)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(theme.name),
                        subtitle: Text(
                          theme.isBuiltIn ? '预设富文本样式' : '我的富文本 CSS',
                          style: TextStyle(
                            fontSize: AppType.caption,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: rich == theme.id
                            ? Icon(Icons.check, color: scheme.primary, size: 20)
                            : null,
                        onTap: () {
                          AppSettings.defaultRichTextId = theme.id;
                          setLocal(() {});
                        },
                      ),
                    if (hasChromePresets) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 16, bottom: 4),
                        child: Text(
                          '默认其它控件',
                          style: TextStyle(
                            fontSize: AppType.caption,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('不使用控件皮肤'),
                        subtitle: const Text('使用 App 自带的顶栏和输入栏样式'),
                        trailing: chrome == null
                            ? Icon(Icons.check, color: scheme.primary, size: 20)
                            : null,
                        onTap: () {
                          AppSettings.defaultChromeId = null;
                          setLocal(() {});
                        },
                      ),
                      for (final theme in chromePresets)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(theme.name),
                          subtitle: Text(
                            theme.isBuiltIn ? '预设控件样式' : '我的控件 CSS',
                            style: TextStyle(
                              fontSize: AppType.caption,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          trailing: chrome == theme.id
                              ? Icon(
                                  Icons.check,
                                  color: scheme.primary,
                                  size: 20,
                                )
                              : null,
                          onTap: () {
                            AppSettings.defaultChromeId = theme.id;
                            setLocal(() {});
                          },
                        ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      );
    },
  );
}

/// 首页壁纸选择（与聊天背景独立）。
Future<void> showHomeWallpaperPicker(BuildContext context) async {
  final themes = await CustomThemeStore.list();
  final scenes = themes
      .where((t) => t.id.startsWith('builtin_bg_') || t.hasBackground)
      .toList(growable: true);
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return SafeArea(
        child: StatefulBuilder(
          builder: (ctx, setLocal) {
            var current = AppSettings.homeBackgroundId;
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '首页壁纸',
                    style: TextStyle(
                      fontSize: AppType.body,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '高级前端渲染打开时，首页会铺这张图。默认教室。',
                    style: TextStyle(
                      fontSize: AppType.caption,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: scenes.length + 1,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 8,
                          crossAxisSpacing: 8,
                          childAspectRatio: 0.85,
                        ),
                    itemBuilder: (context, i) {
                      if (i == scenes.length) {
                        return _UploadBackgroundTile(
                          onTap: () async {
                            final uploaded = await _uploadBackgroundFromAlbum();
                            if (uploaded == null || !ctx.mounted) return;
                            AppSettings.homeBackgroundId = uploaded.id;
                            setLocal(() {
                              scenes.removeWhere(
                                (theme) => theme.id == uploaded.id,
                              );
                              scenes.add(uploaded);
                              current = uploaded.id;
                            });
                          },
                        );
                      }
                      final theme = scenes[i];
                      final selected = current == theme.id;
                      return _BackgroundThumb(
                        theme: theme,
                        selected: selected,
                        onTap: () {
                          AppSettings.homeBackgroundId = theme.id;
                          setLocal(() => current = theme.id);
                        },
                        onLongPress: theme.isBuiltIn
                            ? null
                            : () async {
                                if (!await _confirmDeleteBackground(
                                  ctx,
                                  theme,
                                )) {
                                  return;
                                }
                                await CustomThemeStore.delete(theme.id);
                                _clearDeletedBackgroundSetting(theme.id);
                                if (!ctx.mounted) return;
                                var next = current;
                                if (next == theme.id) {
                                  next = AppSettings.kDefaultHomeBackgroundId;
                                  AppSettings.homeBackgroundId = next;
                                }
                                setLocal(() {
                                  scenes.removeWhere(
                                    (item) => item.id == theme.id,
                                  );
                                  current = next;
                                });
                              },
                      );
                    },
                  ),
                ],
              ),
            );
          },
        ),
      );
    },
  );
}
