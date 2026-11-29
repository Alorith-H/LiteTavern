// 整库备份与恢复入口（v0.26.0，v0.48.0 加了密码和恢复前快照）。
//
// 设置 → 帮助与关于 → 备份与恢复：
//   导出备份：可选密码。不设密码时仍是普通 zip；设了密码则打不开内层数据。
//   从备份恢复：旧的未加密 zip 直接恢复；加密的先问密码。
//   真正写入前会先在本机留一份快照，恢复坏了可以还原。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../services/backup_crypto.dart';
import '../services/backup_service.dart';
import '../services/file_pick.dart';
import '../services/storage.dart';
import 'common.dart';

/// 导出时用户的选择。取消对话框则整个结果为 null。
class ExportBackupRequest {
  const ExportBackupRequest.plain() : password = null;

  const ExportBackupRequest.sealed(this.password);

  /// null = 不加密。[sealed] 时为去掉首尾空格后的密码。
  final String? password;

  bool get encrypted => password != null && password!.isNotEmpty;
}

/// 打开「备份与恢复」底部弹层。
Future<void> showBackupSheet(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => const BackupSheet(),
  );
}

class BackupSheet extends StatefulWidget {
  const BackupSheet({super.key});

  @override
  State<BackupSheet> createState() => _BackupSheetState();
}

class _BackupSheetState extends State<BackupSheet> {
  List<BackupSnapshotInfo> _snapshots = const [];

  @override
  void initState() {
    super.initState();
    _reloadSnapshots();
  }

