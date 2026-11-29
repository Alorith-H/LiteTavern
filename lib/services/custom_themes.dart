import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'storage.dart';

/// 用户自建主题（v0.50.0）：一段自定义 CSS + 可选 JS。
///
/// 主题本身只是数据，不会自动生效；必须先绑定到某段聊天，且
/// AppSettings.advancedRenderingEnabled 打开，CSS 才会注入气泡 / 插件文档。
class CustomTheme {
  final String id;
  final String name;
  final String customCss;
  final String customJs;

  const CustomTheme({
    required this.id,
    required this.name,
    this.customCss = '',
    this.customJs = '',
  });

  bool get hasCss => customCss.trim().isNotEmpty;
  bool get hasJs => customJs.trim().isNotEmpty;

  CustomTheme copyWith({
    String? id,
    String? name,
    String? customCss,
    String? customJs,
  }) =>
      CustomTheme(
        id: id ?? this.id,
        name: name ?? this.name,
        customCss: customCss ?? this.customCss,
        customJs: customJs ?? this.customJs,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'customCss': customCss,
        'customJs': customJs,
      };

  static CustomTheme? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = (raw['id'] ?? '').toString().trim();
    final name = (raw['name'] ?? '').toString().trim();
    if (id.isEmpty) return null;
    return CustomTheme(
      id: id,
      name: name.isEmpty ? id : name,
      customCss: (raw['customCss'] ?? raw['css'] ?? '').toString(),
      customJs: (raw['customJs'] ?? raw['js'] ?? '').toString(),
    );
  }
}

/// 主题库文件存储：`<docs>/custom_themes/<id>.json`，
/// 每段聊天的绑定放在 `<docs>/custom_themes/bindings.json`。
class CustomThemeStore {
  CustomThemeStore._();

  static const int maxEntries = 2000;
  static const int maxUncompressedBytes = 64 * 1024 * 1024;
  static const int maxSingleFileBytes = 8 * 1024 * 1024;

  static Directory get _root =>
      Directory('${Storage.docsDir.path}/custom_themes');
  static File get _bindings => File('${_root.path}/bindings.json');

  static Future<void> _ensureRoot() async {
    if (!await _root.exists()) await _root.create(recursive: true);
  }

  static String newThemeId() =>
      'theme_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

  /// 文件名只允许安全字符；主题 id 本身仍保留原值。
  static String _safeFileName(String id) {
    final cleaned = id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_').trim();
    return cleaned.isEmpty ? newThemeId() : cleaned;
  }

  static File _fileFor(String id) =>
      File('${_root.path}/${_safeFileName(id)}.json');

  static Future<List<CustomTheme>> list() async {
    final out = <CustomTheme>[];
    if (!await _root.exists()) return out;
    await for (final entity in _root.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      if (entity.path.endsWith('bindings.json')) continue;
      try {
        final raw = jsonDecode(await entity.readAsString());
        final theme = CustomTheme.fromJson(raw);
        if (theme != null) out.add(theme);
      } catch (_) {
        // 坏文件跳过，界面里可以删掉重来
      }
    }
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
  }

