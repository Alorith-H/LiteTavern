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

  /// 内置预设：只读、不可覆盖 / 删除；复制成新主题后才是普通用户主题。
  final bool builtIn;

  const CustomTheme({
    required this.id,
    required this.name,
    this.customCss = '',
    this.customJs = '',
    this.builtIn = false,
  });

  bool get hasCss => customCss.trim().isNotEmpty;
  bool get hasJs => customJs.trim().isNotEmpty;
  bool get isBuiltIn => builtIn;

  CustomTheme copyWith({
    String? id,
    String? name,
    String? customCss,
    String? customJs,
    bool? builtIn,
  }) =>
      CustomTheme(
        id: id ?? this.id,
        name: name ?? this.name,
        customCss: customCss ?? this.customCss,
        customJs: customJs ?? this.customJs,
        builtIn: builtIn ?? this.builtIn,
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
///
/// 内置预设不落盘：id 固定、只读，[list] 永远把它们排在用户主题前面。
class CustomThemeStore {
  CustomThemeStore._();

  static const int maxEntries = 2000;
  static const int maxUncompressedBytes = 64 * 1024 * 1024;
  static const int maxSingleFileBytes = 8 * 1024 * 1024;

  /// 只读 CSS 预设（无 JS）。它们只在「高级前端渲染」打开且绑定到聊天后，
  /// 作用于 `.lt-message` / `.lt-html-body` / `.lt-message-body` 这些 HTML 面，
  /// 不碰原生顶栏、输入框和按钮。
  ///
  /// 对话高亮只覆盖 HTML 元素（blockquote / q / em / strong 等）。
  /// 裸的「」是文本节点，纯 CSS 选不到；这里为了不引入 JS，接受这个限制。
  static const List<CustomTheme> builtins = [
    CustomTheme(
      id: 'builtin_fresh',
      name: '清爽气泡',
      builtIn: true,
      customCss: r'''
/* 清爽气泡：比默认更松一点的排版，仍然是气泡。 */
.lt-html-body.lt-message-body .lt-message {
  line-height: 1.72;
  padding: 10px 13px;
  border-radius: 14px;
  background: rgba(128, 128, 128, 0.06);
}
.lt-message p {
  margin: 0.55em 0;
}
.lt-message p:first-child {
  margin-top: 0;
}
.lt-message p:last-child {
  margin-bottom: 0;
}
.lt-message li + li {
  margin-top: 0.35em;
}
''',
    ),
    CustomTheme(
      id: 'builtin_novel',
      name: '小说',
      builtIn: true,
      customCss: r'''
/* 小说：扁平阅读版式，弱化气泡装饰，拉大行距与段距。 */
.lt-html-body.lt-message-body {
  background: transparent;
}
.lt-html-body.lt-message-body .lt-message {
  line-height: 1.95;
  padding: 2px 4px;
  border-radius: 0;
  background: transparent;
  letter-spacing: 0.01em;
}
.lt-message p {
  margin: 0 0 1.05em;
}
.lt-message p:last-child {
  margin-bottom: 0;
}
.lt-message blockquote {
  margin: 1em 0;
  padding-left: 0.9em;
  border-left: 2px solid rgba(128, 128, 128, 0.4);
}
''',
    ),
    CustomTheme(
      id: 'builtin_highlight',
      name: '对话高亮',
      builtIn: true,
      customCss: r'''
/* 对话高亮：引用、引号、斜体与加粗用更强的强调色。
   裸「」文本节点无法用 CSS 选中；这里只覆盖 HTML 标签，不引入 JS。 */
:root {
  --lt-accent: #7b2fa8;
  --lt-accent-soft: rgba(123, 47, 168, 0.12);
}
@media (prefers-color-scheme: dark) {
  :root {
    --lt-accent: #d7a6ff;
    --lt-accent-soft: rgba(215, 166, 255, 0.16);
  }
}
.lt-message blockquote,
.lt-message q {
  margin: 0.55em 0;
  padding: 0.35em 0.7em;
  border-left: 3px solid var(--lt-accent);
  border-radius: 6px;
  background: var(--lt-accent-soft);
}
.lt-message em,
.lt-message i,
.lt-message cite {
  color: var(--lt-accent);
  font-style: italic;
}
.lt-message strong,
.lt-message b {
  color: var(--lt-accent);
  font-weight: 700;
}
.lt-message q::before {
  content: "「";
}
.lt-message q::after {
  content: "」";
}
''',
    ),
  ];

  static CustomTheme? builtinById(String id) {
    for (final theme in builtins) {
      if (theme.id == id) return theme;
    }
    return null;
  }

  static bool isBuiltInId(String id) => builtinById(id) != null;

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
    final users = <CustomTheme>[];
    if (await _root.exists()) {
      await for (final entity in _root.list()) {
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        if (entity.path.endsWith('bindings.json')) continue;
        try {
          final raw = jsonDecode(await entity.readAsString());
          final theme = CustomTheme.fromJson(raw);
          // 文件里即使写了 builtIn 也不认；内置预设只认固定 id。
          if (theme != null) users.add(theme);
        } catch (_) {
          // 坏文件跳过，界面里可以删掉重来
        }
      }
    }
    users.sort((a, b) => a.name.compareTo(b.name));
    return [...builtins, ...users];
  }

  static Future<CustomTheme?> load(String id) async {
    if (id.trim().isEmpty) return null;
    final builtin = builtinById(id);
    if (builtin != null) return builtin;
    final file = _fileFor(id);
    if (!await file.exists()) return null;
    try {
      return CustomTheme.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }

  /// 保存用户主题。内置预设不可覆盖；要改就先复制成新的用户主题。
  static Future<void> save(CustomTheme theme) async {
    if (theme.builtIn || isBuiltInId(theme.id)) {
      throw StateError('内置预设不能覆盖，请先复制为新的自定义主题');
    }
    await _ensureRoot();
    await _fileFor(theme.id).writeAsString(jsonEncode(theme.toJson()));
  }

  static Future<void> delete(String id) async {
    if (isBuiltInId(id)) return;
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
