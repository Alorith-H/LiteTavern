import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'rich_text.dart';

/// 高级前端渲染（v0.50.0）的纯 Dart 决策与文档拼装。
///
/// 这里不碰 Widget / WebView，方便在 VM 测试里验证：
/// - 什么时候把一条消息当 HTML 渲染；
/// - 什么时候允许气泡 / 主题 / 插件里的 JS；
/// - CSP 具体长什么样；
/// - 包进完整 HTML 文档时的字体、颜色、主题 CSS。
///
/// 安全边界（与 Tavo 的效果对齐，不复制其实现）：
/// - 消息 HTML 只拿到一个 `loadHtmlString` 出来的静态文档，没有
///   JavaScriptChannel，因此读不到 AppSettings、API Key、Storage 或别的聊天。
/// - CSP 默认 `default-src 'none'`，只在允许 JS 时放开 inline script；
///   测高脚本用一次性 nonce，消息 / 主题自己的 `<script>` 仍然跑不起来。
///   仍然禁止网络连接、框架与外部图片（`img-src data:`）。
/// - 某些 WebView 引擎可能不严格履行 meta CSP（尤其 `<img src="https://…">`
///   这类子资源），所以这里的意图是「尽量收紧」，而不是保证绝对断网；
///   真正的密钥隔离靠「不暴露任何原生通道」。
class AdvancedRendering {
  AdvancedRendering._();

  /// 视为「像 HTML」的成对标签。刻意只收常见排版标签，
  /// 避免把 `a < b`、markdown 列表、`*动作*` 之类误判成网页。
  static final RegExp _pairTag = RegExp(
    r'<\s*(div|span|p|style|table|thead|tbody|tr|td|th|ul|ol|li|'
    r'h[1-6]|strong|em|b|i|u|a|pre|code|blockquote|section|article|'
    r'details|summary|svg|font|center)\b[^>]*>[\s\S]*?<\s*/\s*\1\s*>',
    caseSensitive: false,
  );

  /// 无需闭合的标签：要求带属性或显式自闭合，减少「顺便提到 <br>」的误判。
  static final RegExp _voidTag = RegExp(
    r'<\s*(br|hr|img|source|input|video|audio|iframe)\b[^>]*?/?>',
    caseSensitive: false,
  );

  /// 代码围栏里的标签是示例，不按网页渲染。
  static final RegExp _fencedCode = RegExp(r'```[\s\S]*?```');

  /// 测量脚本在页面里的入口名；原生测高只调用它。
  static const String measureHeightFunction = '__ltMeasureHeight';

  /// 保守判断一段显示文本是不是真的带 HTML 标签。
  ///
  /// 例：
  /// - `这是一行有 <span style="color: red">红色</span> 的字` → true
  /// - `*她笑了笑* 「你来啦」` → false
  /// - `a < b && c > d` → false
  /// - `用 <div> 包起来`（只有提及、无闭合）→ false
  static bool looksLikeHtml(String text) {
    if (text.trim().isEmpty) return false;
    final probe = text.replaceAll(_fencedCode, ' ');
    if (_pairTag.hasMatch(probe)) return true;
    // 空标签 `<br>` 太容易出现在说明文字里；带属性或 `<img ...>` 才认。
    for (final m in _voidTag.allMatches(probe)) {
      final raw = m.group(0) ?? '';
      final lower = raw.toLowerCase();
      if (lower.startsWith('<img') ||
          lower.startsWith('<iframe') ||
          raw.contains('=') ||
          raw.endsWith('/>')) {
        return true;
      }
    }
    return false;
  }

  /// 是否应该把这条消息交给离屏 HTML 渲染。
  ///
  /// 主题绑定不再无条件把纯文本塞进 WebView：内置主题 / 场景主题由
  /// Flutter 气泡映射（见 `FlutterBubbleStyle`）。只有真实 HTML，或
  /// [themeIsUserCss] 为 true 且用户 CSS 真的写了 `.lt-message` 规则时，
  /// 纯文本才走 HTML 图片路径。
  static bool shouldRenderMessageHtml({
    required String text,
    required bool advancedRenderingEnabled,
    bool themeBound = false,
    bool themeIsUserCss = false,
    String themeCss = '',
  }) {
    if (!advancedRenderingEnabled) return false;
    if (looksLikeHtml(text)) return true;
    return themeBound && themeIsUserCss && themeCssStylesBubbles(themeCss);
  }

