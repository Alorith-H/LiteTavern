import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'advanced_rendering.dart';
import 'storage.dart';

/// 插件 HTML 的挂载点。只实现 HTML fragments，不实现 inputActions 等 TavoJS 能力。
class HtmlMount {
  /// 允许的挂载面。`/messages/*` 可以带 role / position 查询。
  static const List<String> surfaces = [
    '/chat',
    '/chat/head/start',
    '/chat/head/end',
    '/chat/body/start',
    '/chat/body/end',
    '/messages/start',
    '/messages/end',
  ];

  final String surface;

  /// any / user / character（character ≈ assistant）。
  final String role;

  /// 只挂到最后一条匹配角色的消息。
  final bool lastOnly;

  const HtmlMount({
    required this.surface,
    this.role = 'any',
    this.lastOnly = false,
  });

  bool get isChatSurface => surface == '/chat' || surface.startsWith('/chat/');

  bool get isMessageSurface => surface.startsWith('/messages/');

  bool matchesRole(String messageRole) {
    final normalized = messageRole == 'assistant' ? 'character' : messageRole;
    if (role == 'any') return true;
    return role == normalized;
  }

  /// 解析 `<surface>?role=user|character|any&position=last`。
  /// 挂载面不对、查询值不认识时返回 null（该 fragment 直接跳过）。
  static HtmlMount? parse(String raw) {
    var text = raw.trim();
    if (text.isEmpty || !text.startsWith('/')) return null;
    String? query;
    final q = text.indexOf('?');
    if (q >= 0) {
      query = text.substring(q + 1);
      text = text.substring(0, q);
    }
    if (!surfaces.contains(text)) return null;
    var role = 'any';
    var lastOnly = false;
    if (query != null && query.isNotEmpty) {
      for (final pair in query.split('&')) {
        if (pair.isEmpty) continue;
        final eq = pair.indexOf('=');
        if (eq <= 0) return null;
        final key = pair.substring(0, eq);
        final value = Uri.decodeQueryComponent(pair.substring(eq + 1));
        switch (key) {
          case 'role':
            final v = value.trim().toLowerCase();
            if (v == 'character' || v == 'assistant') {
              role = 'character';
            } else if (v == 'user' || v == 'any') {
              role = v;
            } else {
              return null;
            }
          case 'position':
            if (value.trim().toLowerCase() != 'last') return null;
            lastOnly = true;
          default:
            // 认不出的查询参数忽略，保持向前兼容。
            break;
        }
      }
    }
    return HtmlMount(surface: text, role: role, lastOnly: lastOnly);
  }
}

/// 一个 HTML fragment 声明。
class HtmlFragment {
  final String id;
  final String src;
  final HtmlMount mount;

  /// 可选高度（px）：不写就按挂载面给紧凑默认值。
  final double? height;

  /// 可选：明确声明为整页覆盖。
  final bool? fullscreen;

  const HtmlFragment({
    required this.id,
    required this.src,
    required this.mount,
    this.height,
    this.fullscreen,
  });

  /// 片段 src 必须是包内相对路径：不许绝对路径、反斜杠、URL scheme、`..` 逃逸。
  static bool isSafeSrc(String src) {
    final raw = src.trim();
    if (raw.isEmpty) return false;
    if (raw.startsWith('/') || raw.startsWith('\\')) return false;
    if (raw.contains('\\')) return false;
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:').hasMatch(raw)) return false;
    String decoded = raw;
    try {
      decoded = Uri.decodeFull(raw);
    } catch (_) {
      // 编码坏了也按不安全处理
      return false;
    }
    if (decoded.contains('\\')) return false;
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:').hasMatch(decoded)) return false;
    for (final part in decoded.replaceAll('\\', '/').split('/')) {
      if (part == '..') return false;
    }
    return true;
  }

  static HtmlFragment? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final src = (raw['src'] ?? '').toString().trim();
    if (!isSafeSrc(src)) {
      throw FormatException('插件片段路径不安全：$src');
    }
    final mount = HtmlMount.parse((raw['mount'] ?? '').toString());
    if (mount == null) {
      throw FormatException('插件片段挂载点不认识：${raw['mount']}');
    }
    final heightRaw = raw['height'];
    final height = heightRaw is num && heightRaw > 0
        ? heightRaw.toDouble()
        : null;
    final fullscreenRaw = raw['fullscreen'];
    return HtmlFragment(
      id: (raw['id'] ?? src).toString(),
      src: src,
      mount: mount,
      height: height,
      fullscreen: fullscreenRaw == true ? true : null,
    );
  }
}

