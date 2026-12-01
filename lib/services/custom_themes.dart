import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'storage.dart';

/// 用户自建主题（v0.50.0）：一段自定义 CSS + 可选 JS + 可选聊天背景图。
///
/// 主题本身只是数据，不会自动生效；必须先绑定到某段聊天，且
/// AppSettings.advancedRenderingEnabled 打开，CSS 才会注入气泡 / 插件文档 /
/// 聊天背景层。
class CustomTheme {
  final String id;
  final String name;
  final String customCss;
  final String customJs;

  /// 主题自带的富文本样式（可选）。为空时使用 App 的默认 `.lt-rich-*`
  /// 样式；非空时注入在默认富文本层之后覆盖它。与 [customCss] 分开，
  /// 气泡 / 背景与富文本可以各自独立定制。
  final String richTextCss;

  /// 主题资源目录内的相对路径，例如 `background.png` 或 `assets/bg.webp`。
  /// 为 null 表示没有选中聊天背景图；主题 CSS 仍可引用 `assets/**`。
  final String? background;

  /// 内置预设：只读、不可覆盖 / 删除；复制成新主题后才是普通用户主题。
  final bool builtIn;

  /// 内置主题指向 Flutter asset bundle 的背景图（例如
  /// `assets/chat_backgrounds/library.jpg`）。只存在于只读预设的内存对象里，
  /// 不写进 JSON；复制成用户主题后必须清空，改为从磁盘资源目录读取。
  final String? bundledAsset;

  const CustomTheme({
    required this.id,
    required this.name,
    this.customCss = '',
    this.customJs = '',
    this.richTextCss = '',
    this.background,
    this.builtIn = false,
    this.bundledAsset,
  });

  bool get hasCss => customCss.trim().isNotEmpty;
  bool get hasJs => customJs.trim().isNotEmpty;
  bool get hasRichTextCss => richTextCss.trim().isNotEmpty;

  /// 是否在 CSS 里显式改顶栏 / 输入栏等原生控件。
  ///
  /// 目前没有内置控件皮肤；这里只认约定的 `.lt-chrome*` /
  /// `.lt-composer*` / `--lt-chrome*` / `--lt-composer*` 钩子。普通气泡
  /// 主题（`.lt-message`）不会被误判成控件样式。
  bool get hasChromeCss {
    final css = customCss.toLowerCase();
    if (css.trim().isEmpty) return false;
    return css.contains('.lt-chrome') ||
        css.contains('.lt-composer') ||
        css.contains('--lt-chrome') ||
        css.contains('--lt-composer');
  }

  bool get hasBackground => (background ?? '').trim().isNotEmpty;
  bool get isBuiltIn => builtIn;

  static const Object _unsetBackground = Object();

  CustomTheme copyWith({
    String? id,
    String? name,
    String? customCss,
    String? customJs,
    String? richTextCss,
    Object? background = _unsetBackground,
    bool? builtIn,
    Object? bundledAsset = _unsetBackground,
  }) => CustomTheme(
    id: id ?? this.id,
    name: name ?? this.name,
    customCss: customCss ?? this.customCss,
    customJs: customJs ?? this.customJs,
    richTextCss: richTextCss ?? this.richTextCss,
    background: identical(background, _unsetBackground)
        ? this.background
        : background as String?,
    builtIn: builtIn ?? this.builtIn,
    bundledAsset: identical(bundledAsset, _unsetBackground)
        ? this.bundledAsset
        : bundledAsset as String?,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'customCss': customCss,
    'customJs': customJs,
    'richTextCss': richTextCss,
    'background': background,
  };

  static CustomTheme? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = (raw['id'] ?? '').toString().trim();
    final name = (raw['name'] ?? '').toString().trim();
    if (id.isEmpty) return null;
    final rawBackground =
        raw['background'] ?? raw['backgroundImage'] ?? raw['backgroundFile'];
    final background = rawBackground == null
        ? null
        : CustomThemeStore.normalizeAssetPath(rawBackground.toString());
    return CustomTheme(
      id: id,
      name: name.isEmpty ? id : name,
      customCss: (raw['customCss'] ?? raw['css'] ?? '').toString(),
      customJs: (raw['customJs'] ?? raw['js'] ?? '').toString(),
      richTextCss: (raw['richTextCss'] ?? raw['richCss'] ?? '').toString(),
      background: background,
    );
  }
}

/// 外观四件套：背景 / 气泡 / 其它控件 / 富文本，可独立设置。
///
/// 主题 zip 可以同时带齐四件，但绑定到聊天时不能再塞成单一 themeId；
/// 每件各自指向一个主题 id（或 null = 用默认）。旧版 `bindings.json`
/// 里的字符串 themeId 用 [fromLegacyThemeId] 展开。
@immutable
class AppearanceParts {
  const AppearanceParts({
    this.backgroundId,
    this.bubblesId,
    this.chromeId,
    this.richTextId,
  });

  final String? backgroundId;
  final String? bubblesId;
  final String? chromeId;
  final String? richTextId;

  bool get isEmpty =>
      (backgroundId == null || backgroundId!.trim().isEmpty) &&
      (bubblesId == null || bubblesId!.trim().isEmpty) &&
      (chromeId == null || chromeId!.trim().isEmpty) &&
      (richTextId == null || richTextId!.trim().isEmpty);