  /// 主题 CSS 是否真的写了 `.lt-message` 气泡规则。
  ///
  /// 只查规则块的选择器，注释 / 只画 `html.lt-chat-bg` 或 `body` 的背景
  /// 不算。用户自己写了气泡规则时无法可靠映射成 Flutter 样式，走图片渲染。
  static bool themeCssStylesBubbles(String css) {
    if (css.trim().isEmpty) return false;
    final clean = css.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), ' ');
    final rule = RegExp(r'([^{}]+)\{([^{}]*)\}');
    for (final match in rule.allMatches(clean)) {
      final selector = match.group(1) ?? '';
      for (final raw in selector.split(',')) {
        if (RegExp(r'\.lt-message(?![\w-])').hasMatch(raw.trim())) {
          return true;
        }
      }
    }
    return false;
  }

  /// 取 HTML 的可见文本（去掉标签 / style / script，解码常见实体）。
  static String plainTextFromHtml(String html) => _visibleText(html);

  /// 消息里唯一的 http(s) 链接；0 个或多个时返回 null。
  static String? singleHttpLink(String text) {
    final re = RegExp("https?://[^\\s<>\"'`]+", caseSensitive: false);
    final links = <String>{};
    for (final match in re.allMatches(text)) {
      var link = match.group(0)!.trim();
      // 紧贴中文标点 / 句末标点时去掉尾随符号（URL 本身允许括号，保守处理）。
      link = link.replaceFirst(RegExp(r'[.,;:!?，。；：！？）)】》]+$'), '');
      if (link.isEmpty) continue;
      final uri = Uri.tryParse(link);
      if (uri == null) continue;
      final scheme = uri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') continue;
      links.add(link);
    }
    return links.length == 1 ? links.first : null;
  }

  /// 纯文本 → 安全 HTML 片段：转义标记字符，换行变成 `<br>`。
  ///
  /// 用户 CSS 自定义气泡时纯文本也要进 WebView；不转义的话 `a < b`
  /// 会被当成标签。
  static String escapePlainTextAsHtml(String text) {
    final escaped = text
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
    return escaped
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\n', '<br>');
  }

  /// 富文本 / Markdown → 带命名空间的 HTML 片段。
  ///
  /// 高级前端渲染把纯文本交给 WebView 时，主题 CSS 只会画气泡壳；正文仍需
  /// 按 v0.47 的 [parseRichText] 排出来（强调、动作、台词、引用、列表、
  /// 代码、表格、链接）。这里逐块转换，所有文本节点都先转义，代码块里的
  /// `a < b` 不会变成标签；样式类统一用 `lt-rich-*`，与气泡 / 背景 CSS 分层。
  static String richTextToHtml(String text) {
    final blocks = parseRichText(text);
    final out = StringBuffer();
    for (final block in blocks) {
      out.write(_richBlockToHtml(block));
    }
    return out.toString();
  }

  /// 气泡正文的最终 HTML：真实 HTML 原样保留，纯文本按设置走富文本或转义。
  ///
  /// - [looksLikeHtml] 为 true：绝不跑 `parseRichText`，避免破坏用户 HTML；
  /// - 富文本开关开：`richTextToHtml`（语义标签 + `.lt-rich-*`）；
  /// - 关：沿用 [escapePlainTextAsHtml]（转义 + `<br>`）。
  static String messageBodyHtml(String text, {required bool richTextEnabled}) {
    if (looksLikeHtml(text)) return text;
    if (richTextEnabled) return richTextToHtml(text);
    return escapePlainTextAsHtml(text);
  }

  static String _richBlockToHtml(RichBlock block) {
    switch (block.type) {
      case RichBlockType.heading:
        final level = block.level.clamp(1, 6);
        return '<div class="lt-rich-block lt-rich-heading lt-rich-h$level">'
            '${_richSpansToHtml(block.spans)}</div>';
      case RichBlockType.codeBlock:
        return '<pre class="lt-rich-block lt-rich-code"><code>'
            '${_escapeHtml(block.code)}</code></pre>';
      case RichBlockType.quote:
        return '<div class="lt-rich-block lt-rich-quote">'
            '${_richSpansToHtml(block.spans)}</div>';
      case RichBlockType.bullet:
        final indent = block.level < 0 ? 0 : block.level * 12;
        return '<div class="lt-rich-block lt-rich-bullet" '
            'style="--lt-rich-indent: ${indent}px">'
            '<span class="lt-rich-marker">•</span>'
            '<span class="lt-rich-text">'
            '${_richSpansToHtml(block.spans)}</span></div>';
      case RichBlockType.numbered:
        final indent = block.level < 0 ? 0 : block.level * 12;
        return '<div class="lt-rich-block lt-rich-numbered" '
            'style="--lt-rich-indent: ${indent}px">'
            '<span class="lt-rich-marker">${_escapeHtml(block.prefix)}.</span>'
            '<span class="lt-rich-text">'
            '${_richSpansToHtml(block.spans)}</span></div>';
      case RichBlockType.divider:
        return '<div class="lt-rich-block lt-rich-divider"></div>';
      case RichBlockType.table:
        return _richTableToHtml(block);
      case RichBlockType.paragraph:
        return '<div class="lt-rich-block lt-rich-p">'
            '${_richSpansToHtml(block.spans)}</div>';
    }
  }

  static String _richSpansToHtml(List<RichSpan> spans) {
    final out = StringBuffer();
    for (final span in spans) {
      out.write(_richSpanToHtml(span));
    }
    return out.toString();
  }

  static String _richSpanToHtml(RichSpan span) {
    final classes = <String>[];
    if (span.bold) classes.add('lt-rich-bold');
    if (span.italic) classes.add('lt-rich-action');
    if (span.dialogue) classes.add('lt-rich-dialogue');
    if (span.strike) classes.add('lt-rich-strike');
    if (span.code) classes.add('lt-rich-code-inline');
    final href = span.url == null ? null : _safeHttpUrl(span.url!);
    if (span.url != null) classes.add('lt-rich-link');

    final content = _escapeHtml(
      span.text.replaceAll('\r\n', '\n').replaceAll('\r', '\n'),
    ).replaceAll('\n', '<br>');
    final classAttr = classes.isEmpty ? '' : ' class="${classes.join(' ')}"';
    if (href != null) {
      return '<a$classAttr href="${_escapeHtml(href)}">$content</a>';
    }
    // 非 http(s) 链接（javascript: / file: / intent: 等）只保留样式，
    // 不生成可导航的 href；WebView 的导航守卫也不会放行。
    if (classes.isEmpty) return content;
    return '<span$classAttr>$content</span>';
  }

  static String _richTableToHtml(RichBlock block) {
    final rows = StringBuffer();
    for (var r = 0; r < block.rows.length; r++) {
      final header = r == 0;
      rows.write(
        '<tr class="lt-rich-tr${header ? ' lt-rich-tr-header' : ''}">',
      );
      for (final span in block.rows[r]) {
        final tag = header ? 'th' : 'td';
        final cls = header ? 'lt-rich-th' : 'lt-rich-td';
        rows.write('<$tag class="$cls">');
        rows.write(_richSpanToHtml(header ? span.boldCopy() : span));
        rows.write('</$tag>');
      }
      rows.write('</tr>');
    }
    return '<table class="lt-rich-block lt-rich-table"><tbody>'
        '$rows</tbody></table>';
  }

  /// 链接只允许 http / https；其余 scheme 保留文字样式但不生成 href。
  static String? _safeHttpUrl(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return null;
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    return value;
  }

  /// HTML 文本节点 / 属性值转义。引号也转，防止属性提前闭合。
  static String _escapeHtml(String text) => text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  /// 气泡内 JS 必须同时满足：总开关开 + 气泡 JS 开关开。
  static bool shouldEnableMessageJs({
    required bool advancedRenderingEnabled,
    required bool bubbleJavascriptEnabled,
  }) => advancedRenderingEnabled && bubbleJavascriptEnabled;

  /// 主题 JS 必须同时满足：总开关开 + 主题脚本开关开。
  /// 气泡 JS 开关不参与，二者彼此独立。
  static bool shouldEnableThemeJs({
    required bool advancedRenderingEnabled,
    required bool themeJavascriptEnabled,
  }) => advancedRenderingEnabled && themeJavascriptEnabled;

  /// 插件脚本：总开关开 + 插件已启用即可，不受气泡 JS 开关控制。
  static bool shouldEnablePluginJs({
    required bool advancedRenderingEnabled,
    required bool pluginEnabled,
  }) => advancedRenderingEnabled && pluginEnabled;

  /// 气泡 / 插件文档的 CSP。
  ///
  /// [allowScripts] 为 true 时只放开 `script-src 'unsafe-inline'`；
  /// 网络、frame、object、表单仍然全部禁止。
  ///
  /// [nonce] 只用于「用户脚本关着、但需要跑 App 自己的测高脚本」：
  /// 此时只允许带这个 nonce 的脚本，页面里普通 `<script>` 和内联事件
  /// 仍然被 CSP 挡住。
  static String contentSecurityPolicy({
    required bool allowScripts,
    String? nonce,
  }) {
    final script = allowScripts
        ? "script-src 'unsafe-inline'"
        : (nonce != null && nonce.trim().isNotEmpty
              ? "script-src 'nonce-${nonce.trim()}'"
              : "script-src 'none'");
    return "default-src 'none'; img-src data:; style-src 'unsafe-inline'; "
        "font-src 'none'; $script; connect-src 'none'; frame-src 'none'; "
        "object-src 'none'; base-uri 'none'; form-action 'none';";
  }

  /// 一次性 nonce。每次 `loadHtmlString` 重新生成，不复用。
  static String newScriptNonce() {
    final random = math.Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// Flutter Color 转 CSS rgba；不依赖 dart:ui，测试可直接传 int。
  static String cssColor(int argb) {
    final a = ((argb >> 24) & 0xFF) / 255.0;
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;
    return 'rgba($r, $g, $b, ${a.toStringAsFixed(3)})';
  }

  /// 用 [argb] 的 RGB，换成指定不透明度（忽略原 alpha）。
  static String cssColorWithAlpha(int argb, double alpha) {
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;
    final a = alpha.clamp(0.0, 1.0);
    return 'rgba($r, $g, $b, ${a.toStringAsFixed(3)})';
  }

  /// 从 `#RGB` / `#RRGGBB` / `rgb()` / `rgba()` 取出 RGB，再套上 [alpha]。
  /// 解析不了就回退到 `color-mix`，让支持它的 WebView 仍能半透明。
  static String applyCssAlpha(String color, double alpha) {
    final trimmed = color.trim();
    final a = alpha.clamp(0.0, 1.0);
    final hex6 = RegExp(r'^#([0-9a-fA-F]{6})$').firstMatch(trimmed);
    if (hex6 != null) {
      return cssColorWithAlpha(int.parse(hex6.group(1)!, radix: 16), a);
    }
    final hex3 = RegExp(r'^#([0-9a-fA-F]{3})$').firstMatch(trimmed);
    if (hex3 != null) {
      final h = hex3.group(1)!;
      final v = int.parse(
        '${h[0]}${h[0]}${h[1]}${h[1]}${h[2]}${h[2]}',
        radix: 16,
      );
      return cssColorWithAlpha(v, a);
    }
    final rgb = RegExp(r'rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)')
        .firstMatch(trimmed);
    if (rgb != null) {
      return 'rgba(${rgb.group(1)}, ${rgb.group(2)}, ${rgb.group(3)}, ${a.toStringAsFixed(3)})';
    }
    return 'color-mix(in srgb, $trimmed ${(a * 100).round()}%, transparent)';
  }

  /// 把主题 CSS 里的相对 `url(...)` 换成 `data:` URI。
  ///
  /// - 已有 `data:` / 纯 `#fragment` 保持原样；
  /// - `http:` / `https:` / `file:` / `//host` / 绝对路径 / `..` 逃逸
  ///   会被替换成空 `url("")`，配合 CSP 的 `img-src data:` 彻底断网；
  /// - 找不到对应资源的安全相对路径保持原样，交给浏览器自然失败。
  static String rewriteCssAssetUrls(
    String css,
    Map<String, String> assetDataUris,
  ) {
    if (css.isEmpty) return css;
    final urlRe = RegExp(
      r'''url\(\s*("([^"]*)"|'([^']*)'|([^)]*?))\s*\)''',
      caseSensitive: false,
    );
    var out = css;
    for (final match in urlRe.allMatches(css).toList()) {
      final full = match.group(0) ?? '';
      final raw = (match.group(2) ?? match.group(3) ?? match.group(4) ?? '')
          .trim();
      final replacement = _rewriteAssetUrl(raw, assetDataUris);
      if (replacement != null) {
        out = _replaceLiteral(out, full, replacement);
      }
    }
    return out;
  }

  static String? _rewriteAssetUrl(
    String raw,
    Map<String, String> assetDataUris,
  ) {
    if (raw.isEmpty) return null;
    if (raw.startsWith('data:') || raw.startsWith('#')) return null;
    final lower = raw.toLowerCase();
    // 网络 / 本机 file 一律不加载。`//host` 是协议相对 URL。
    if (lower.startsWith('http:') ||
        lower.startsWith('https:') ||
        lower.startsWith('file:') ||
        lower.startsWith('ftp:') ||
        raw.startsWith('//')) {
      return 'url("")';
    }
    var lookup = raw;
    final cut = lookup.indexOf(RegExp(r'[?#]'));
    if (cut >= 0) lookup = lookup.substring(0, cut);
    while (lookup.startsWith('./')) {
      lookup = lookup.substring(2);
    }
    if (!_isSafeAssetPath(lookup)) return 'url("")';
    final data = assetDataUris[lookup];
    if (data == null || data.isEmpty) return null;
    return 'url("$data")';
  }

  /// 资源相对路径：不许绝对路径、反斜杠、scheme、`..` 段。
  static bool _isSafeAssetPath(String raw) {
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

  /// 把 `data:...;base64,...` 解成字节；格式不对就返回 null。
  static Uint8List? bytesFromDataUri(String? uri) {
    if (uri == null || uri.isEmpty) return null;
    const marker = ';base64,';
    final i = uri.indexOf(marker);
    if (!uri.startsWith('data:') || i < 0) return null;
    try {
      return Uint8List.fromList(base64Decode(uri.substring(i + marker.length)));
    } catch (_) {
      return null;
    }
  }

  /// 把一条消息 / 一个插件片段包成完整 HTML 文档。
  ///
  /// [bodyHtml] 是原始内容（消息 HTML 或插件片段），[themeCss] 是用户主题 CSS。
  /// [defaultCss] 是内置默认样式（例如默认气泡），一定在 [themeCss] 之前，
  /// 方便主题覆盖；[richTextCss] 是默认富文本样式，在主题气泡 CSS **之后**
  /// 注入，避免 `sceneBubbleCss` / `.lt-message p` 误伤 `.lt-rich-*`；
  /// [themeRichTextCss] 是主题自带的富文本样式，最后注入，可覆盖默认。
  /// [extraCssVariables] 用于 `--lt-*` 变量。
  static String buildDocument({
    required String bodyHtml,
    required String textColor,
    required String backgroundColor,
    double fontSize = 15,
    String themeCss = '',
    String defaultCss = '',
    String richTextCss = '',
    String themeRichTextCss = '',
    bool allowScripts = false,
    String? scriptNonce,
    String extraBodyHtml = '',
    Map<String, String> extraCssVariables = const {},
    String bodyClass = 'lt-html-body',
    String htmlClass = '',
    bool lockPageScroll = false,
  }) {
    final csp = contentSecurityPolicy(
      allowScripts: allowScripts,
      nonce: scriptNonce,
    );
    final vars = StringBuffer();
    extraCssVariables.forEach((key, value) {
      if (!key.startsWith('--')) return;
      vars.writeln('  $key: $value;');
    });
    final defaults = defaultCss.trim();
    final theme = themeCss.trim();
    final rich = richTextCss.trim();
    final themeRich = themeRichTextCss.trim();
    return '''
<!DOCTYPE html>
<html lang="zh-CN"${htmlClass.isEmpty ? '' : ' class="$htmlClass"'}>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
<meta http-equiv="Content-Security-Policy" content="$csp">
<style>
  :root {
    color-scheme: light dark;
${vars.toString().trimRight()}
  }
  html, body {
    margin: 0;
    padding: 0;
    background: $backgroundColor;
    color: $textColor;
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC",
      "Hiragino Sans GB", "Microsoft YaHei", sans-serif;
    font-size: ${_num(fontSize)}px;
    line-height: 1.5;
    overflow-wrap: anywhere;
    word-break: break-word;
    -webkit-text-size-adjust: 100%;
  }
  /* 不在选中 / 长按原生菜单上做额外处理，保持气泡内滚动自然。 */
  body { padding: 0; }
  .lt-html-body > :first-child { margin-top: 0; }
  .lt-html-body > :last-child { margin-bottom: 0; }
  img, video, canvas, svg { max-width: 100%; height: auto; }
  table { max-width: 100%; border-collapse: collapse; }
  pre, code { white-space: pre-wrap; overflow-wrap: anywhere; }
  a { color: inherit; text-decoration: underline; }
${defaults.isEmpty ? '' : '  /* ---- 默认样式（主题 CSS 之前，可被覆盖） ---- */\n$defaults\n'}
${theme.isEmpty ? '' : '  /* ---- 当前聊天主题 CSS ---- */\n$theme\n'}
${rich.isEmpty ? '' : '  /* ---- 默认富文本样式（独立层，晚于主题气泡 CSS） ---- */\n$rich\n'}
${themeRich.isEmpty ? '' : '  /* ---- 主题富文本样式（覆盖默认富文本） ---- */\n$themeRich\n'}
${lockPageScroll ? '  /* 气泡文档不允许自己滚动：滚动只归外层消息列表。 */\n  html, body {\n    overflow: hidden !important;\n    overscroll-behavior: none !important;\n  }\n' : ''}
</style>
</head>
<body class="$bodyClass">
$bodyHtml
$extraBodyHtml
</body>
</html>
''';
  }

  /// 默认气泡样式：复刻旧的 Flutter 原生气泡，但完全由 CSS 拥有。
  ///
  /// 主题 CSS 在这之后注入，所以「清爽气泡 / 小说 / 对话高亮」可以直接覆盖。
  static String buildDefaultBubbleCss() => '''
  .lt-message {
    box-sizing: border-box;
    padding: 10px 14px;
    border-radius: 16px;
    color: var(--lt-text);
  }
  .lt-message > :first-child { margin-top: 0; }
  .lt-message > :last-child { margin-bottom: 0; }
  .lt-message.lt-user {
    background: var(--lt-user-bg);
    border-radius: 16px 16px 4px 16px;
  }
  .lt-message.lt-assistant {
    background: var(--lt-assistant-bg);
    border: 1px solid var(--lt-outline);
    border-radius: 16px 16px 16px 4px;
  }
''';

  /// 默认富文本样式：复刻 [RichMessageText] 的层次。
  ///
  /// 这是独立于气泡 / 背景 CSS 的一层，注入在主题气泡 CSS 之后；所有规则都
  /// 用 `.lt-rich-*` 命名空间，主题里的 `.lt-message p` / `blockquote` /
  /// `sceneBubbleCss` 不会误伤。主题若自带富文本 CSS，会再往后覆盖这一层。
  static String buildDefaultRichTextCss() => '''
  .lt-rich-block { margin: 6px 0 0; }
  .lt-rich-block:first-child { margin-top: 0; }
  .lt-rich-p { color: var(--lt-text); }
  .lt-rich-bold { font-weight: 600; }
  .lt-rich-dialogue { color: var(--lt-primary); }
  .lt-rich-action {
    font-style: italic;
    color: var(--lt-on-variant, var(--lt-text));
  }
  .lt-rich-strike { text-decoration: line-through; }
  .lt-rich-code-inline {
    font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
    font-size: 0.93em;
    background: var(--lt-inline-code-bg, var(--lt-surface));
    border-radius: 3px;
    padding: 0 2px;
  }
  .lt-rich-link { color: var(--lt-primary); text-decoration: underline; }
  .lt-rich-quote {
    padding-left: 10px;
    border-left: 3px solid var(--lt-quote-bar, var(--lt-primary));
    color: var(--lt-on-variant, var(--lt-text));
  }
  .lt-rich-bullet, .lt-rich-numbered {
    display: flex;
    align-items: flex-start;
    margin-left: var(--lt-rich-indent, 0px);
  }
  .lt-rich-marker {
    flex: 0 0 18px;
    width: 18px;
    color: var(--lt-primary);
  }
  .lt-rich-numbered .lt-rich-marker { flex-basis: 24px; width: 24px; }
  .lt-rich-text { flex: 1 1 auto; min-width: 0; }
  .lt-rich-code {
    box-sizing: border-box;
    width: 100%;
    padding: 8px 10px;
    border: 1px solid var(--lt-code-border, var(--lt-outline));
    border-radius: 8px;
    background: var(--lt-code-bg, var(--lt-surface));
    color: var(--lt-text);
    font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
    font-size: 0.9em;
    line-height: 1.5;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
  .lt-rich-code code {
    padding: 0;
    border: 0;
    background: transparent;
    color: inherit;
    font: inherit;
    white-space: inherit;
  }
  .lt-rich-table {
    width: 100%;
    border-collapse: collapse;
    font-size: 0.93em;
  }
  .lt-rich-table th, .lt-rich-table td {
    padding: 5px 4px;
    text-align: left;
    vertical-align: top;
    border-bottom: 0.6px solid
      var(--lt-table-row-divider, var(--lt-outline));
  }
  .lt-rich-th {
    background: var(--lt-table-header, var(--lt-surface));
    font-weight: 600;
  }
  .lt-rich-divider {
    height: 0;
    border-top: 0.6px solid var(--lt-outline);
  }
  .lt-rich-heading { font-weight: 700; line-height: 1.35; }
  .lt-rich-h1 { font-size: 1.42em; }
  .lt-rich-h2 { font-size: 1.26em; }
  .lt-rich-h3 { font-size: 1.14em; }
  .lt-rich-h4, .lt-rich-h5, .lt-rich-h6 { font-size: 1.06em; }
''';

  /// 气泡消息文档快捷入口。
  ///
  /// 文档本身 transparent，气泡底色由 `.lt-message.lt-user` /
  /// `.lt-message.lt-assistant` 的 CSS 变量决定；[role] 决定用哪一条规则。
  static String buildMessageDocument({
    required String messageHtml,
    required String textColor,
    required String backgroundColor,
    double fontSize = 15,
    String themeCss = '',
    bool allowScripts = false,
    String role = 'assistant',
    String? surfaceColor,
    String? primaryColor,
    String? outlineColor,
    String? onSurfaceVariantColor,
    String? surfaceContainerHighestColor,
    String? userBackgroundColor,
    String? assistantBackgroundColor,
    Map<String, String> assetDataUris = const {},
    bool hasBackground = false,
    String themeRichTextCss = '',
    String themeRichCss = '',
    String richTextCss = '',
  }) {
    final safeRole = role == 'user' ? 'user' : 'assistant';
    final surface = surfaceColor ?? backgroundColor;
    final primary = primaryColor ?? textColor;
    final onVariant = onSurfaceVariantColor ?? textColor;
    final containerHighest = surfaceContainerHighestColor ?? surface;
    var outline = outlineColor ?? 'rgba(128, 128, 128, 0.24)';
    var userBg = userBackgroundColor ?? surface;
    var assistantBg = assistantBackgroundColor ?? surface;
    // 主题带背景图且未改掉默认变量时：气泡半透明，场景能透出来。
    if (hasBackground) {
      userBg = applyCssAlpha(primary, 0.42);
      assistantBg = 'rgba(16, 14, 18, 0.620)';
      outline = 'rgba(255, 255, 255, 0.140)';
    }
    final nonce = newScriptNonce();
    final rewrittenCss = rewriteCssAssetUrls(themeCss, assetDataUris);
    // `richTextCss` / `themeRichCss` 是主题富文本样式的兼容别名；都传时以
    // `themeRichTextCss` 为准。默认富文本层始终独立注入。
    final themeRich = themeRichTextCss.trim().isNotEmpty
        ? themeRichTextCss
        : (themeRichCss.trim().isNotEmpty ? themeRichCss : richTextCss);
    final rewrittenThemeRich = rewriteCssAssetUrls(themeRich, assetDataUris);
    return buildDocument(
      bodyHtml:
          '<div class="lt-message lt-$safeRole">$messageHtml</div>\n'
          '<script nonce="$nonce">\n$_measurementScriptBody\n</script>',
      textColor: textColor,
      // 气泡底色由 CSS 负责；WebView 文档必须透明，不能再垫一层 Flutter 色。
      backgroundColor: 'transparent',
      fontSize: fontSize,
      themeCss: rewrittenCss,
      defaultCss: buildDefaultBubbleCss(),
      richTextCss: buildDefaultRichTextCss(),
      themeRichTextCss: rewrittenThemeRich,
      allowScripts: allowScripts,
      scriptNonce: nonce,
      extraCssVariables: {
        '--lt-text': textColor,
        '--lt-surface': surface,
        '--lt-primary': primary,
        '--lt-outline': outline,
        '--lt-on-variant': onVariant,
        '--lt-code-bg': applyCssAlpha(containerHighest, 0.7),
        '--lt-inline-code-bg': containerHighest,
        '--lt-code-border': applyCssAlpha(outline, 0.4),
        '--lt-table-header': applyCssAlpha(containerHighest, 0.5),
        '--lt-table-row-divider': applyCssAlpha(outline, 0.5),
        '--lt-quote-bar': applyCssAlpha(primary, 0.5),
        '--lt-user-bg': userBg,
        '--lt-assistant-bg': assistantBg,
        '--lt-wash-base': hasBackground ? 'transparent' : surface,
      },
      bodyClass: 'lt-html-body lt-message-body',
      lockPageScroll: true,
    );
  }

  /// 主题 CSS 是否真的在画「页面」背景（html / body / .lt-chat-bg）。
  ///
  /// 只检查真正命中选择器的 `background*` 声明；`.lt-message` 气泡规则、
  /// 注释、`transparent` / `none` 这类空值都不算。场景主题共用的
  /// `CustomThemeStore.sceneBubbleCss` 只画气泡，因此不会触发整页 WebView。
  static bool themeCssPaintsChatBackground(String css) {
    if (css.trim().isEmpty) return false;
    // 先去掉注释，避免注释里的示例规则被当成真的声明。
    final clean = css.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), ' ');
    final rule = RegExp(r'([^{}]+)\{([^{}]*)\}');
    final declaration = RegExp(
      r'(?:^|;)\s*background(?:-color|-image|-repeat|-position|-size|-attachment|-clip|-origin)?\s*:\s*([^;}]*)',
      caseSensitive: false,
    );
    for (final match in rule.allMatches(clean)) {
      final selector = match.group(1) ?? '';
      final body = match.group(2) ?? '';
      if (!_selectorPaintsChatPage(selector)) continue;
      for (final decl in declaration.allMatches(body)) {
        final value = (decl.group(1) ?? '').trim();
        if (!_isMeaningfulBackgroundValue(value)) continue;
        return true;
      }
    }
    return false;
  }

  /// 选择器里是否至少有一项落在聊天背景页（html / body / .lt-chat-bg）。
  /// 支持逗号列表、`html.lt-chat-bg`、`:root` 与后代 / 伪类写法。
  static bool _selectorPaintsChatPage(String selectorGroup) {
    for (final raw in selectorGroup.split(',')) {
      final selector = raw.trim();
      if (selector.isEmpty) continue;
      if (_chatPageSelector.hasMatch(selector)) return true;
    }
    return false;
  }

  static final RegExp _chatPageSelector = RegExp(
    r'(?:^|[\s>+~,(])(?:html|body)(?=$|[\s.#:\[\]>+~,)]|:)'
    r'|(?:^|[\s>+~,(])\.lt-chat-bg(?![-\w])'
    r'|(?:^|[\s>+~,(]):root(?=$|[\s.#:\[\]>+~,)])',
    caseSensitive: false,
  );

  static bool _isMeaningfulBackgroundValue(String raw) {
    var value = raw
        .replaceAll(RegExp(r'!\s*important\s*$', caseSensitive: false), '')
        .trim()
        .toLowerCase();
    if (value.isEmpty) return false;
    if (value.contains('url(')) return true;
    // `background: transparent;` / `background-image: none;` 不画任何东西。
    value = value.replaceAll(RegExp(r'\s+'), ' ');
    const noop = {
      'transparent',
      'none',
      'initial',
      'inherit',
      'unset',
      'revert',
      'revert-layer',
    };
    return !noop.contains(value);
  }

  /// 聊天背景层文档：html / body 都带 `lt-chat-bg`，背景完全由主题 CSS 决定。
  ///
  /// 主题在编辑器里选了背景图但 CSS 没写 `url(...)` 时，这里补一条
  /// 默认的 cover / center 规则，保证选图后立刻能看到。
  static String buildChatBackgroundDocument({
    required String themeCss,
    String? backgroundDataUri,
    String textColor = '#000000',
    Map<String, String> assetDataUris = const {},
  }) {
    final rewrittenCss = rewriteCssAssetUrls(themeCss, assetDataUris);
    final imageRule = backgroundDataUri != null && backgroundDataUri.isNotEmpty
        ? '  html.lt-chat-bg, body.lt-chat-bg {\n'
              '    background-image: url("$backgroundDataUri");\n'
              '    background-size: cover;\n'
              '    background-position: center;\n'
              '    background-repeat: no-repeat;\n'
              '  }\n'
        : '';
    final defaultCss = '''
  html.lt-chat-bg, body.lt-chat-bg {
    margin: 0;
    padding: 0;
    width: 100%;
    height: 100%;
    min-height: 100%;
    background-color: transparent;
    background-attachment: fixed;
  }
$imageRule''';
    return buildDocument(
      bodyHtml: '',
      textColor: textColor,
      backgroundColor: 'transparent',
      fontSize: 13,
      themeCss: rewrittenCss,
      defaultCss: defaultCss,
      allowScripts: false,
      bodyClass: 'lt-chat-bg',
      htmlClass: 'lt-chat-bg',
    );
  }

  /// 插件挂载文档：给插件自己的 CSS 变量，保留片段原样。
  static String buildPluginDocument({
    required String fragmentHtml,
    required String textColor,
    required String backgroundColor,
    String themeCss = '',
    bool allowScripts = true,
    Map<String, String> cssVariables = const {},
    double fontSize = 13,
  }) => buildDocument(
    bodyHtml: fragmentHtml,
    textColor: textColor,
    backgroundColor: backgroundColor,
    fontSize: fontSize,
    themeCss: themeCss,
    allowScripts: allowScripts,
    extraCssVariables: cssVariables,
    bodyClass: 'lt-html-body lt-plugin-body',
  );

  /// 主题 JS 的隔离运行文档。
  ///
  /// 只用于动态 CSS / 视觉效果；不能改原生输入框、顶栏，也没有任何
  /// 原生通道可以读文件、密钥或别的聊天。
  static String buildThemeDocument({
    required String themeCss,
    required String themeJs,
    required String textColor,
    required String backgroundColor,
  }) => buildDocument(
    bodyHtml: '<div id="lt-theme-root"></div>\n<script>\n$themeJs\n</script>',
    textColor: textColor,
    backgroundColor: backgroundColor,
    fontSize: 13,
    themeCss: themeCss,
    allowScripts: true,
    bodyClass: 'lt-html-body lt-theme-body',
  );

  /// 无 JS 时的内容高度粗估：按可见字符数折行，再留一点标签高度。
  ///
  /// 目的是让一行 `<span>红色</span>` 得到紧凑气泡，而不是 400px 空白。
  /// 返回值已含上下 8px 的呼吸空间，并夹在 [minHeight]–[maxHeight]。
  /// WebView 实测成功后会替换掉这个保守值。
  static double estimateHeight(
    String html, {
    required double width,
    double fontSize = 15,
    double minHeight = 28,
    double maxHeight = 420,
  }) {
    final text = _visibleText(html);
    final usableWidth = math.max(40.0, width - 4);
    // 中文字符宽 ≈ fontSize，西文约 0.55；按保守的 0.72 折算平均宽度。
    final charsPerLine = math.max(6, (usableWidth / (fontSize * 0.72)).floor());
    final explicitBreaks = RegExp(
      r'<br\s*/?>|</\s*(div|p|li|tr|h[1-6])\s*>',
      caseSensitive: false,
    ).allMatches(html).length;
    final textLines = text.isEmpty ? 1 : (text.length / charsPerLine).ceil();
    final lines = math.max(1, textLines + explicitBreaks);
    final height = lines * fontSize * 1.5 + 16;
    return height.clamp(minHeight, maxHeight).toDouble();
  }

  /// 粗略取可见文本：去掉 style/script 内容与标签，解码几个常见实体。
  static String _visibleText(String html) {
    var out = html.replaceAll(
      RegExp(
        r'<\s*(style|script)\b[^>]*>[\s\S]*?<\s*/\s*\1\s*>',
        caseSensitive: false,
      ),
      ' ',
    );
    out = out.replaceAll(RegExp(r'<[^>]+>'), ' ');
    out = out
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");
    return out.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// 按字面量替换（CSS 不是正则），替换值里的 `$` 也不做组展开。
  static String _replaceLiteral(String input, String target, String value) {
    if (target.isEmpty) return input;
    return input.replaceFirstMapped(
      RegExp(RegExp.escape(target)),
      (_) => value,
    );
  }

  static const String _measurementScriptBody = r'''
window.__ltMeasureHeight = function () {
  try {
    var doc = document.documentElement;
    var body = document.body;
    var msg = document.querySelector('.lt-message');
    var h = Math.max(body ? body.scrollHeight : 0, doc ? doc.scrollHeight : 0);
    if (msg) {
      var style = window.getComputedStyle(msg);
      var mt = parseFloat(style.marginTop) || 0;
      var mb = parseFloat(style.marginBottom) || 0;
      var extra = mt + mb;
      var bp = body ? window.getComputedStyle(body) : null;
      if (bp) {
        extra += (parseFloat(bp.paddingTop) || 0) +
          (parseFloat(bp.paddingBottom) || 0);
      }
      h = Math.max(h, Math.ceil(msg.getBoundingClientRect().height + extra));
    }
    return Math.ceil(h);
  } catch (e) {
    return Math.max(
      document.body ? document.body.scrollHeight : 0,
      document.documentElement ? document.documentElement.scrollHeight : 0
    );
  }
};
''';

  static String _num(double v) {
    if (v == v.roundToDouble()) return v.round().toString();
    return v.toStringAsFixed(1);
  }
}