/// manifest.json 的标准化结果。只关心 HTML fragments。
class PluginManifest {
  final String id;
  final String name;
  final String version;
  final List<HtmlFragment> fragments;

  const PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.fragments,
  });

  /// 同时接受顶层 `htmlFragments` 与 Tavo 风格 `contributes.htmlFragments`。
  static PluginManifest parse(Object? raw) {
    if (raw is! Map) throw const FormatException('manifest.json 不是对象');
    final id = (raw['id'] ?? '').toString().trim();
    if (id.isEmpty) throw const FormatException('manifest.json 缺少 id');
    final name = (raw['name'] ?? id).toString().trim();
    final version = (raw['version'] ?? '0.0.0').toString().trim();
    Object? list = raw['htmlFragments'];
    final contributes = raw['contributes'];
    if (list == null && contributes is Map) {
      list = contributes['htmlFragments'];
    }
    final fragments = <HtmlFragment>[];
    if (list is List) {
      for (final item in list) {
        final fragment = HtmlFragment.fromJson(item);
        if (fragment != null) fragments.add(fragment);
      }
    }
    return PluginManifest(
      id: id,
      name: name.isEmpty ? id : name,
      version: version.isEmpty ? '0.0.0' : version,
      fragments: fragments,
    );
  }
}

/// 已安装插件。
class HtmlPlugin {
  final String id;
  final String name;
  final String version;
  final String dirName;
  final List<HtmlFragment> fragments;
  final bool enabled;
  final Directory root;

  const HtmlPlugin({
    required this.id,
    required this.name,
    required this.version,
    required this.dirName,
    required this.fragments,
    required this.enabled,
    required this.root,
  });

  HtmlPlugin copyWith({bool? enabled, List<HtmlFragment>? fragments}) =>
      HtmlPlugin(
        id: id,
        name: name,
        version: version,
        dirName: dirName,
        fragments: fragments ?? this.fragments,
        enabled: enabled ?? this.enabled,
        root: root,
      );

  bool get hasChatMount => fragments.any((f) => f.mount.isChatSurface);
  bool get hasMessageMount => fragments.any((f) => f.mount.isMessageSurface);
}

/// 已读取并包好的 fragment 文档，聊天页可直接拿去创建 WebView。
class LoadedHtmlFragment {
  final HtmlPlugin plugin;
  final HtmlFragment fragment;
  final String document;
  final bool fullscreen;

  const LoadedHtmlFragment({
    required this.plugin,
    required this.fragment,
    required this.document,
    required this.fullscreen,
  });

  HtmlMount get mount => fragment.mount;

  /// 面板默认高度：状态栏矮、正文面板中等；整页覆盖交给 [fullscreen]。
  double get height {
    if (fragment.height != null) return fragment.height!;
    switch (mount.surface) {
      case '/chat/head/start':
      case '/chat/head/end':
        return 42;
      case '/messages/start':
      case '/messages/end':
        return 36;
      case '/chat/body/start':
      case '/chat/body/end':
      case '/chat':
        return 120;
      default:
        return 44;
    }
  }

  bool matchesMessage({required String role, required bool isLastOfRole}) {
    if (!mount.isMessageSurface) return false;
    if (!mount.matchesRole(role)) return false;
    if (mount.lastOnly && !isLastOfRole) return false;
    return true;
  }
}

/// 本地 HTML 插件库：`<docs>/html_plugins/<id>/manifest.json`。
///
/// 每个 fragment 单独一个 WebView，且只加载包内文件；不做目录列表、
/// 不把 WebView 指向 docs 目录的 file:// 地址。
class HtmlPluginStore {
  HtmlPluginStore._();

  static const int maxEntries = 2000;
  static const int maxUncompressedBytes = 100 * 1024 * 1024;
  static const int maxSingleFileBytes = 16 * 1024 * 1024;

  static Directory get _root =>
      Directory('${Storage.docsDir.path}/html_plugins');
  static File get _enabledFile => File('${_root.path}/enabled.json');

  static Future<void> _ensureRoot() async {
    if (!await _root.exists()) await _root.create(recursive: true);
  }

  static String _safeDirName(String id) {
    final cleaned = id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_').trim();
    return cleaned.isEmpty ? 'plugin' : cleaned;
  }

  static Directory _dirFor(String dirName) =>
      Directory('${_root.path}/$dirName');