  /// 旧绑定只存一个主题 id：按主题类型拆成四件。
  ///
  /// [theme] 可选：用户主题需要它才能知道有没有背景 / CSS / 富文本；
  /// 内置 id 不用。
  factory AppearanceParts.fromLegacyThemeId(String? id, {CustomTheme? theme}) {
    final trimmed = (id ?? '').trim();
    if (trimmed.isEmpty || trimmed == CustomThemeStore.noThemeId) {
      return const AppearanceParts();
    }
    if (trimmed.startsWith('builtin_bg_')) {
      return AppearanceParts(backgroundId: trimmed, bubblesId: trimmed);
    }
    if (trimmed == 'builtin_fresh' ||
        trimmed == 'builtin_novel' ||
        trimmed == 'builtin_highlight') {
      return AppearanceParts(bubblesId: trimmed);
    }
    final t = theme;
    if (t != null) {
      return AppearanceParts(
        backgroundId:
            (t.hasBackground || (t.bundledAsset ?? '').trim().isNotEmpty)
            ? trimmed
            : null,
        bubblesId: t.hasCss ? trimmed : null,
        richTextId: t.hasRichTextCss ? trimmed : null,
      );
    }
    // 磁盘还没读到时先按「有 CSS」处理，不影响内置。
    return AppearanceParts(bubblesId: trimmed);
  }

  AppearanceParts copyWith({
    Object? backgroundId = _unset,
    Object? bubblesId = _unset,
    Object? chromeId = _unset,
    Object? richTextId = _unset,
  }) => AppearanceParts(
    backgroundId: identical(backgroundId, _unset)
        ? this.backgroundId
        : backgroundId as String?,
    bubblesId: identical(bubblesId, _unset)
        ? this.bubblesId
        : bubblesId as String?,
    chromeId: identical(chromeId, _unset) ? this.chromeId : chromeId as String?,
    richTextId: identical(richTextId, _unset)
        ? this.richTextId
        : richTextId as String?,
  );

  static const Object _unset = Object();

  Map<String, dynamic> toJson() => {
    'backgroundId': backgroundId,
    'bubblesId': bubblesId,
    'chromeId': chromeId,
    'richTextId': richTextId,
  };

