import 'dart:math' as math;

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

  /// 是否应该把这条消息交给 [HtmlMessageView]。
  ///
  /// 总开关关着时永远 false —— 这是「默认 v0.47 UI 不变」的硬条件。
  static bool shouldRenderMessageHtml({
    required String text,
    required bool advancedRenderingEnabled,
  }) {
    if (!advancedRenderingEnabled) return false;
    return looksLikeHtml(text);
  }

  /// 气泡内 JS 必须同时满足：总开关开 + 气泡 JS 开关开。
  static bool shouldEnableMessageJs({
    required bool advancedRenderingEnabled,
    required bool bubbleJavascriptEnabled,
  }) =>
      advancedRenderingEnabled && bubbleJavascriptEnabled;

  /// 主题 JS 必须同时满足：总开关开 + 主题脚本开关开。
  /// 气泡 JS 开关不参与，二者彼此独立。
  static bool shouldEnableThemeJs({
    required bool advancedRenderingEnabled,
    required bool themeJavascriptEnabled,
  }) =>
      advancedRenderingEnabled && themeJavascriptEnabled;

  /// 插件脚本：总开关开 + 插件已启用即可，不受气泡 JS 开关控制。
  static bool shouldEnablePluginJs({
    required bool advancedRenderingEnabled,
    required bool pluginEnabled,
  }) =>
      advancedRenderingEnabled && pluginEnabled;

  /// 气泡 / 插件文档的 CSP。
  ///
  /// [allowScripts] 为 true 时只放开 `script-src 'unsafe-inline'`；
  /// 网络、frame、object、表单仍然全部禁止。
  static String contentSecurityPolicy({required bool allowScripts}) {
    final script = allowScripts ? "script-src 'unsafe-inline'" : "script-src 'none'";
    return "default-src 'none'; img-src data:; style-src 'unsafe-inline'; "
        "font-src 'none'; $script; connect-src 'none'; frame-src 'none'; "
        "object-src 'none'; base-uri 'none'; form-action 'none';";
  }

  /// Flutter Color 转 CSS rgba；不依赖 dart:ui，测试可直接传 int。
  static String cssColor(int argb) {
    final a = ((argb >> 24) & 0xFF) / 255.0;
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;
    return 'rgba($r, $g, $b, ${a.toStringAsFixed(3)})';
  }

  /// 把一条消息 / 一个插件片段包成完整 HTML 文档。
  ///
  /// [bodyHtml] 是原始内容（消息 HTML 或插件片段），[themeCss] 是用户主题 CSS。
  /// [extraCssVariables] 用于插件文档的 `--lt-inset-*` 变量。
  static String buildDocument({
    required String bodyHtml,
    required String textColor,
    required String backgroundColor,
    double fontSize = 15,
    String themeCss = '',
    bool allowScripts = false,
    Map<String, String> extraCssVariables = const {},
    String bodyClass = 'lt-html-body',
  }) {
    final csp = contentSecurityPolicy(allowScripts: allowScripts);
    final vars = StringBuffer();
    extraCssVariables.forEach((key, value) {
      if (!key.startsWith('--')) return;
      vars.writeln('  $key: $value;');
    });
    final theme = themeCss.trim();
    return '''
<!DOCTYPE html>
<html lang="zh-CN">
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
${theme.isEmpty ? '' : '  /* ---- 当前聊天主题 CSS ---- */\n$theme\n'}
</style>
</head>
<body class="$bodyClass">
$bodyHtml
</body>
</html>
''';
  }

  /// 气泡消息文档快捷入口。
  static String buildMessageDocument({
    required String messageHtml,
    required String textColor,
    required String backgroundColor,
    double fontSize = 15,
    String themeCss = '',
    bool allowScripts = false,
  }) =>
      buildDocument(
        bodyHtml: '<div class="lt-message">$messageHtml</div>',
        textColor: textColor,
        backgroundColor: backgroundColor,
        fontSize: fontSize,
        themeCss: themeCss,
        allowScripts: allowScripts,
        bodyClass: 'lt-html-body lt-message-body',
      );

  /// 插件挂载文档：给插件自己的 CSS 变量，保留片段原样。
  static String buildPluginDocument({
    required String fragmentHtml,
    required String textColor,
    required String backgroundColor,
    String themeCss = '',
    bool allowScripts = true,
    Map<String, String> cssVariables = const {},
    double fontSize = 13,
  }) =>
      buildDocument(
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
  }) =>
      buildDocument(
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
    final explicitBreaks = RegExp(r'<br\s*/?>|</\s*(div|p|li|tr|h[1-6])\s*>',
            caseSensitive: false)
        .allMatches(html)
        .length;
    final textLines = text.isEmpty ? 1 : (text.length / charsPerLine).ceil();
    final lines = math.max(1, textLines + explicitBreaks);
    final height = lines * fontSize * 1.5 + 16;
    return height.clamp(minHeight, maxHeight).toDouble();
  }

  /// 粗略取可见文本：去掉 style/script 内容与标签，解码几个常见实体。
  static String _visibleText(String html) {
    var out = html.replaceAll(
      RegExp(r'<\s*(style|script)\b[^>]*>[\s\S]*?<\s*/\s*\1\s*>',
          caseSensitive: false),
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

  static String _num(double v) {
    if (v == v.roundToDouble()) return v.round().toString();
    return v.toStringAsFixed(1);
  }
}