  static Future<Map<String, bool>> _readEnabled() async {
    if (!await _enabledFile.exists()) return <String, bool>{};
    try {
      final raw = jsonDecode(await _enabledFile.readAsString());
      if (raw is! Map) return <String, bool>{};
      return {
        for (final e in raw.entries)
          if (e.value is bool) e.key.toString(): e.value as bool,
      };
    } catch (_) {
      return <String, bool>{};
    }
  }

  static Future<void> _writeEnabled(Map<String, bool> map) async {
    await _ensureRoot();
    await _enabledFile.writeAsString(jsonEncode(map));
  }

  /// 扫描已安装插件；坏包（缺 manifest / 片段文件丢失）自动跳过。
  static Future<List<HtmlPlugin>> list() async {
    final out = <HtmlPlugin>[];
    if (!await _root.exists()) return out;
    final enabled = await _readEnabled();
    await for (final entity in _root.list()) {
      if (entity is! Directory) continue;
      final manifestFile = File('${entity.path}/manifest.json');
      if (!await manifestFile.exists()) continue;
      try {
        final raw = jsonDecode(await manifestFile.readAsString());
        final manifest = PluginManifest.parse(raw);
        final fragments = <HtmlFragment>[];
        for (final f in manifest.fragments) {
          final file = _resolveWithin(entity, f.src);
          if (file == null || !await file.exists()) continue;
          fragments.add(f);
        }
        if (fragments.isEmpty) continue;
        out.add(HtmlPlugin(
          id: manifest.id,
          name: manifest.name,
          version: manifest.version,
          dirName: entity.path.split(Platform.pathSeparator).last,
          fragments: fragments,
          enabled: enabled[manifest.id] ?? false,
          root: entity,
        ));
      } catch (_) {
        // 坏 manifest / 路径逃逸：这个包不加载
      }
    }
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
  }

  static Future<void> setEnabled(String pluginId, bool enabled) async {
    final map = await _readEnabled();
    map[pluginId] = enabled;
    await _writeEnabled(map);
  }