  static AppearanceParts? fromJson(Object? raw) {
    if (raw is! Map) return null;
    String? pick(String key) {
      final v = raw[key];
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    return AppearanceParts(
      backgroundId: pick('backgroundId') ?? pick('background'),
      bubblesId: pick('bubblesId') ?? pick('bubbles'),
      chromeId: pick('chromeId') ?? pick('chrome'),
      richTextId: pick('richTextId') ?? pick('richText'),
    );
  }

  /// 兼容旧 API：挑一个代表 id（背景优先，其次气泡）。
  String? get legacyThemeId {
    if (isEmpty) return null;
    final bg = backgroundId?.trim();
    if (bg != null && bg.isNotEmpty) return bg;
    final bub = bubblesId?.trim();
    if (bub != null && bub.isNotEmpty) return bub;
    final rich = richTextId?.trim();
    if (rich != null && rich.isNotEmpty) return rich;
    final chrome = chromeId?.trim();
    if (chrome != null && chrome.isNotEmpty) return chrome;
    return null;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppearanceParts &&
          other.backgroundId == backgroundId &&
          other.bubblesId == bubblesId &&
          other.chromeId == chromeId &&
          other.richTextId == richTextId;

  @override
  int get hashCode =>
      Object.hash(backgroundId, bubblesId, chromeId, richTextId);
}

/// 四件套解析后的实际主题层，聊天页用它组背景 / 气泡 CSS / 富文本。
@immutable
class EffectiveThemeLayers {
  const EffectiveThemeLayers({
    required this.parts,
    this.backgroundTheme,
    this.bubblesTheme,
    this.chromeTheme,
    this.richTextTheme,
    this.explicitNone = false,
  });

  final AppearanceParts parts;
  final CustomTheme? backgroundTheme;
  final CustomTheme? bubblesTheme;
  final CustomTheme? chromeTheme;
  final CustomTheme? richTextTheme;

  /// 用户显式选了「不使用自定义主题」。
  final bool explicitNone;

  bool get isNone =>
      explicitNone ||
      (backgroundTheme == null &&
          bubblesTheme == null &&
          chromeTheme == null &&
          richTextTheme == null);

  /// 气泡 CSS：气泡件优先；否则场景背景自带的半透明气泡。
  String get bubbleCss {
    final bub = bubblesTheme;
    if (bub != null && bub.hasCss) return bub.customCss;
    final bg = backgroundTheme;
    if (bg != null && bg.id.startsWith('builtin_bg_')) {
      return CustomThemeStore.sceneBubbleCss;
    }
    if (bg != null && bg.hasCss) return bg.customCss;
    return '';
  }

  String get richTextCss => richTextTheme?.richTextCss ?? '';

  /// 拼成一个 [CustomTheme]，让现有聊天页 / 背景缓存继续吃单一 theme。
  CustomTheme? get composedTheme {
    if (isNone) return null;
    final bg = backgroundTheme;
    final bub = bubblesTheme;
    final rich = richTextTheme;
    final id =
        bg?.id ??
        bub?.id ??
        rich?.id ??
        chromeTheme?.id ??
        CustomThemeStore.defaultChatThemeId;
    final name = bg?.name ?? bub?.name ?? rich?.name ?? chromeTheme?.name ?? id;
    // 控件件是独立的一层：有自己的 CSS 时追加在气泡 CSS 之后，而不是替换
    // 气泡；同一主题已被气泡件/背景件选用过时不重复追加。
    final bubble = bubbleCss;
    final chrome = chromeTheme;
    final chromeCss =
        chrome != null &&
            chrome.hasChromeCss &&
            chrome.customCss.trim() != bubble.trim()
        ? chrome.customCss
        : '';
    final css = chromeCss.trim().isEmpty
        ? bubble
        : (bubble.trim().isEmpty ? chromeCss : '$bubble\n$chromeCss');
    final js = (bub?.hasJs == true)
        ? bub!.customJs
        : (bg?.hasJs == true ? bg!.customJs : '');
    return CustomTheme(
      id: id,
      name: name,
      customCss: css,
      customJs: js,
      richTextCss: richTextCss,
      background: bg?.background,
      builtIn: bg?.builtIn ?? bub?.builtIn ?? false,
      bundledAsset: bg?.bundledAsset,
    );
  }
}

/// 主题库文件存储：`<docs>/custom_themes/<id>.json`，
/// 每段聊天的绑定放在 `<docs>/custom_themes/bindings.json`。
///
/// 主题资源（聊天背景 / CSS 引用的图片）放在
/// `<docs>/custom_themes/<id>/` 下：[save] / [delete] / [copyTheme] 一起维护。
/// 内置预设不落盘：id 固定、只读，[list] 永远把它们排在用户主题前面。
class CustomThemeStore {
  CustomThemeStore._();

  static const int maxEntries = 2000;
  static const int maxUncompressedBytes = 64 * 1024 * 1024;
  static const int maxSingleFileBytes = 8 * 1024 * 1024;

  static const List<String> backgroundExtensions = [
    'png',
    'jpg',
    'jpeg',
    'webp',
  ];

  /// 场景背景主题共用的半透明气泡。复制主题时会把这段 CSS 一起带走。
  /// 不加 backdrop-filter：Android WebView 上不可靠。
  static const String sceneBubbleCss = r'''
/* 场景气泡：半透明，让背景从图后透出来。 */
.lt-message {
  box-sizing: border-box;
  padding: 10px 14px;
  color: var(--lt-text);
}
.lt-message > :first-child {
  margin-top: 0;
}
.lt-message > :last-child {
  margin-bottom: 0;
}
.lt-message.lt-user {
  background: color-mix(in srgb, var(--lt-primary) 42%, transparent);
  border: 0;
  border-radius: 16px 16px 4px 16px;
}
.lt-message.lt-assistant {
  background: rgba(16, 14, 18, 0.62);
  border: 1px solid rgba(255, 255, 255, 0.14);
  border-radius: 16px 16px 16px 4px;
}
''';

  /// 只读 CSS 预设（无 JS）。它们只在「高级前端渲染」打开且绑定到聊天后，
  /// 作用于 `.lt-message` / `.lt-html-body` / `.lt-message-body` 这些 HTML 面
  /// 以及 `html.lt-chat-bg` 背景层，不碰原生顶栏、输入框和按钮。
  ///
  /// 默认气泡 CSS 先注入，预设再覆盖。裸的「」是文本节点，纯 CSS 选不到；
  /// 这里为了不引入 JS，接受这个限制。
  static const List<CustomTheme> builtins = [
    CustomTheme(
      id: 'builtin_fresh',
      name: '清爽气泡',
      builtIn: true,
      customCss: r'''
/* 清爽气泡：更松的阅读气泡，清楚的紫晕；有聊天背景时靠 --lt-wash-base 变半透明。 */
.lt-message {
  padding: 13px 18px;
  border-radius: 20px;
  line-height: 1.8;
  letter-spacing: 0.01em;
}
.lt-message.lt-user {
  border-radius: 20px 20px 6px 20px;
  background: color-mix(in srgb, var(--lt-primary) 40%, var(--lt-wash-base, var(--lt-surface)));
  border: 0;
}
.lt-message.lt-assistant {
  border-radius: 20px 20px 20px 6px;
  background: color-mix(in srgb, var(--lt-surface) 48%, var(--lt-wash-base, rgba(255, 255, 255, 0.10)));
  border: 1px solid rgba(255, 255, 255, 0.13);
}
.lt-message p {
  margin: 0.6em 0;
}
.lt-message p:first-child {
  margin-top: 0;
}
.lt-message p:last-child {
  margin-bottom: 0;
}
.lt-message li + li {
  margin-top: 0.4em;
}
''',
    ),
    CustomTheme(
      id: 'builtin_novel',
      name: '小说',
      builtIn: true,
      customCss: r'''
/* 小说：扁平阅读版式，去掉气泡填充 / 描边 / 圆角。用户与助手用字色和字重区分。 */
.lt-message,
.lt-message.lt-user,
.lt-message.lt-assistant {
  padding: 2px 4px;
  border: 0;
  border-radius: 0;
  background: transparent;
  line-height: 1.95;
  letter-spacing: 0.01em;
}
.lt-message.lt-user {
  color: color-mix(in srgb, var(--lt-primary) 42%, var(--lt-text));
  font-weight: 500;
}
.lt-message.lt-assistant {
  color: var(--lt-text);
  font-weight: 400;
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
  border-left: 2px solid color-mix(in srgb, var(--lt-primary) 30%, rgba(180, 160, 140, 0.45));
}
html.lt-chat-bg,
body.lt-chat-bg {
  background-color: rgba(42, 32, 24, 0.22);
}
''',
    ),
    CustomTheme(
      id: 'builtin_highlight',
      name: '对话高亮',
      builtIn: true,
      customCss: r'''
/* 对话高亮：气泡本身带强调色；有聊天背景时靠 --lt-wash-base 变半透明。
   裸「」文本节点无法用 CSS 选中；这里只覆盖 HTML 标签，不引入 JS。 */
:root {
  --lt-accent: #7b2fa8;
  --lt-accent-soft: rgba(123, 47, 168, 0.16);
}
@media (prefers-color-scheme: dark) {
  :root {
    --lt-accent: #d7a6ff;
    --lt-accent-soft: rgba(215, 166, 255, 0.20);
  }
}
.lt-message {
  padding: 10px 14px;
}
.lt-message.lt-user {
  border-radius: 16px 16px 4px 16px;
  background: color-mix(in srgb, var(--lt-accent) 38%, var(--lt-wash-base, var(--lt-surface)));
  border: 0;
}
.lt-message.lt-assistant {
  border-radius: 16px 16px 16px 4px;
  background: color-mix(in srgb, var(--lt-accent) 12%, var(--lt-wash-base, var(--lt-surface)));
  border: 1px solid color-mix(in srgb, var(--lt-accent) 48%, transparent);
}
.lt-message blockquote,
.lt-message q {
  margin: 0.55em 0;
  padding: 0.4em 0.8em;
  border-left: 3px solid var(--lt-accent);
  border-radius: 6px;
  background: var(--lt-accent-soft);
}
.lt-message em,
.lt-message i,
.lt-message cite {
  color: var(--lt-accent);
  font-style: italic;
  font-weight: 500;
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
    // 五个只读场景预设：共用半透明场景气泡（无 JS），背景 JPEG 随 App 打包。
    // 背景不进用户主题目录；复制成用户主题时再把 JPEG 和这段 CSS 一起带走。
    CustomTheme(
      id: 'builtin_bg_library',
      name: '图书馆',
      builtIn: true,
      customCss: sceneBubbleCss,
      background: 'background.jpg',
      bundledAsset: 'assets/chat_backgrounds/library.jpg',
    ),
    CustomTheme(
      id: 'builtin_bg_classroom',
      name: '教室',
      builtIn: true,
      customCss: sceneBubbleCss,
      background: 'background.jpg',
      bundledAsset: 'assets/chat_backgrounds/classroom.jpg',
    ),
    CustomTheme(
      id: 'builtin_bg_cafe',
      name: '咖啡馆',
      builtIn: true,
      customCss: sceneBubbleCss,
      background: 'background.jpg',
      bundledAsset: 'assets/chat_backgrounds/cafe.jpg',
    ),
    CustomTheme(
      id: 'builtin_bg_bedroom',
      name: '卧室',
      builtIn: true,
      customCss: sceneBubbleCss,
      background: 'background.jpg',
      bundledAsset: 'assets/chat_backgrounds/bedroom.jpg',
    ),
    CustomTheme(
      id: 'builtin_bg_street',
      name: '雨夜街道',
      builtIn: true,
      customCss: sceneBubbleCss,
      background: 'background.jpg',
      bundledAsset: 'assets/chat_backgrounds/street.jpg',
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

  static Directory _assetDirFor(String id) =>
      Directory('${_root.path}/${_safeFileName(id)}');

  /// 资源相对路径：不许绝对路径、反斜杠、URL scheme、`..` 逃逸。
  static bool isSafeAssetPath(String raw) {
    if (raw.trim().isEmpty) return false;
    if (raw.startsWith('/') || raw.startsWith('\\')) return false;
    if (raw.contains('\\')) return false;
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:').hasMatch(raw)) return false;
    String decoded = raw;
    try {
      decoded = Uri.decodeFull(raw);
    } catch (_) {
      return false;
    }
    if (decoded.contains('\\')) return false;
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:').hasMatch(decoded)) return false;
    for (final part in decoded.replaceAll('\\', '/').split('/')) {
      if (part == '..') return false;
    }
    return true;
  }

  /// 去掉 `./` 前缀并验证；不合法返回 null。
  static String? normalizeAssetPath(String raw) {
    var value = raw.trim().replaceAll('\\', '/');
    while (value.startsWith('./')) {
      value = value.substring(2);
    }
    if (!isSafeAssetPath(value)) return null;
    return value;
  }

  static File? _resolveWithin(Directory root, String relative) {
    if (!isSafeAssetPath(relative)) return null;
    final normalized = relative.replaceAll('\\', '/');
    final file = File(
      '${root.path}${Platform.pathSeparator}'
      '${normalized.replaceAll('/', Platform.pathSeparator)}',
    );
    final rootPath = root.absolute.path.endsWith(Platform.pathSeparator)
        ? root.absolute.path
        : '${root.absolute.path}${Platform.pathSeparator}';
    if (!file.absolute.path.startsWith(rootPath)) return null;
    return file;
  }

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
  ///
  /// [backgroundBytes] 非空时写入 [CustomTheme.background] 指向的文件；
  /// 背景被清空或换名时旧文件会被清理，但 `assets/**` 仍保留给 CSS 引用。
  static Future<void> save(
    CustomTheme theme, {
    Uint8List? backgroundBytes,
  }) async {
    if (theme.builtIn || isBuiltInId(theme.id)) {
      throw StateError('内置预设不能覆盖，请先复制为新的自定义主题');
    }
    await _ensureRoot();
    final existing = await load(theme.id);
    final dir = _assetDirFor(theme.id);
    final rawBackground = (theme.background ?? '').trim();
    String? newBackground;
    if (rawBackground.isNotEmpty) {
      newBackground = normalizeAssetPath(rawBackground);
      if (newBackground == null) {
        throw const FormatException('主题背景图路径不安全');
      }
    }
    // 直接带字节保存但没写相对路径时，落到约定的 background.png。
    if (backgroundBytes != null && newBackground == null) {
      newBackground = 'background.png';
    }
    if (newBackground != null && backgroundBytes != null) {
      final target = _resolveWithin(dir, newBackground);
      if (target == null) {
        throw const FormatException('主题背景图路径不安全');
      }
      await target.parent.create(recursive: true);
      await target.writeAsBytes(backgroundBytes, flush: true);
    }
    final oldBackground = existing?.background;
    if (oldBackground != null && oldBackground != newBackground) {
      final oldFile = _resolveWithin(dir, oldBackground);
      if (oldFile != null && await oldFile.exists()) {
        await oldFile.delete();
      }
    }
    final savedTheme = newBackground == theme.background
        ? theme
        : theme.copyWith(background: newBackground);
    await _writeJson(savedTheme);
    if (!savedTheme.hasBackground) await _pruneEmptyAssetDir(dir);
  }

  static Future<void> _writeJson(CustomTheme theme) async {
    await _ensureRoot();
    await _fileFor(theme.id).writeAsString(jsonEncode(theme.toJson()));
  }

  /// 相册「上传背景」：把图片字节写进用户主题目录，返回可立即选中的主题。
  ///
  /// id 稳定为 `user_bg_<timestamp>`（可显式传入便于测试）；读取名优先用
  /// 文件名，去掉扩展名后为空则用「背景」。自定义 CSS 留空，只当背景图用。
  static Future<CustomTheme> saveUploadedBackground({
    required Uint8List bytes,
    String? fileName,
    String? id,
  }) async {
    if (bytes.isEmpty) {
      throw const FormatException('背景图为空');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final rawId = (id ?? '').trim();
    final themeId = rawId.isEmpty ? 'user_bg_$now' : rawId;
    if (isBuiltInId(themeId)) {
      throw StateError('不能覆盖内置预设');
    }
    final rawName = (fileName ?? '')
        .replaceAll('\\', '/')
        .split('/')
        .last
        .trim();
    final dot = rawName.lastIndexOf('.');
    final base = (dot > 0 ? rawName.substring(0, dot) : rawName).trim();
    final theme = CustomTheme(
      id: themeId,
      name: base.isEmpty ? '背景' : base,
      background: 'background.png',
    );
    await save(theme, backgroundBytes: bytes);
    return (await load(themeId)) ?? theme;
  }

  /// 把主题包里的资源写成主题资源目录；重复导入时整体替换旧资源。
  static Future<void> _replaceAssets(
    String id,
    Map<String, Uint8List> assets,
  ) async {
    final dir = _assetDirFor(id);
    if (await dir.exists()) await dir.delete(recursive: true);
    if (assets.isEmpty) return;
    await dir.create(recursive: true);
    for (final entry in assets.entries) {
      final target = _resolveWithin(dir, entry.key);
      if (target == null || entry.value.length > maxSingleFileBytes) continue;
      await target.parent.create(recursive: true);
      await target.writeAsBytes(entry.value, flush: true);
    }
  }

  /// 复制主题（内置或用户主题）：资源目录一起复制，新 id 必须是用户主题。
  static Future<CustomTheme> copyTheme(
    CustomTheme source, {
    String? id,
    String? name,
  }) async {
    final targetId = (id ?? '').trim().isEmpty ? newThemeId() : id!.trim();
    if (isBuiltInId(targetId)) {
      throw StateError('不能复制到内置预设 id');
    }
    final target = source.copyWith(
      id: targetId,
      name: (name ?? source.name).trim().isEmpty
          ? source.name
          : (name ?? source.name).trim(),
      builtIn: false,
      // 用户主题从磁盘资源目录读，绝不携带 asset bundle 指针。
      bundledAsset: null,
      background: source.hasBackground
          ? source.background
          : ((source.bundledAsset ?? '').trim().isEmpty
                ? null
                : 'background.jpg'),
    );
    await _ensureRoot();
    // 目标 id 若已有旧 JSON，先删掉，避免 save() 的旧背景清理误删刚复制的资源。
    final staleJson = _fileFor(target.id);
    if (await staleJson.exists()) await staleJson.delete();
    final sourceDir = _assetDirFor(source.id);
    final targetDir = _assetDirFor(target.id);
    var copiedFromDisk = false;
    if (target.id != source.id) {
      if (await targetDir.exists()) await targetDir.delete(recursive: true);
      if (await sourceDir.exists()) {
        await for (final entity in sourceDir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is! File) continue;
          final relative = entity.path.substring(sourceDir.path.length + 1);
          if (!isSafeAssetPath(relative)) continue;
          final targetFile = _resolveWithin(targetDir, relative);
          if (targetFile == null) continue;
          await targetFile.parent.create(recursive: true);
          await entity.copy(targetFile.path);
          copiedFromDisk = true;
        }
      }
    }
    // 内置场景主题没有磁盘资源；把 App 打包的 JPEG 落成新主题的 background.jpg。
    final bundled = (source.bundledAsset ?? '').trim();
    if (!copiedFromDisk && bundled.isNotEmpty) {
      final bytes = await _loadBundledAsset(bundled);
      final relative = normalizeAssetPath(target.background ?? '');
      if (bytes != null && relative != null) {
        final targetFile = _resolveWithin(targetDir, relative);
        if (targetFile != null) {
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes(bytes, flush: true);
        }
      }
    }
    await save(target);
    return (await load(target.id)) ?? target;
  }

  static Future<void> delete(String id) async {
    if (isBuiltInId(id)) return;
    final file = _fileFor(id);
    if (await file.exists()) await file.delete();
    final dir = _assetDirFor(id);
    if (await dir.exists()) await dir.delete(recursive: true);
    final map = await _readBindings();
    var changed = false;
    for (final entry in map.entries.toList(growable: false)) {
      final parts = entry.value;
      var next = parts;
      if (parts.backgroundId == id) {
        next = next.copyWith(backgroundId: null);
      }
      if (parts.bubblesId == id) {
        next = next.copyWith(bubblesId: null);
      }
      if (parts.chromeId == id) {
        next = next.copyWith(chromeId: null);
      }
      if (parts.richTextId == id) {
        next = next.copyWith(richTextId: null);
      }
      if (next != parts) {
        changed = true;
        if (next.isEmpty) {
          map.remove(entry.key);
        } else {
          map[entry.key] = next;
        }
      }
    }
    if (changed) await _writeBindings(map);
  }

  /// 主题背景图在磁盘上的文件：内置预设、缺背景、路径不安全或文件不存在
  /// 都返回 null。只用于预览；聊天 / 首页背景仍走 [loadAssetDataUris] 的
  /// `data:` URI 路径，避免两套加载逻辑分叉。
  static File? backgroundImageFile(CustomTheme theme) {
    if (theme.isBuiltIn || isBuiltInId(theme.id)) return null;
    final raw = (theme.background ?? '').trim();
    if (raw.isEmpty) return null;
    final file = _resolveWithin(_assetDirFor(theme.id), raw);
    if (file == null || !file.existsSync()) return null;
    return file;
  }

  /// 读取一个主题资源文件；路径不合法 / 文件不存在返回 null。
  static Future<Uint8List?> readAssetBytes(
    String id,
    String? relativePath,
  ) async {
    final raw = (relativePath ?? '').trim();
    if (raw.isEmpty) return null;
    final file = _resolveWithin(_assetDirFor(id), raw);
    if (file == null || !await file.exists()) return null;
    try {
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  /// 主题资源 → `data:` URI 映射，交给文档拼装重写 CSS 里的 `url(...)`。
  ///
  /// 内置场景主题没有磁盘资源目录：直接从 Flutter asset bundle 读 JPEG，
  /// 生成与 [CustomTheme.background] 同 key 的 data URI，聊天背景层才能取到。
  static Future<Map<String, String>> loadAssetDataUris(String id) async {
    final builtin = builtinById(id);
    if (builtin != null) {
      final relative = (builtin.background ?? '').trim();
      final bundled = (builtin.bundledAsset ?? '').trim();
      if (relative.isEmpty || bundled.isEmpty) return const <String, String>{};
      final bytes = await _loadBundledAsset(bundled);
      if (bytes == null) return const <String, String>{};
      return {
        relative: 'data:${_mimeFor(relative)};base64,${base64Encode(bytes)}',
      };
    }
    final dir = _assetDirFor(id);
    if (!await dir.exists()) return const <String, String>{};
    final out = <String, String>{};
    var total = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final relative = entity.path
          .substring(dir.path.length + 1)
          .replaceAll(Platform.pathSeparator, '/');
      if (!isSafeAssetPath(relative)) continue;
      try {
        final bytes = await entity.readAsBytes();
        if (bytes.isEmpty || bytes.length > maxSingleFileBytes) continue;
        total += bytes.length;
        if (total > maxUncompressedBytes) break;
        out[relative] =
            'data:${_mimeFor(relative)};base64,'
            '${base64Encode(bytes)}';
      } catch (_) {
        // 单个坏文件跳过
      }
    }
    return out;
  }

  static Future<void> _pruneEmptyAssetDir(Directory dir) async {
    try {
      if (!await dir.exists()) return;
      if (await dir.list().isEmpty) await dir.delete(recursive: true);
    } catch (_) {
      // 清理失败不影响主题本身
    }
  }

  /// 读取 App 打包的资源（只读内置背景）。失败 / 过大返回 null。
  static Future<Uint8List?> _loadBundledAsset(String path) async {
    final raw = path.trim();
    if (raw.isEmpty) return null;
    try {
      final data = await rootBundle.load(raw);
      if (data.lengthInBytes <= 0 || data.lengthInBytes > maxSingleFileBytes) {
        return null;
      }
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } catch (_) {
      return null;
    }
  }

  static String _mimeFor(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    if (lower.endsWith('.css')) return 'text/css';
    if (lower.endsWith('.js')) return 'text/javascript';
    if (lower.endsWith('.woff2')) return 'font/woff2';
    if (lower.endsWith('.woff')) return 'font/woff';
    if (lower.endsWith('.ttf')) return 'font/ttf';
    return 'application/octet-stream';
  }

  // ------------------------------------------------------- 每聊天绑定 --

  /// 绑定表的内存快照。null = 还没从磁盘读过（首帧保持旧版「上次背景」语义）。
  static Map<String, AppearanceParts>? _bindingsCache;

  static Future<void>? _bindingsHydrating;

  /// 绑定表是否已经 hydrate：首帧背景据此决定走当前默认 / 绑定还是旧缓存。
  static bool get bindingsHydrated => _bindingsCache != null;

  /// 同步读取一段聊天的绑定覆盖；未 hydrate / 未绑定都返回 null。
  ///
  /// 显式「不用主题」存的是空 [AppearanceParts]，与「没有覆盖」的 null
  /// 不同，调用方据此区分。
  static AppearanceParts? partsOverrideForChatSync(String chatId) {
    final key = chatId.trim();
    if (key.isEmpty) return null;
    return _bindingsCache?[key];
  }

  /// 启动时把绑定表读进内存；之后 [partsOverrideForChatSync] 不再碰磁盘。
  static Future<void> hydrateBindings() async {
    final running = _bindingsHydrating;
    if (running != null) {
      await running;
      return;
    }
    final future = _readBindingsFromDisk();
    _bindingsHydrating = future;
    try {
      final map = await future;
      _bindingsCache = map;
    } finally {
      if (identical(_bindingsHydrating, future)) _bindingsHydrating = null;
    }
  }

  /// 测试用：清掉内存绑定表，隔离不同用例的磁盘目录。
  @visibleForTesting
  static void resetBindingsCacheForTest() {
    _bindingsCache = null;
    _bindingsHydrating = null;
  }

  static Future<Map<String, AppearanceParts>> _readBindings() async {
    final cached = _bindingsCache;
    if (cached != null) return Map<String, AppearanceParts>.of(cached);
    await hydrateBindings();
    final loaded = _bindingsCache;
    return loaded == null
        ? <String, AppearanceParts>{}
        : Map<String, AppearanceParts>.of(loaded);
  }

  static Future<Map<String, AppearanceParts>> _readBindingsFromDisk() async {
    if (!await _bindings.exists()) return <String, AppearanceParts>{};
    try {
      final raw = jsonDecode(await _bindings.readAsString());
      if (raw is! Map) return <String, AppearanceParts>{};
      final out = <String, AppearanceParts>{};
      var hadLegacy = false;
      for (final entry in raw.entries) {
        final key = entry.key.toString();
        final value = entry.value;
        if (value is String) {
          hadLegacy = true;
          final id = value.trim();
          if (id.isEmpty) continue;
          if (isNoThemeId(id)) {
            out[key] = const AppearanceParts();
            continue;
          }
          final theme = await load(id);
          out[key] = AppearanceParts.fromLegacyThemeId(id, theme: theme);
          continue;
        }
        final parts = AppearanceParts.fromJson(value);
        if (parts == null) continue;
        out[key] = parts;
      }
      if (hadLegacy) {
        await _writeBindings(out);
      }
      return out;
    } catch (_) {
      return <String, AppearanceParts>{};
    }
  }

  static Future<void> _writeBindings(Map<String, AppearanceParts> map) async {
    // 先更新内存快照：同步 peek 必须立刻看到刚写入的绑定。
    _bindingsCache = Map<String, AppearanceParts>.of(map);
    await _ensureRoot();
    final encoded = {for (final e in map.entries) e.key: e.value.toJson()};
    await _bindings.writeAsString(jsonEncode(encoded));
  }

  /// 未绑定聊天在高级渲染下使用的默认主题（图书馆）。
  static const String defaultChatThemeId = 'builtin_bg_library';

  /// 用户在选择器里点了「不使用自定义主题」：不要回落到默认图书馆。
  static const String noThemeId = '__lt_no_theme__';

  static bool isNoThemeId(String? id) => id == noThemeId;

  /// 这段聊天当前绑定的主题 id（兼容旧 API）；没有则 null。
  /// 显式关闭时为 [noThemeId]。
  static Future<String?> themeIdForChat(String chatId) async {
    if (chatId.trim().isEmpty) return null;
    final map = await _readBindings();
    if (!map.containsKey(chatId)) return null;
    final parts = map[chatId]!;
    if (parts.isEmpty) return noThemeId;
    return parts.legacyThemeId;
  }

  /// 这段聊天的四件套覆盖；没有覆盖返回 null（走 App 默认）。
  static Future<AppearanceParts?> partsOverrideForChat(String chatId) async {
    if (chatId.trim().isEmpty) return null;
    final map = await _readBindings();
    if (!map.containsKey(chatId)) return null;
    return map[chatId];
  }

  /// 绑定主题；传 null / 空串 = 清除绑定（新聊天将回落到默认图书馆）。
  /// 传 [noThemeId] = 显式不用主题。
  static Future<void> bindChat(String chatId, String? themeId) async {
    if (chatId.trim().isEmpty) return;
    final map = await _readBindings();
    if (themeId == null || themeId.trim().isEmpty) {
      map.remove(chatId);
    } else if (isNoThemeId(themeId)) {
      map[chatId] = const AppearanceParts();
    } else {
      final theme = await load(themeId);
      map[chatId] = AppearanceParts.fromLegacyThemeId(themeId, theme: theme);
    }
    await _writeBindings(map);
  }

  /// 写入整套四件（null = 清除覆盖，走 App 默认）。
  static Future<void> bindChatParts(
    String chatId,
    AppearanceParts? parts,
  ) async {
    if (chatId.trim().isEmpty) return;
    final map = await _readBindings();
    if (parts == null) {
      map.remove(chatId);
    } else {
      map[chatId] = parts;
    }
    await _writeBindings(map);
  }

  /// 只改四件中的一件，其它件保持（没有覆盖时从当前有效套件拷贝）。
  static Future<void> setChatPart(
    String chatId, {
    String? backgroundId,
    String? bubblesId,
    String? chromeId,
    String? richTextId,
    bool clearBackground = false,
    bool clearBubbles = false,
    bool clearChrome = false,
    bool clearRichText = false,
  }) async {
    if (chatId.trim().isEmpty) return;
    // 只改覆盖层：缺的件继续继承 App 默认，不要把默认写死进这段聊天。
    final current =
        await partsOverrideForChat(chatId) ?? const AppearanceParts();
    var next = current;
    if (clearBackground) {
      next = next.copyWith(backgroundId: null);
    } else if (backgroundId != null) {
      next = next.copyWith(backgroundId: backgroundId);
    }
    if (clearBubbles) {
      next = next.copyWith(bubblesId: null);
    } else if (bubblesId != null) {
      next = next.copyWith(bubblesId: bubblesId);
    }
    if (clearChrome) {
      next = next.copyWith(chromeId: null);
    } else if (chromeId != null) {
      next = next.copyWith(chromeId: chromeId);
    }
    if (clearRichText) {
      next = next.copyWith(richTextId: null);
    } else if (richTextId != null) {
      next = next.copyWith(richTextId: richTextId);
    }
    await bindChatParts(chatId, next);
  }

  /// App 默认四件套（背景默认图书馆）。
  static AppearanceParts appDefaultParts() {
    // 延迟读 AppSettings，避免循环导入时初始化问题：storage 已导入。
    return AppearanceParts(
      backgroundId: AppSettings.defaultBackgroundId,
      bubblesId: AppSettings.defaultBubblesId,
      chromeId: AppSettings.defaultChromeId,
      richTextId: AppSettings.defaultRichTextId,
    );
  }

  /// 有效四件套：聊天覆盖优先，否则 App 默认。显式「不用主题」返回空套。
  ///
  /// 背景件指向已删除 / 不存在的主题（含已移除的 `builtin_bg_tatami`）时
  /// 回落到默认图书馆，避免旧绑定留下空白背景。
  static Future<AppearanceParts> resolveForChat(String chatId) async {
    final override = await partsOverrideForChat(chatId);
    final AppearanceParts parts;
    if (override != null) {
      // 空套 = 显式不用主题；非空 = 用户自选（缺的件再补 App 默认）。
      if (override.isEmpty) return const AppearanceParts();
      final defaults = appDefaultParts();
      parts = AppearanceParts(
        backgroundId: override.backgroundId ?? defaults.backgroundId,
        bubblesId: override.bubblesId ?? defaults.bubblesId,
        chromeId: override.chromeId ?? defaults.chromeId,
        richTextId: override.richTextId ?? defaults.richTextId,
      );
    } else {
      parts = appDefaultParts();
    }
    final backgroundId = parts.backgroundId;
    if (backgroundId == null ||
        backgroundId.trim().isEmpty ||
        isNoThemeId(backgroundId)) {
      return parts;
    }
    if (await load(backgroundId) != null) return parts;
    return parts.copyWith(backgroundId: defaultChatThemeId);
  }

  static Future<CustomTheme?> _loadPart(String? id) async {
    final trimmed = (id ?? '').trim();
    if (trimmed.isEmpty || isNoThemeId(trimmed)) return null;
    return load(trimmed);
  }

  /// 解析四件套并装载各层主题。
  static Future<EffectiveThemeLayers> loadEffectiveThemeLayers(
    String chatId,
  ) async {
    final override = await partsOverrideForChat(chatId);
    if (override != null && override.isEmpty) {
      return const EffectiveThemeLayers(
        parts: AppearanceParts(),
        explicitNone: true,
      );
    }
    final parts = await resolveForChat(chatId);
    return EffectiveThemeLayers(
      parts: parts,
      backgroundTheme: await _loadPart(parts.backgroundId),
      bubblesTheme: await _loadPart(parts.bubblesId),
      chromeTheme: await _loadPart(parts.chromeId),
      richTextTheme: await _loadPart(parts.richTextId),
    );
  }

  /// 直接取这段聊天绑定的主题；未绑定 / 显式关闭 / 文件丢失都返回 null。
  /// 默认图书馆请用 [loadEffectiveForChat]。
  static Future<CustomTheme?> loadForChat(String chatId) async {
    final id = await themeIdForChat(chatId);
    if (id == null || isNoThemeId(id)) return null;
    return load(id);
  }

  /// 高级渲染下这段聊天实际使用的主题：四件套合成；显式「不使用」返回 null。
  static Future<CustomTheme?> loadEffectiveForChat(String chatId) async {
    final layers = await loadEffectiveThemeLayers(chatId);
    return layers.composedTheme;
  }

  // -------------------------------------------------------- 导入 / 导出 --

  /// 从 zip / .ltp 导入主题：根目录（或包一层文件夹）里要有
  /// manifest.json（可选）与 custom.css；custom.js 可选。
  ///
  /// 背景图接受根目录的 `background.png|jpg|jpeg|webp`，资源接受
  /// `assets/**`；不安全路径（`..`、绝对路径、scheme、反斜杠）直接跳过。
  ///
  /// 返回新主题；内容不合法时抛 [FormatException]（中文提示，界面直接显示）。
  static Future<CustomTheme> importZipBytes(Uint8List bytes) async {
    if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B) {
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

    // 资源：根背景图 + assets/**，只收安全相对路径。
    final assets = <String, Uint8List>{};
    String? backgroundFile;
    for (final f in files) {
      final relative = _assetRelative(f.name, prefix);
      if (relative == null) continue;
      final lower = relative.toLowerCase();
      final isRootBackground =
          !relative.contains('/') &&
          RegExp(r'^background\.(png|jpe?g|webp)$').hasMatch(lower);
      final isAssetDir = lower.startsWith('assets/') && relative.length > 7;
      if (!isRootBackground && !isAssetDir) continue;
      final data = _entryBytes(f);
      if (data.isEmpty) continue;
      assets[relative] = data;
      if (isRootBackground) backgroundFile = relative;
    }

    final rawId = (manifest['id'] ?? '').toString().trim();
    final rawName = (manifest['name'] ?? '').toString().trim();
    if (rawId.isNotEmpty && isBuiltInId(rawId)) {
      throw const FormatException('内置预设不能被导入覆盖');
    }
    final theme = CustomTheme(
      id: rawId.isEmpty ? newThemeId() : rawId,
      name: rawName.isEmpty ? '导入的主题' : rawName,
      customCss: css,
      customJs: js,
      background: backgroundFile,
    );
    await _replaceAssets(theme.id, assets);
    // 资源目录已整体替换，直接写 JSON，避免 save() 再用旧背景路径清理新资源。
    await _writeJson(theme);
    return theme;
  }

  static String _normalizeEntryName(String raw) =>
      raw.replaceAll('\\', '/').replaceAll(RegExp(r'^/+'), '');

  /// zip 条目 → 去掉可选根目录前缀后的安全相对路径。
  static String? _assetRelative(String raw, String prefix) {
    final name = raw.replaceAll('\\', '/');
    if (name.isEmpty || name.startsWith('/')) return null;
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:').hasMatch(name)) return null;
    if (!isSafeAssetPath(name)) return null;
    if (prefix.isEmpty) return name;
    if (!name.startsWith('$prefix/')) return null;
    return name.substring(prefix.length + 1);
  }

  static String _rootPrefix(Iterable<String> names) {
    final list = names.toList();
    if (list.contains('manifest.json') ||
        list.contains('custom.css') ||
        list.contains('theme.css')) {
      return '';
    }
    final tops = <String>{};
    for (final name in list) {
      final slash = name.indexOf('/');
      if (slash <= 0) return '';
      final top = name.substring(0, slash);
      if (name == '$top/manifest.json' ||
          name == '$top/custom.css' ||
          name == '$top/theme.css') {
        tops.add(top);
      }
    }
    return tops.length == 1 ? tops.first : '';
  }

  static String _entryText(ArchiveFile file) {
    try {
      final bytes = Uint8List.fromList(
        List<int>.from(file.content as List<int>),
      );
      final text = utf8.decode(bytes, allowMalformed: true);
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
}