  Future<void> _reloadSnapshots() async {
    if (!Storage.isReady) return;
    try {
      final list = await BackupService.listSnapshots(docs: Storage.docsDir);
      if (!mounted) return;
      setState(() => _snapshots = list);
    } catch (_) {
      // 列不出来就当没有，不影响导出。
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.78;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '备份与恢复',
                style: TextStyle(
                  fontSize: AppType.page - 2,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '一个文件带走角色卡、聊天记录、世界书、群聊与全部设置。可以设密码；以前没加密的备份也能恢复。',
                style: TextStyle(fontSize: AppType.caption, height: 1.45),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => _exportBackup(context),
                icon: const Icon(Icons.archive_outlined, size: 18),
                label: const Text('导出备份 (.zip)'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => _importBackup(context, _reloadSnapshots),
                icon: const Icon(Icons.unarchive_outlined, size: 18),
                label: const Text('从备份恢复'),
              ),
              const SizedBox(height: 10),
              const Text(
                '备份里包含 API Key。设了密码的文件用解压软件打不开，要在这里输入密码。'
                '每次恢复前会自动留下快照，只存在这台手机上，用来撤销。'
                '恢复会覆盖同名的角色卡与聊天记录，不会删除备份里没有的数据。',
                style: TextStyle(fontSize: AppType.meta, height: 1.45),
              ),
              if (_snapshots.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text(
                  '恢复前快照',
                  style: TextStyle(
                    fontSize: AppType.body,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '快照不加密，也不会被分享出去。点「还原」前还会再留一份当前数据。',
                  style: TextStyle(
                    fontSize: AppType.caption,
                    height: 1.4,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                for (final snap in _snapshots)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(_fmtTime(snap.createdAt.toLocal())),
                    subtitle: Text(
                      '${snap.fileCount} 个文件 · 设置 ${snap.prefCount} 项',
                      style: const TextStyle(fontSize: AppType.caption),
                    ),
                    trailing: TextButton(
                      onPressed: () => _restoreSnapshot(context, snap),
                      child: const Text('还原'),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _restoreSnapshot(BuildContext context, BackupSnapshotInfo snap) async {
    final BackupArchive archive;
    try {
      archive = await BackupService.readSnapshot(snap);
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('这份快照打不开：$e')),
      );
      return;
    }
    if (!context.mounted) return;
    await _importArchive(context, archive, onDone: _reloadSnapshots);
  }
}

Future<void> _exportBackup(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final request = await showDialog<ExportBackupRequest>(
    context: context,
    builder: (ctx) => const ExportBackupDialog(),
  );
  if (request == null || !context.mounted) return;
  _showBusy(context, request.encrypted ? '正在加密并打包备份…' : '正在打包备份…');
  try {
    final bytes = await BackupService.createBackup(
      docs: Storage.docsDir,
      prefs: AppSettings.exportPrefs(),
      password: request.password,
    );
    final file = await BackupService.writeTempZip(bytes);
    if (!context.mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    final ok = await _shareFile(file, encrypted: request.encrypted);
    if (!ok) {
      messenger.showSnackBar(
        const SnackBar(content: Text('当前设备不支持分享文件，备份已生成在缓存目录')),
      );
    }
  } catch (e) {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    messenger.showSnackBar(SnackBar(content: Text('导出备份失败：$e')));
  }
}

Future<bool> _shareFile(File file, {required bool encrypted}) async {
  try {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: encrypted ? 'LiteTavern 加密备份' : 'LiteTavern 备份',
      ),
    );
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> _importBackup(
  BuildContext context,
  Future<void> Function() onDone,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final picked = await pickFilesWithExtensions(const ['zip']);
  final bytes = picked?.files.single.bytes;
  if (bytes == null) return;
  if (!context.mounted) return;
  final archive = await _openPicked(context, Uint8List.fromList(bytes));
  if (archive == null || !context.mounted) return;
  await _importArchive(context, archive, onDone: onDone, messenger: messenger);
}

Future<BackupArchive?> _openPicked(BuildContext context, Uint8List bytes) async {
  if (!BackupSeal.looksSealed(bytes)) {
    try {
      return BackupService.parseBackup(bytes);
    } on BackupException catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      return null;
    }
  }
  String? error;
  while (context.mounted) {
    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => BackupPasswordDialog(errorText: error),
    );
    if (password == null) return null;
    try {
      return await BackupService.openBackup(bytes, password: password);
    } on BackupException catch (e) {
      if (!e.message.contains('密码')) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$e')),
          );
        }
        return null;
      }
      error = e.message;
    }
  }
  return null;
}

Future<void> _importArchive(
  BuildContext context,
  BackupArchive archive, {
  required Future<void> Function() onDone,
  ScaffoldMessengerState? messenger,
}) async {
  final host = messenger ?? ScaffoldMessenger.of(context);
  final options = await showDialog<BackupRestoreOptions>(
    context: context,
    builder: (ctx) => RestoreScopeDialog(archive: archive),
  );
  if (options == null || !context.mounted) return;

  _showBusy(context, '正在保存恢复前快照…');
  try {
    await BackupService.snapshotCurrent(
      docs: Storage.docsDir,
      prefs: AppSettings.exportPrefs(),
    );
  } catch (e) {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    host.showSnackBar(
      SnackBar(content: Text('恢复前没能留下快照，已取消恢复：$e')),
    );
    return;
  }
  if (!context.mounted) return;
  Navigator.of(context, rootNavigator: true).pop();
  _showBusy(context, '正在恢复备份…');
  try {
    final written = await BackupService.restoreBackup(
      archive,
      docs: Storage.docsDir,
      options: options,
    );
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    host.showSnackBar(
      SnackBar(
        content: Text(
          written == 0
              ? '设置已恢复。恢复前的数据留了快照，可以在「备份与恢复」里还原。请重启 App 生效'
              : '已恢复 $written 个文件${options.settings ? '与设置' : ''}。'
                  '恢复前的数据留了快照，可以撤销。请重启 App 让全部数据生效',
        ),
        duration: const Duration(seconds: 6),
      ),
    );
    await onDone();
  } catch (e) {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    host.showSnackBar(SnackBar(content: Text('恢复失败：$e')));
  }
}

/// 导出前问要不要加密。关掉开关就是以前的未加密 zip。
class ExportBackupDialog extends StatefulWidget {
  const ExportBackupDialog({super.key});

  @override
  State<ExportBackupDialog> createState() => _ExportBackupDialogState();
}

class _ExportBackupDialogState extends State<ExportBackupDialog> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  var _encrypt = true;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_encrypt) {
      Navigator.of(context).pop(const ExportBackupRequest.plain());
      return;
    }
    final password = _password.text.trim();
    final confirm = _confirm.text.trim();
    if (password.isEmpty) {
      setState(() => _error = '请先设置密码，或关掉上面的加密');
      return;
    }
    if (password.length < 4) {
      setState(() => _error = '密码至少 4 位');
      return;
    }
    if (password != confirm) {
      setState(() => _error = '两次输入的密码不一致');
      return;
    }
    Navigator.of(context).pop(ExportBackupRequest.sealed(password));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('导出备份'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '备份里有 API Key 和聊天记录。建议加密：没有密码就打不开。密码忘记了无法找回。',
              style: TextStyle(fontSize: AppType.caption, height: 1.45),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('用密码加密'),
              subtitle: Text(
                _encrypt
                    ? '没有密码就打不开这份备份'
                    : '不加密的话，备份里的 API Key 谁打开都能看到',
                style: const TextStyle(fontSize: AppType.caption),
              ),
              value: _encrypt,
              onChanged: (v) => setState(() {
                _encrypt = v;
                _error = null;
              }),
            ),
            if (_encrypt) ...[
              TextField(
                controller: _password,
                obscureText: true,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '密码',
                  helperText: '至少 4 位，首尾空格不算',
                ),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _confirm,
                obscureText: true,
                decoration: const InputDecoration(labelText: '再输入一次'),
                onSubmitted: (_) => _submit(),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(fontSize: AppType.caption, color: scheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('导出')),
      ],
    );
  }
}