  static Future<void> delete(String pluginId) async {
    final map = await _readEnabled();
    map.remove(pluginId);
    await _writeEnabled(map);
    final dir = _dirFor(_safeDirName(pluginId));
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  /// 只取启用插件的片段；[themeCss] 会注入每份文档。
  static Future<List<LoadedHtmlFragment>> loadEnabledFragments({
    String themeCss = '',
    Map<String, String> cssVariables = const {},
    String textColor = '#1B1B1F',
    String backgroundColor = 'transparent',
    bool? allowScripts,
  }) async {
    final out = <LoadedHtmlFragment>[];
    final scriptsAllowed = allowScripts ??
        (AppSettings.initialized && AppSettings.advancedRenderingEnabled);
    for (final plugin in await list()) {
      if (!plugin.enabled) continue;
      for (final fragment in plugin.fragments) {
        final loaded = await _buildFragment(
          plugin,
          fragment,
          themeCss: themeCss,
          cssVariables: cssVariables,
          textColor: textColor,
          backgroundColor: backgroundColor,
          allowScripts: scriptsAllowed,
        );
        if (loaded != null) out.add(loaded);
      }
    }
    return out;
  }

  /// 供聊天页预读取：某个 fragment 的完整文档。
  static Future<LoadedHtmlFragment?> loadFragment({
    required HtmlPlugin plugin,
    required HtmlFragment fragment,
    String themeCss = '',
    Map<String, String> cssVariables = const {},
    String textColor = '#1B1B1F',
    String backgroundColor = 'transparent',
    bool? allowScripts,
  }) =>
      _buildFragment(
        plugin,
        fragment,
        themeCss: themeCss,
        cssVariables: cssVariables,
        textColor: textColor,
        backgroundColor: backgroundColor,
        allowScripts: allowScripts ?? AppSettings.advancedRenderingEnabled,
      );

  static String tintCssVariables({
    required double topBar,
    required double bottomInput,
    required double topSafe,
    required double bottomSafe,
  }) =>
      {
        '--lt-inset-top-bar': '${topBar.round()}px',
        '--lt-inset-bottom-input': '${bottomInput.round()}px',
        '--lt-inset-top-safe': '${topSafe.round()}px',
        '--lt-inset-bottom-safe': '${bottomSafe.round()}px',
      }.entries
          .map((e) => '${e.key}: ${e.value};')
          .join(' ');

  static Future<LoadedHtmlFragment?> _buildFragment(
    HtmlPlugin plugin,
    HtmlFragment fragment, {
    required String themeCss,
    required Map<String, String> cssVariables,
    required String textColor,
    required String backgroundColor,
    required bool allowScripts,
  }) async {
    final file = _resolveWithin(plugin.root, fragment.src);
    if (file == null) return null;
    String html;
    try {
      html = await file.readAsString();
    } catch (_) {
      return null;
    }
    final inlined = await _inlineResources(
      html,
      pluginRoot: plugin.root,
      sourceDir: _parentDir(fragment.src),
    );
    final fullscreen = fragment.fullscreen == true || _looksFullscreen(inlined);
    final scripts = allowScripts &&
        AdvancedRendering.shouldEnablePluginJs(
          advancedRenderingEnabled:
              AppSettings.initialized && AppSettings.advancedRenderingEnabled,
          pluginEnabled: true,
        );
    return LoadedHtmlFragment(
      plugin: plugin,
      fragment: fragment,
      document: AdvancedRendering.buildPluginDocument(
        fragmentHtml: inlined,
        textColor: textColor,
        backgroundColor: backgroundColor,
        themeCss: themeCss,
        allowScripts: scripts,
        cssVariables: cssVariables,
      ),
      fullscreen: fullscreen,
    );
  }

  static bool _looksFullscreen(String html) {
    final compact = html.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    if (!compact.contains('position:fixed')) return false;
    return compact.contains('inset:0') ||
        compact.contains('top:0;left:0;right:0;bottom:0') ||
        compact.contains('height:100vh') ||
        compact.contains('height:100dvh');
  }

  // ----------------------------------------------------------- 导入 --

  /// 从 zip / .ltp 导入本地插件包。
  ///
  /// 根目录必须含 manifest.json（允许整包套一层文件夹）；片段文件必须真实存在，
  /// 路径逃逸 / 缺文件一律拒绝，不写入任何内容。
  static Future<HtmlPlugin> importZipBytes(Uint8List bytes) async {
    if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B) {
      throw const FormatException('这不是有效的 zip 插件包');
    }
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('插件包解不开，可能文件已损坏');
    }
    final files = archive.files.where((f) => f.isFile).toList();
    if (files.isEmpty) throw const FormatException('插件包里没有文件');
    if (files.length > maxEntries) {
      throw const FormatException('插件包文件太多，已拒绝导入');
    }
    var total = 0;
    for (final f in files) {
      if (f.size > maxSingleFileBytes) {
        throw FormatException('插件包里的 ${f.name} 太大了');
      }
      total += f.size;
      if (total > maxUncompressedBytes) {
        throw const FormatException('插件包解压后太大，已拒绝导入');
      }
    }

    final byName = <String, ArchiveFile>{};
    for (final file in files) {
      final name = _normalizeEntryName(file.name);
      if (!_isSafeRelativePath(name)) {
        throw FormatException('插件包里有不安全的路径：${file.name}');
      }
      byName[name] = file;
    }