  static Future<CustomTheme?> load(String id) async {
    if (id.trim().isEmpty) return null;
    final file = _fileFor(id);
    if (!await file.exists()) return null;
    try {
      return CustomTheme.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(CustomTheme theme) async {
    await _ensureRoot();
    await _fileFor(theme.id).writeAsString(jsonEncode(theme.toJson()));
  }

  static Future<void> delete(String id) async {
    final file = _fileFor(id);
    if (await file.exists()) await file.delete();
    final map = await _readBindings();
    final stale = map.entries
        .where((e) => e.value == id)
        .map((e) => e.key)
        .toList(growable: false);
    if (stale.isNotEmpty) {
      for (final chatId in stale) {
        map.remove(chatId);
      }
      await _writeBindings(map);
    }
  }

  // ------------------------------------------------------- 每聊天绑定 --

  static Future<Map<String, String>> _readBindings() async {
    if (!await _bindings.exists()) return <String, String>{};
    try {
      final raw = jsonDecode(await _bindings.readAsString());
      if (raw is! Map) return <String, String>{};
      return {
        for (final entry in raw.entries)
          if (entry.value is String && (entry.value as String).trim().isNotEmpty)
            entry.key.toString(): entry.value as String,
      };
    } catch (_) {
      return <String, String>{};
    }
  }

  static Future<void> _writeBindings(Map<String, String> map) async {
    await _ensureRoot();
    await _bindings.writeAsString(jsonEncode(map));
  }

  /// 这段聊天当前绑定的主题 id；没有则 null。
  static Future<String?> themeIdForChat(String chatId) async {
    if (chatId.trim().isEmpty) return null;
    final map = await _readBindings();
    return map[chatId];
  }

  /// 绑定主题；传 null / 空串 = 清除绑定，回到默认紫色 UI。
  static Future<void> bindChat(String chatId, String? themeId) async {
    if (chatId.trim().isEmpty) return;
    final map = await _readBindings();
    if (themeId == null || themeId.trim().isEmpty) {
      map.remove(chatId);
    } else {
      map[chatId] = themeId;
    }
    await _writeBindings(map);
  }

  /// 直接取这段聊天要用的主题；文件丢失时当作未绑定。
  static Future<CustomTheme?> loadForChat(String chatId) async {
    final id = await themeIdForChat(chatId);
    if (id == null) return null;
    return load(id);
  }

  // -------------------------------------------------------- 导入 / 导出 --

  /// 从 zip / .ltp 导入主题：根目录（或包一层文件夹）里要有
  /// manifest.json（可选）与 custom.css；custom.js 可选。
  ///
  /// 返回新主题；内容不合法时抛 [FormatException]（中文提示，界面直接显示）。
  static Future<CustomTheme> importZipBytes(Uint8List bytes) async {
    if (bytes.length < 4 ||
        bytes[0] != 0x50 ||
        bytes[1] != 0x4B) {
      throw const FormatException('这不是有效的 zip 主题包');
    }
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('主题包解不开，可能文件已损坏');
    }
    final files = archive.files.where((f) => f.isFile).toList();
    if (files.isEmpty) throw const FormatException('主题包里没有文件');
    if (files.length > maxEntries) {
      throw const FormatException('主题包文件太多，已拒绝导入');
    }
    var total = 0;
    for (final f in files) {
      if (f.size > maxSingleFileBytes) {
        throw FormatException('主题包里的 ${f.name} 太大了');
      }
      total += f.size;
      if (total > maxUncompressedBytes) {
        throw const FormatException('主题包解压后太大，已拒绝导入');
      }
    }

    final byName = <String, ArchiveFile>{
      for (final f in files) _normalizeEntryName(f.name): f,
    };
    final prefix = _rootPrefix(byName.keys);
    String pick(String name) => prefix.isEmpty ? name : '$prefix/$name';

    final cssFile = byName[pick('custom.css')] ?? byName[pick('theme.css')];
    if (cssFile == null) {
      throw const FormatException('主题包里没有 custom.css');
    }
    final css = _entryText(cssFile);
    final jsFile = byName[pick('custom.js')] ?? byName[pick('theme.js')];
    final js = jsFile == null ? '' : _entryText(jsFile);

    Map<String, dynamic> manifest = const {};
    final manifestFile = byName[pick('manifest.json')];
    if (manifestFile != null) {
      try {
        final decoded = jsonDecode(_entryText(manifestFile));
        if (decoded is Map<String, dynamic>) manifest = decoded;
      } catch (_) {
        throw const FormatException('主题包的 manifest.json 写得不对');
      }
    }

    final rawId = (manifest['id'] ?? '').toString().trim();
    final rawName = (manifest['name'] ?? '').toString().trim();
    final theme = CustomTheme(
      id: rawId.isEmpty ? newThemeId() : rawId,
      name: rawName.isEmpty ? '导入的主题' : rawName,
      customCss: css,
      customJs: js,
    );
    await save(theme);
    return theme;
  }

  static String _normalizeEntryName(String raw) =>
      raw.replaceAll('\\', '/').replaceAll(RegExp(r'^/+'), '');

  static String _rootPrefix(Iterable<String> names) {
    final list = names.toList();
    if (list.contains('manifest.json') || list.contains('custom.css')) {
      return '';
    }
    final tops = <String>{};
    for (final name in list) {
      final slash = name.indexOf('/');
      if (slash <= 0) return '';
      final top = name.substring(0, slash);
      if (name == '$top/manifest.json' || name == '$top/custom.css') {
        tops.add(top);
      }
    }
    return tops.length == 1 ? tops.first : '';
  }

  static String _entryText(ArchiveFile file) {
    try {
      final bytes = Uint8List.fromList(List<int>.from(file.content as List<int>));
      final text = utf8.decode(bytes, allowMalformed: true);
      return text.startsWith('\uFEFF') ? text.substring(1) : text;
    } catch (_) {
      return '';
    }
  }
}