/// 打开加密备份时问密码。
class BackupPasswordDialog extends StatefulWidget {
  const BackupPasswordDialog({super.key, this.errorText});

  final String? errorText;

  @override
  State<BackupPasswordDialog> createState() => _BackupPasswordDialogState();
}

class _BackupPasswordDialogState extends State<BackupPasswordDialog> {
  final _password = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _error = widget.errorText;
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    final password = _password.text.trim();
    if (password.isEmpty) {
      setState(() => _error = '请输入密码');
      return;
    }
    Navigator.of(context).pop(password);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('这份备份已加密'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '输入导出时设的密码。未加密的旧备份不会走到这里。',
            style: TextStyle(fontSize: AppType.caption, height: 1.45),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _password,
            obscureText: true,
            autofocus: true,
            decoration: const InputDecoration(labelText: '密码'),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(fontSize: AppType.caption, color: scheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('打开')),
      ],
    );
  }
}

/// 恢复范围选择（v0.38.0）：勾哪几类就只恢复哪几类。
class RestoreScopeDialog extends StatefulWidget {
  const RestoreScopeDialog({super.key, required this.archive});

  final BackupArchive archive;

  @override
  State<RestoreScopeDialog> createState() => _RestoreScopeDialogState();
}

class _RestoreScopeDialogState extends State<RestoreScopeDialog> {
  BackupRestoreOptions _options = BackupRestoreOptions.all;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final archive = widget.archive;
    final manifest = archive.manifest;
    final nothing = !_options.any;

    Widget row({
      required String title,
      required int count,
      required bool value,
      required BackupRestoreOptions Function(bool) change,
    }) {
      return CheckboxListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        value: value,
        onChanged: (v) => setState(() => _options = change(v ?? false)),
        title: Text(title, style: const TextStyle(fontSize: 14)),
        secondary: Text(
          '$count',
          style: TextStyle(fontSize: AppType.caption, color: scheme.onSurfaceVariant),
        ),
      );
    }

    return AlertDialog(
      title: const Text('恢复哪些内容？'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('备份时间：${_fmtTime(manifest.createdAt.toLocal())}'),
            Text(
              '来自版本：${manifest.appVersion.isEmpty ? '未知' : 'v${manifest.appVersion}'}',
            ),
            const SizedBox(height: 6),
            Text(
              '勾选要恢复的部分；没勾的不会被改动。同名的会被覆盖。'
              '写入前会先把现在的数据留一份快照。',
              style: TextStyle(
                fontSize: AppType.caption,
                height: 1.45,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            row(
              title: '角色卡（含头像）',
              count: archive.fileCountIn('characters'),
              value: _options.characters,
              change: (v) => _options.copyWith(characters: v),
            ),
            row(
              title: '聊天记录',
              count: archive.fileCountIn('conversations'),
              value: _options.conversations,
              change: (v) => _options.copyWith(conversations: v),
            ),
            row(
              title: '世界书',
              count: archive.fileCountIn('worldbooks'),
              value: _options.worldBooks,
              change: (v) => _options.copyWith(worldBooks: v),
            ),
            row(
              title: '群聊',
              count: archive.fileCountIn('groups'),
              value: _options.groups,
              change: (v) => _options.copyWith(groups: v),
            ),
            row(
              title: '设置（含 API Key、预设）',
              count: archive.prefs.length,
              value: _options.settings,
              change: (v) => _options.copyWith(settings: v),
            ),
            const SizedBox(height: 4),
            Text(
              nothing ? '至少选一项' : '将恢复：${_options.summary(archive)}',
              style: TextStyle(
                fontSize: AppType.caption,
                color: nothing ? scheme.error : scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(
            () => _options = const BackupRestoreOptions(
              characters: false,
              conversations: false,
              worldBooks: false,
              groups: false,
              settings: false,
            ),
          ),
          child: const Text('全不选'),
        ),
        TextButton(
          onPressed: () => setState(() => _options = BackupRestoreOptions.all),
          child: const Text('全选'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed:
              nothing ? null : () => Navigator.of(context).pop(_options),
          child: const Text('恢复'),
        ),
      ],
    );
  }
}

void _showBusy(BuildContext context, String text) {
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      content: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(text)),
        ],
      ),
    ),
  );
}

String _fmtTime(DateTime t) {
  String p2(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${p2(t.month)}-${p2(t.day)} ${p2(t.hour)}:${p2(t.minute)}';
}