    final prefix = _findRootPrefix(byName.keys);
    final manifestEntry = byName[prefix.isEmpty ? 'manifest.json' : '$prefix/manifest.json'];
    if (manifestEntry == null) {
      throw const FormatException('插件包根目录缺少 manifest.json');
    }
    Map<String, dynamic> rawManifest;
    try {
      final decoded = jsonDecode(_entryText(manifestEntry));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('manifest.json 不是对象');
      }
      rawManifest = decoded;
    } catch (e) {
      if (e is FormatException) rethrow;
      throw const FormatException('manifest.json 不是合法 JSON');
    }
    final manifest = PluginManifest.parse(rawManifest);
    if (manifest.fragments.isEmpty) {
      throw const FormatException('manifest.json 里没有可用的 htmlFragments');
    }
    for (final fragment in manifest.fragments) {
      final key = prefix.isEmpty ? fragment.src : '$prefix/${fragment.src}';
      if (!byName.containsKey(key)) {
        throw FormatException('插件缺少片段文件：${fragment.src}');
      }
    }

    final dirName = _safeDirName(manifest.id);
    final target = _dirFor(dirName);
    if (await target.exists()) await target.delete(recursive: true);
    await target.create(recursive: true);
    try {
      for (final entry in byName.entries) {
        final name = entry.key;
        if (prefix.isNotEmpty) {
          if (name == prefix) continue;
          if (!name.startsWith('$prefix/')) continue;
          // 只写 manifest 所在包的内部文件
        } else if (name.contains('/')) {
          final top = name.substring(0, name.indexOf('/'));
          // 根目录没有 manifest 时允许任意子目录资源；这里不做限制。
          if (top.isEmpty) continue;
        }
        final relative = prefix.isEmpty ? name : name.substring(prefix.length + 1);
        if (!_isSafeRelativePath(relative)) {
          throw FormatException('插件包里有不安全的路径：$name');
        }
        final dest = File('${target.path}${Platform.pathSeparator}'
            '${relative.replaceAll('/', Platform.pathSeparator)}');
        await dest.parent.create(recursive: true);
        await dest.writeAsBytes(_entryBytes(entry.value), flush: true);
      }
    } catch (e) {
      await target.delete(recursive: true);
      rethrow;
    }

    final installed = HtmlPlugin(
      id: manifest.id,
      name: manifest.name,
      version: manifest.version,
      dirName: dirName,
      fragments: manifest.fragments,
      enabled: false,
      root: target,
    );
    return installed;
  }

  static String _normalizeEntryName(String raw) {
    var name = raw.replaceAll('\\', '/');
    while (name.startsWith('./')) {
      name = name.substring(2);
    }
    return name.replaceAll(RegExp(r'^/+'), '');
  }

  static bool _isSafeRelativePath(String path) {
    if (path.trim().isEmpty) return false;
    if (path.startsWith('/') || path.contains('\\')) return false;
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:').hasMatch(path)) return false;
    final parts = path.split('/');
    if (parts.any((p) => p == '..' || p == '.' || p.isEmpty)) return false;
    return true;
  }

  static String _findRootPrefix(Iterable<String> names) {
    final set = names.toSet();
    if (set.contains('manifest.json')) return '';
    final candidates = <String>{};
    for (final name in set) {
      final slash = name.indexOf('/');
      if (slash <= 0) continue;
      final top = name.substring(0, slash);
      if (set.contains('$top/manifest.json')) candidates.add(top);
    }
    return candidates.length == 1 ? candidates.single : '';
  }

  static String _entryText(ArchiveFile file) {
    try {
      final text = utf8.decode(_entryBytes(file), allowMalformed: true);
      return text.startsWith('\uFEFF') ? text.substring(1) : text;
    } catch (_) {
      return '';
    }
  }

  static Uint8List _entryBytes(ArchiveFile file) {
    try {
      return Uint8List.fromList(List<int>.from(file.content as List<int>));
    } catch (_) {
      return Uint8List(0);
    }
  }

  // ------------------------------------------------------- 资源内联 --

  static String _parentDir(String relative) {
    final slash = relative.lastIndexOf('/');
    return slash < 0 ? '' : relative.substring(0, slash);
  }

  static String _join(String base, String relative) {
    if (base.isEmpty) return relative;
    return '$base/$relative';
  }

  /// 只解析插件目录内文件；`..`、绝对路径、scheme 全部拒绝。
  static File? _resolveWithin(Directory root, String relative) {
    if (!HtmlFragment.isSafeSrc(relative)) return null;
    final normalized = relative.replaceAll('\\', '/');
    final file = File('${root.path}${Platform.pathSeparator}'
        '${normalized.replaceAll('/', Platform.pathSeparator)}');
    final rootPath = root.absolute.path.endsWith(Platform.pathSeparator)
        ? root.absolute.path
        : '${root.absolute.path}${Platform.pathSeparator}';
    if (!file.absolute.path.startsWith(rootPath)) return null;
    return file;
  }

  static Future<File?> _resolveFileWithin(
    Directory root,
    String baseDir,
    String relative,
  ) async {
    final path = _join(baseDir, relative.replaceAll('\\', '/'));
    final file = _resolveWithin(root, path);
    if (file == null) return null;
    if (!await file.exists()) return null;
    return file;
  }

  static Future<String> _inlineResources(
    String html, {
    required Directory pluginRoot,
    required String sourceDir,
  }) async {
    var out = html;

    // <link rel="stylesheet" href="..."> → 内联 <style>
    final linkRe = RegExp(
      r'''<link\b[^>]*?href\s*=\s*("([^"]*)"|'([^']*)')[^>]*?>''',
      caseSensitive: false,
    );
    final linkMatches = linkRe.allMatches(out).toList();
    for (final m in linkMatches) {
      final rawTag = m.group(0) ?? '';
      if (!rawTag.toLowerCase().contains('stylesheet')) continue;
      final href = (m.group(2) ?? m.group(3) ?? '').trim();
      if (!_isInlineCandidate(href)) continue;
      final file = await _resolveFileWithin(pluginRoot, sourceDir, href);
      if (file == null) continue;
      try {
        final css = await _inlineCss(
          await file.readAsString(),
          pluginRoot: pluginRoot,
          sourceDir: _parentDir(_join(sourceDir, href)),
        );
        out = _replaceLiteral(out, rawTag, '<style>$css</style>');
      } catch (_) {
        // 保留原标签；CSP 会挡住 file:// 网络请求
      }
    }

    // <script src="..."></script> → 内联脚本
    final scriptRe = RegExp(
      r'''<script\b([^>]*?)\bsrc\s*=\s*("([^"]*)"|'([^']*)')([^>]*)>\s*</script>''',
      caseSensitive: false,
    );
    final scriptMatches = scriptRe.allMatches(out).toList();
    for (final m in scriptMatches) {
      final rawTag = m.group(0) ?? '';
      final src = (m.group(3) ?? m.group(4) ?? '').trim();
      if (!_isInlineCandidate(src)) continue;
      final file = await _resolveFileWithin(pluginRoot, sourceDir, src);
      if (file == null) continue;
      try {
        final js = await file.readAsString();
        final attrs = '${m.group(1) ?? ''} ${m.group(5) ?? ''}'
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        out = _replaceLiteral(
          out,
          rawTag,
          '<script${attrs.isEmpty ? '' : ' $attrs'}>$js</script>',
        );
      } catch (_) {
        // 保留原标签
      }
    }

    // 其余本地 src（img / video / audio / source）→ data URI
    final srcRe = RegExp(
      r'''\bsrc\s*=\s*("([^"]*)"|'([^']*)')''',
      caseSensitive: false,
    );
    final srcMatches = srcRe.allMatches(out).toList();
    for (final m in srcMatches) {
      final full = m.group(0) ?? '';
      final src = (m.group(2) ?? m.group(3) ?? '').trim();
      if (!_isInlineCandidate(src)) continue;
      final file = await _resolveFileWithin(pluginRoot, sourceDir, src);
      if (file == null) continue;
      try {
        final bytes = await file.readAsBytes();
        final uri = 'data:${_mimeFor(src)};base64,${base64Encode(bytes)}';
        out = _replaceLiteral(out, full, 'src="$uri"');
      } catch (_) {
        // 保留原路径
      }
    }
    return out;
  }

  /// 按字面量替换（HTML 标签不是正则），替换值里的 `$` 也不做组展开。
  static String _replaceLiteral(String input, String target, String value) {
    if (target.isEmpty) return input;
    return input.replaceFirstMapped(
      RegExp(RegExp.escape(target)),
      (_) => value,
    );
  }

  static bool _isInlineCandidate(String value) {
    if (value.isEmpty) return false;
    if (value.startsWith('data:') || value.startsWith('#')) return false;
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:').hasMatch(value)) return false;
    if (value.startsWith('/') || value.contains('\\')) return false;
    return HtmlFragment.isSafeSrc(value);
  }

  static Future<String> _inlineCss(
    String css, {
    required Directory pluginRoot,
    required String sourceDir,
  }) async {
    final urlRe = RegExp(
      r'''url\(\s*("([^"]*)"|'([^']*)'|([^)]*?))\s*\)''',
      caseSensitive: false,
    );
    final matches = urlRe.allMatches(css).toList();
    var out = css;
    for (final m in matches) {
      final full = m.group(0) ?? '';
      final raw = (m.group(2) ?? m.group(3) ?? m.group(4) ?? '').trim();
      if (!_isInlineCandidate(raw)) continue;
      final file = await _resolveFileWithin(pluginRoot, sourceDir, raw);
      if (file == null) continue;
      try {
        final bytes = await file.readAsBytes();
        final uri = 'data:${_mimeFor(raw)};base64,${base64Encode(bytes)}';
        out = _replaceLiteral(out, full, 'url("$uri")');
      } catch (_) {
        // 保留原 url
      }
    }
    return out;
  }

  static String _mimeFor(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    if (lower.endsWith('.woff2')) return 'font/woff2';
    if (lower.endsWith('.woff')) return 'font/woff';
    if (lower.endsWith('.ttf')) return 'font/ttf';
    if (lower.endsWith('.css')) return 'text/css';
    if (lower.endsWith('.js')) return 'text/javascript';
    return 'application/octet-stream';
  }
}
