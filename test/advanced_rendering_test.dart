import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:litetavern/services/advanced_rendering.dart';
import 'package:litetavern/services/custom_themes.dart';
import 'package:litetavern/services/chat_background_cache.dart';
import 'package:litetavern/services/html_plugins.dart';
import 'package:litetavern/services/storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
    tmp = Directory.systemTemp.createTempSync('litetavern_advanced_');
    Storage.initForTest(tmp);
  });

  tearDown(() {
    CustomThemeStore.resetBindingsCacheForTest();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('高级前端渲染偏好', () {
    test('总开关 / 气泡 JS / 主题 JS 默认开（pref 缺失走默认）', () {
      expect(AppSettings.advancedRenderingEnabled, isTrue);
      expect(AppSettings.bubbleJavascriptEnabled, isTrue);
      expect(AppSettings.themeJavascriptEnabled, isTrue);
    });

    test('已显式存过 false 的气泡 JS / 主题 JS 仍是关，不做迁移', () {
      AppSettings.bubbleJavascriptEnabled = false;
      AppSettings.themeJavascriptEnabled = false;
      expect(AppSettings.bubbleJavascriptEnabled, isFalse);
      expect(AppSettings.themeJavascriptEnabled, isFalse);
    });

    test('已显式存过 false 的总开关仍是关', () async {
      AppSettings.advancedRenderingEnabled = false;
      expect(AppSettings.advancedRenderingEnabled, isFalse);
      final sp = await SharedPreferences.getInstance();
      expect(sp.getBool('advanced_rendering_enabled'), isFalse);
    });

    test('打开后按原 key 持久化', () async {
      AppSettings.advancedRenderingEnabled = true;
      AppSettings.bubbleJavascriptEnabled = true;
      AppSettings.themeJavascriptEnabled = true;
      expect(AppSettings.advancedRenderingEnabled, isTrue);
      expect(AppSettings.bubbleJavascriptEnabled, isTrue);
      expect(AppSettings.themeJavascriptEnabled, isTrue);

      final sp = await SharedPreferences.getInstance();
      expect(sp.getBool('advanced_rendering_enabled'), isTrue);
      expect(sp.getBool('bubble_javascript_enabled'), isTrue);
      expect(sp.getBool('theme_javascript_enabled'), isTrue);
    });
  });

  group('HTML 判定', () {
    test('总开关关着：带 <span style> 也不走 HTML', () {
      const text = '这是一行有 <span style="color: red">红色</span> 的字';
      expect(AdvancedRendering.looksLikeHtml(text), isTrue);
      expect(
        AdvancedRendering.shouldRenderMessageHtml(
          text: text,
          advancedRenderingEnabled: false,
        ),
        isFalse,
      );
    });

    test('总开关打开：真实标签走 HTML，普通 markdown / 台词不误判', () {
      const span = '这是一行有 <span style="color: red">红色</span> 的字';
      expect(
        AdvancedRendering.shouldRenderMessageHtml(
          text: span,
          advancedRenderingEnabled: true,
        ),
        isTrue,
      );
      expect(
        AdvancedRendering.shouldRenderMessageHtml(
          text: '*她笑了笑* 「你来啦」\n- 第一项\n- 第二项',
          advancedRenderingEnabled: true,
        ),
        isFalse,
      );
      expect(
        AdvancedRendering.shouldRenderMessageHtml(
          text: 'a < b && c > d',
          advancedRenderingEnabled: true,
        ),
        isFalse,
      );
      // 代码围栏里提到标签只是示例
      expect(
        AdvancedRendering.looksLikeHtml('```html\n<div>示例</div>\n```'),
        isFalse,
      );
      // 只有提及、没有闭合，不算
      expect(AdvancedRendering.looksLikeHtml('用 <div> 包起来'), isFalse);
    });

    test('气泡 JS 必须总开关 + 气泡 JS 同时开', () {
      expect(
        AdvancedRendering.shouldEnableMessageJs(
          advancedRenderingEnabled: false,
          bubbleJavascriptEnabled: true,
        ),
        isFalse,
      );
      expect(
        AdvancedRendering.shouldEnableMessageJs(
          advancedRenderingEnabled: true,
          bubbleJavascriptEnabled: false,
        ),
        isFalse,
      );
      expect(
        AdvancedRendering.shouldEnableMessageJs(
          advancedRenderingEnabled: true,
          bubbleJavascriptEnabled: true,
        ),
        isTrue,
      );
    });

    test('主题 JS / 插件 JS 不被气泡 JS 开关控制', () {
      expect(
        AdvancedRendering.shouldEnableThemeJs(
          advancedRenderingEnabled: true,
          themeJavascriptEnabled: true,
        ),
        isTrue,
      );
      expect(
        AdvancedRendering.shouldEnableThemeJs(
          advancedRenderingEnabled: true,
          themeJavascriptEnabled: false,
        ),
        isFalse,
      );
      expect(
        AdvancedRendering.shouldEnablePluginJs(
          advancedRenderingEnabled: true,
          pluginEnabled: true,
        ),
        isTrue,
      );
      expect(
        AdvancedRendering.shouldEnablePluginJs(
          advancedRenderingEnabled: true,
          pluginEnabled: false,
        ),
        isFalse,
      );
    });
  });

  group('主题绑定后的 HTML 气泡', () {
    test('主题绑定不再强制纯文本走 HTML；用户气泡 CSS 才走图片渲染', () {
      const plain = '普通一句话\n第二行';
      // 场景 / 内置主题由 FlutterBubbleStyle 映射，不再为纯文本建 WebView。
      expect(
        AdvancedRendering.shouldRenderMessageHtml(
          text: plain,
          advancedRenderingEnabled: true,
          themeBound: true,
          themeCss: CustomThemeStore.sceneBubbleCss,
        ),
        isFalse,
      );
      // 用户自己写了 .lt-message，无法可靠映射 → 图片渲染。
      expect(
        AdvancedRendering.shouldRenderMessageHtml(
          text: plain,
          advancedRenderingEnabled: true,
          themeBound: true,
          themeIsUserCss: true,
          themeCss: '.lt-message { color: red; }',
        ),
        isTrue,
      );
      // 只画页面背景的用户主题仍走 Flutter。
      expect(
        AdvancedRendering.shouldRenderMessageHtml(
          text: plain,
          advancedRenderingEnabled: true,
          themeBound: true,
          themeIsUserCss: true,
          themeCss: 'html.lt-chat-bg { background: #123456; }',
        ),
        isFalse,
      );
      expect(
        AdvancedRendering.shouldRenderMessageHtml(
          text: plain,
          advancedRenderingEnabled: false,
          themeBound: true,
          themeIsUserCss: true,
          themeCss: '.lt-message { color: red; }',
        ),
        isFalse,
      );
      // 没绑主题时保持旧行为：纯文本仍走原生气泡。
      expect(
        AdvancedRendering.shouldRenderMessageHtml(
          text: plain,
          advancedRenderingEnabled: true,
        ),
        isFalse,
      );
      expect(
        AdvancedRendering.shouldRenderMessageHtml(
          text: '<span>红</span>',
          advancedRenderingEnabled: true,
        ),
        isTrue,
      );
      expect(AdvancedRendering.looksLikeHtml(plain), isFalse);
      expect(AdvancedRendering.looksLikeHtml('<p>段落</p>'), isTrue);
      expect(
        AdvancedRendering.themeCssStylesBubbles(
          '.lt-message.lt-user { color: red; }',
        ),
        isTrue,
      );
      expect(
        AdvancedRendering.themeCssStylesBubbles(
          '/* .lt-message{} */ html.lt-chat-bg { background: #123; }',
        ),
        isFalse,
      );
    });

    test('纯文本转义 < > & 引号，并把换行变成 <br>', () {
      final html = AdvancedRendering.escapePlainTextAsHtml(
        'a < b & "c"\n第二行\r\n第三行',
      );
      expect(html, contains('&lt;'));
      expect(html, contains('&amp;'));
      expect(html, contains('&quot;'));
      expect(html, isNot(contains('a < b')));
      expect(html, contains('<br>'));
      expect('<br>'.allMatches(html), hasLength(2));
    });

    test('富文本转 HTML：强调 / 动作 / 台词 / 引用 / 列表 / 代码 / 标题 / 链接', () {
      const sample = '''
**强调** 和 *动作* 和 「台词」
> 引用一句
- 列表一
1. 有序一
```dart
final ok = a < b;
```
# 标题一
[文字](https://example.com)
''';
      final html = AdvancedRendering.richTextToHtml(sample);
      // 标记符号不再原样出现。
      expect(html, isNot(contains('**强调**')));
      expect(html, isNot(contains('*动作*')));
      expect(html, isNot(contains('```')));
      expect(html, isNot(contains('# 标题一')));
      // 命名空间类齐全。
      expect(html, contains('lt-rich-bold'));
      expect(html, contains('lt-rich-action'));
      expect(html, contains('lt-rich-dialogue'));
      expect(html, contains('lt-rich-quote'));
      expect(html, contains('lt-rich-bullet'));
      expect(html, contains('lt-rich-numbered'));
      expect(html, contains('lt-rich-code'));
      expect(html, contains('lt-rich-h1'));
      expect(html, contains('lt-rich-link'));
      expect(html, contains('href="https://example.com"'));
      // 代码 / 文本里的 < 必须转义，不能提前闭合标签。
      expect(html, isNot(contains('final ok = a < b')));
      expect(html, contains('final ok = a &lt; b'));
      expect(html, contains('lt-rich-p'));
    });

    test('messageBodyHtml：真实 HTML 原样保留，纯文本按开关走富文本或转义', () {
      const raw = '<p>段落</p>';
      final html = AdvancedRendering.messageBodyHtml(
        raw,
        richTextEnabled: true,
      );
      expect(html, raw);
      expect(html, isNot(contains('lt-rich-')));

      const plain = '**强调**\n第二行';
      final rich = AdvancedRendering.messageBodyHtml(
        plain,
        richTextEnabled: true,
      );
      expect(rich, contains('lt-rich-bold'));
      expect(rich, isNot(contains('**强调**')));

      final escaped = AdvancedRendering.messageBodyHtml(
        'a < b\n第二行',
        richTextEnabled: false,
      );
      expect(escaped, contains('&lt;'));
      expect(escaped, contains('<br>'));
      expect(escaped, isNot(contains('lt-rich-')));
    });

    test('默认富文本 CSS 在主题气泡 CSS 之后，不被 sceneBubbleCss 清掉', () {
      final doc = AdvancedRendering.buildMessageDocument(
        messageHtml: '<div class="lt-rich-quote">引用</div>',
        textColor: '#112233',
        backgroundColor: '#FFFFFF',
        themeCss:
            '${CustomThemeStore.sceneBubbleCss}\n'
            '.lt-message { color: red; }',
      );
      expect(doc, contains('.lt-rich-bullet'));
      expect(doc, contains('.lt-rich-quote'));
      expect(doc, contains('.lt-rich-code'));
      expect(doc, contains('.lt-rich-table'));
      // 默认富文本层必须晚于主题气泡 CSS，主题的 .lt-message 规则无法抹掉它。
      expect(
        doc.indexOf('.lt-rich-quote'),
        greaterThan(doc.indexOf('.lt-message { color: red; }')),
      );
      expect(doc.indexOf('.lt-rich-quote'), greaterThan(doc.indexOf('场景气泡')));
      // 主题的 .lt-message { color: red; } 不会删掉后面的富文本规则。
      expect(doc.indexOf('.lt-rich-quote'), greaterThan(0));
    });

    test('主题富文本 CSS 在默认富文本之后注入，可覆盖默认层', () {
      final doc = AdvancedRendering.buildMessageDocument(
        messageHtml: '正文',
        textColor: '#112233',
        backgroundColor: '#FFFFFF',
        themeRichTextCss: '.lt-rich-quote { color: pink; }',
      );
      expect(doc, contains('.lt-rich-quote { color: pink; }'));
      expect(
        doc.indexOf('.lt-rich-quote { color: pink; }'),
        greaterThan(doc.indexOf('.lt-rich-quote {')),
      );
      // 颜色变量也来自 ColorScheme，供 CSS 使用。
      expect(doc, contains('--lt-on-variant:'));
      expect(doc, contains('--lt-code-bg:'));
      expect(doc, contains('--lt-code-border:'));
      expect(doc, contains('--lt-table-header:'));
      expect(doc, contains('--lt-table-row-divider:'));
      expect(doc, isNot(contains('https://')));
    });

    test('默认气泡 CSS：role class + CSS 变量 + 主题 CSS 在后', () {
      final user = AdvancedRendering.buildMessageDocument(
        messageHtml: '用户',
        role: 'user',
        textColor: '#112233',
        backgroundColor: '#FFFFFF',
        surfaceColor: '#F0F0F0',
        primaryColor: '#7B2FA8',
        outlineColor: '#DDDDDD',
        userBackgroundColor: 'rgba(1, 2, 3, 1.000)',
        assistantBackgroundColor: '#F0F0F0',
        themeCss: '.my-theme { color: blue; }',
      );
      expect(user, contains('class="lt-message lt-user"'));
      expect(user, contains('.lt-message.lt-user'));
      expect(user, contains('.lt-message.lt-assistant'));
      expect(user, contains('--lt-text: #112233'));
      expect(user, contains('--lt-surface: #F0F0F0'));
      expect(user, contains('--lt-primary: #7B2FA8'));
      expect(user, contains('--lt-outline: #DDDDDD'));
      expect(user, contains('--lt-user-bg: rgba(1, 2, 3, 1.000)'));
      expect(user, contains('--lt-assistant-bg: #F0F0F0'));
      expect(user, contains('padding: 10px 14px'));
      expect(user, contains('border-radius: 16px 16px 4px 16px'));
      expect(user, contains('background: transparent'));
      // 主题 CSS 必须晚于默认气泡块，才能覆盖它。
      expect(
        user.indexOf('.lt-message.lt-user'),
        lessThan(user.indexOf('.my-theme')),
      );

      final assistant = AdvancedRendering.buildMessageDocument(
        messageHtml: '角色',
        role: 'assistant',
        textColor: '#112233',
        backgroundColor: '#FFFFFF',
        themeCss: '.my-theme { color: blue; }',
      );
      expect(assistant, contains('class="lt-message lt-assistant"'));
      expect(assistant, contains('border: 1px solid var(--lt-outline)'));
      expect(assistant, contains('border-radius: 16px 16px 16px 4px'));
      expect(
        assistant.indexOf('.lt-message.lt-assistant'),
        lessThan(assistant.indexOf('.my-theme')),
      );
    });

    test('有背景图时默认气泡变量改成半透明，主题 CSS 仍能覆盖', () {
      final doc = AdvancedRendering.buildMessageDocument(
        messageHtml: '用户',
        role: 'user',
        textColor: '#EEEEEE',
        backgroundColor: '#121212',
        surfaceColor: '#1E1E1E',
        primaryColor: '#9C27B0',
        hasBackground: true,
        themeCss: '.my-theme { color: blue; }',
      );
      expect(doc, contains('--lt-user-bg: rgba(156, 39, 176, 0.420)'));
      expect(doc, contains('--lt-assistant-bg: rgba(16, 14, 18, 0.620)'));
      expect(doc, contains('--lt-outline: rgba(255, 255, 255, 0.140)'));
      expect(doc, contains('--lt-wash-base: transparent'));
      expect(doc, contains('padding: 10px 14px'));
      expect(
        doc.indexOf('.lt-message.lt-user'),
        lessThan(doc.indexOf('.my-theme')),
      );
    });

    test('applyCssAlpha 认 hex 和 rgba', () {
      expect(
        AdvancedRendering.applyCssAlpha('#9C27B0', 0.42),
        'rgba(156, 39, 176, 0.420)',
      );
      expect(
        AdvancedRendering.applyCssAlpha('#abc', 0.5),
        'rgba(170, 187, 204, 0.500)',
      );
      expect(
        AdvancedRendering.applyCssAlpha('rgba(1, 2, 3, 1.000)', 0.4),
        'rgba(1, 2, 3, 0.400)',
      );
    });

    test('data URI 能解成字节，坏格式返回 null', () {
      const uri = 'data:image/png;base64,AQID';
      expect(AdvancedRendering.bytesFromDataUri(uri), [1, 2, 3]);
      expect(AdvancedRendering.bytesFromDataUri('https://x'), isNull);
      expect(AdvancedRendering.bytesFromDataUri(''), isNull);
    });

    test('聊天背景文档 html/body 都带 lt-chat-bg，背景图写在主题 CSS 之前', () {
      final doc = AdvancedRendering.buildChatBackgroundDocument(
        themeCss: 'html.lt-chat-bg, body.lt-chat-bg { background: #123456; }',
        backgroundDataUri: 'data:image/png;base64,AAAA',
      );
      expect(doc, contains('class="lt-chat-bg"'));
      expect(doc, contains('body class="lt-chat-bg"'));
      expect(
        doc,
        contains('background-image: url("data:image/png;base64,AAAA")'),
      );
      expect(doc, contains('background-size: cover'));
      expect(
        doc.indexOf('background-size: cover'),
        lessThan(doc.indexOf('background: #123456')),
      );
      expect(doc, contains('background: transparent'));
    });

    test('聊天背景文档不再嵌入视口像素高度，同样输入生成同一文档', () {
      const css = 'html.lt-chat-bg, body.lt-chat-bg { background: #123456; }';
      const uri = 'data:image/png;base64,AAAA';
      final first = AdvancedRendering.buildChatBackgroundDocument(
        themeCss: css,
        backgroundDataUri: uri,
      );
      final second = AdvancedRendering.buildChatBackgroundDocument(
        themeCss: css,
        backgroundDataUri: uri,
      );
      expect(first, second);
      expect(first, contains('height: 100%'));
      expect(first, contains('min-height: 100%'));
      expect(RegExp(r'(?:min-)?height:\s*\d+px').hasMatch(first), isFalse);
    });

    test('页面背景 CSS 检测：只认 html / body / .lt-chat-bg 的 background', () {
      final fresh = CustomThemeStore.builtins.firstWhere(
        (t) => t.id == 'builtin_fresh',
      );
      final novel = CustomThemeStore.builtins.firstWhere(
        (t) => t.id == 'builtin_novel',
      );
      final highlight = CustomThemeStore.builtins.firstWhere(
        (t) => t.id == 'builtin_highlight',
      );
      expect(
        AdvancedRendering.themeCssPaintsChatBackground(
          CustomThemeStore.sceneBubbleCss,
        ),
        isFalse,
      );
      expect(
        AdvancedRendering.themeCssPaintsChatBackground(fresh.customCss),
        isFalse,
      );
      expect(
        AdvancedRendering.themeCssPaintsChatBackground(highlight.customCss),
        isFalse,
      );
      expect(
        AdvancedRendering.themeCssPaintsChatBackground(novel.customCss),
        isTrue,
      );
      expect(
        AdvancedRendering.themeCssPaintsChatBackground(
          'html.lt-chat-bg, body.lt-chat-bg { background-color: #123456; }',
        ),
        isTrue,
      );
      expect(
        AdvancedRendering.themeCssPaintsChatBackground(
          'html { background-image: url("data:image/png;base64,AAAA"); }',
        ),
        isTrue,
      );
      expect(
        AdvancedRendering.themeCssPaintsChatBackground(
          'body { background: transparent; }',
        ),
        isFalse,
      );
      expect(
        AdvancedRendering.themeCssPaintsChatBackground(
          '/* html { background: red; } */\n'
          '.lt-message { background: red; }',
        ),
        isFalse,
      );
    });
  });

  group('主题资源重写', () {
    test('相对 url 换成 data:，网络 / file / 逃逸路径清空', () {
      final assets = <String, String>{
        'background.png': 'data:image/png;base64,AAAA',
        'assets/foo.webp': 'data:image/webp;base64,BBBB',
      };
      final css = AdvancedRendering.rewriteCssAssetUrls(
        '.a { background: url(background.png); }\n'
        '.b { background: url("assets/foo.webp"); }\n'
        '.c { background: url(https://evil.example/x.png); }\n'
        '.d { background: url(//evil.example/x.png); }\n'
        '.e { background: url(assets/../secret.png); }\n',
        assets,
      );
      expect(css, contains('url("data:image/png;base64,AAAA")'));
      expect(css, contains('url("data:image/webp;base64,BBBB")'));
      expect(css, isNot(contains('https://evil')));
      expect(css, isNot(contains('//evil')));
      expect(css, isNot(contains('secret.png')));
      expect(css, contains('url("")'));
    });
  });

  group('CSP / 文档', () {
    test('气泡 JS 关：script-src none，图片只允许 data:', () {
      final csp = AdvancedRendering.contentSecurityPolicy(allowScripts: false);
      expect(csp, contains("script-src 'none'"));
      expect(csp, contains('img-src data:'));
      expect(csp, contains("connect-src 'none'"));
      expect(csp, contains("frame-src 'none'"));
      expect(csp, isNot(contains('https:')));
    });

    test('气泡 JS 开：只放开 inline script，网络仍然禁止', () {
      final csp = AdvancedRendering.contentSecurityPolicy(allowScripts: true);
      expect(csp, contains("script-src 'unsafe-inline'"));
      expect(csp, isNot(contains("script-src 'none'")));
      expect(csp, contains("connect-src 'none'"));
      expect(csp, contains('img-src data:'));
    });

    test('消息文档带 CSP、文字颜色、主题 CSS', () {
      final doc = AdvancedRendering.buildMessageDocument(
        messageHtml: '<span>红色</span>',
        textColor: '#112233',
        backgroundColor: '#FFFFFF',
        fontSize: 16,
        themeCss: '.x { color: red; }',
      );
      expect(doc, contains('Content-Security-Policy'));
      // 测高脚本用一次性 nonce；页面里普通 <script> 仍然不被放行。
      expect(doc, contains("script-src 'nonce-"));
      expect(doc, isNot(contains("script-src 'unsafe-inline'")));
      expect(doc, contains('img-src data:'));
      expect(doc, isNot(contains('https:')));
      expect(doc, contains('font-size: 16px'));
      expect(doc, contains('.x { color: red; }'));
      expect(AdvancedRendering.cssColor(0xFF112233), contains('17, 34, 51'));
    });

    test('消息文档锁定 html/body 滚动，主题 CSS 不能再打开气泡滚动条', () {
      final doc = AdvancedRendering.buildMessageDocument(
        messageHtml: '<p>气泡内容</p>',
        textColor: '#112233',
        backgroundColor: '#FFFFFF',
        themeCss: 'html, body { overflow: auto !important; }',
      );
      expect(doc, contains('overflow: hidden !important'));
      expect(doc, contains('overscroll-behavior: none !important'));
      // 主题规则在前，锁定规则在后；同样带 !important 时后者胜出。
      expect(
        doc.lastIndexOf('overflow: hidden !important'),
        greaterThan(doc.indexOf('overflow: auto !important')),
      );
    });

    test('气泡 JS 关时 nonce 只放行 App 测高脚本，不放行任意 inline script', () {
      final csp = AdvancedRendering.contentSecurityPolicy(
        allowScripts: false,
        nonce: 'abc123',
      );
      expect(csp, contains("script-src 'nonce-abc123'"));
      expect(csp, isNot(contains("script-src 'none'")));
      expect(csp, isNot(contains("script-src 'unsafe-inline'")));
      expect(csp, contains('img-src data:'));
      expect(csp, isNot(contains('https:')));

      final doc = AdvancedRendering.buildMessageDocument(
        messageHtml: '<span>红色</span>',
        textColor: '#112233',
        backgroundColor: '#FFFFFF',
      );
      final script = RegExp(r'<script nonce="([0-9a-f]+)">').firstMatch(doc);
      expect(script, isNotNull);
      expect(doc, contains("script-src 'nonce-${script!.group(1)}'"));
    });

    test('高度估算对单行 span 保持紧凑', () {
      final h = AdvancedRendering.estimateHeight(
        '<span style="color:red">红色</span>',
        width: 300,
        fontSize: 15,
      );
      expect(h, lessThan(80));
      expect(h, greaterThanOrEqualTo(28));
    });
  });

  group('自定义主题', () {
    test('创建、读回、更新 CSS/JS', () async {
      const theme = CustomTheme(
        id: 't1',
        name: '夜雨',
        customCss: '.bubble { border-radius: 14px; }',
        customJs: 'document.body.dataset.x = "1";',
      );
      await CustomThemeStore.save(theme);
      final loaded = await CustomThemeStore.load('t1');
      expect(loaded, isNotNull);
      expect(loaded!.name, '夜雨');
      expect(loaded.customCss, contains('border-radius'));
      expect(loaded.customJs, contains('dataset'));

      final all = await CustomThemeStore.list();
      expect(all.map((t) => t.id), contains('t1'));

      await CustomThemeStore.save(theme.copyWith(customCss: '.x{}'));
      final updated = await CustomThemeStore.load('t1');
      expect(updated!.customCss, '.x{}');
    });

    test('per-chat 绑定：套用、读回、清除', () async {
      const theme = CustomTheme(
        id: 't2',
        name: '暖砂',
        customCss: 'body { background: #fff; }',
      );
      await CustomThemeStore.save(theme);

      await CustomThemeStore.bindChat('chat-a', 't2');
      expect(await CustomThemeStore.themeIdForChat('chat-a'), 't2');
      final forChat = await CustomThemeStore.loadForChat('chat-a');
      expect(forChat?.id, 't2');

      await CustomThemeStore.bindChat('chat-a', null);
      expect(await CustomThemeStore.themeIdForChat('chat-a'), isNull);
      expect(await CustomThemeStore.loadForChat('chat-a'), isNull);
    });

    test('background 字段随 copyWith / JSON 往返，不安全路径不认', () {
      const theme = CustomTheme(
        id: 't-bg',
        name: '背景',
        customCss: '.a{}',
        background: 'assets/bg.webp',
      );
      expect(theme.hasBackground, isTrue);
      expect(theme.toJson()['background'], 'assets/bg.webp');
      final back = CustomTheme.fromJson(theme.toJson());
      expect(back?.background, 'assets/bg.webp');
      expect(theme.copyWith().background, 'assets/bg.webp');
      expect(theme.copyWith(background: null).hasBackground, isFalse);
      final unsafe = CustomTheme.fromJson({
        'id': 't-bad',
        'name': '坏路径',
        'background': '../secret.png',
      });
      expect(unsafe?.background, isNull);
    });

    test('richTextCss 可选字段随 copyWith / JSON 往返，默认空串', () {
      const theme = CustomTheme(
        id: 't-rich',
        name: '富文本',
        customCss: '.lt-message{}',
        richTextCss: '.lt-rich-quote { color: pink; }',
      );
      expect(theme.hasRichTextCss, isTrue);
      expect(theme.toJson()['richTextCss'], '.lt-rich-quote { color: pink; }');
      final back = CustomTheme.fromJson(theme.toJson());
      expect(back?.richTextCss, '.lt-rich-quote { color: pink; }');
      expect(theme.copyWith().richTextCss, '.lt-rich-quote { color: pink; }');
      expect(const CustomTheme(id: 't-empty', name: '空').richTextCss, isEmpty);
      expect(
        CustomTheme.fromJson({'id': 't-old', 'name': '旧主题'})?.richTextCss,
        isEmpty,
      );
    });

    test('删除主题会清掉引用它的聊天绑定', () async {
      const theme = CustomTheme(id: 't3', name: '待删', customCss: '.a{}');
      await CustomThemeStore.save(theme);
      await CustomThemeStore.bindChat('chat-b', 't3');
      await CustomThemeStore.delete('t3');
      expect(await CustomThemeStore.load('t3'), isNull);
      expect(await CustomThemeStore.themeIdForChat('chat-b'), isNull);
    });
  });

  group('主题聊天背景资源', () {
    final png = Uint8List.fromList(<int>[
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
    ]);
    final webp = Uint8List.fromList(utf8.encode('RIFF....WEBP'));

    test('zip 根背景图与 assets/** 落盘，url 可变成 data:', () async {
      final archive = Archive();
      void add(String name, List<int> bytes) {
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      add('custom.css', utf8.encode('.x{background:url(background.png)}'));
      add('background.png', png);
      add('assets/foo.webp', webp);
      final encoded = ZipEncoder().encode(archive) ?? const <int>[];
      final theme = await CustomThemeStore.importZipBytes(
        Uint8List.fromList(encoded),
      );
      expect(theme.background, 'background.png');
      expect(
        await CustomThemeStore.readAssetBytes(theme.id, 'background.png'),
        equals(png),
      );
      expect(
        await CustomThemeStore.readAssetBytes(theme.id, 'assets/foo.webp'),
        equals(webp),
      );
      final assets = await CustomThemeStore.loadAssetDataUris(theme.id);
      expect(assets['background.png'], startsWith('data:image/png;base64,'));
      expect(assets['assets/foo.webp'], startsWith('data:image/webp;base64,'));
      final rewritten = AdvancedRendering.rewriteCssAssetUrls(
        theme.customCss,
        assets,
      );
      expect(rewritten, contains('data:image/png;base64,'));
      final doc = AdvancedRendering.buildChatBackgroundDocument(
        themeCss: theme.customCss,
        backgroundDataUri: assets['background.png'],
        assetDataUris: assets,
      );
      expect(doc, contains('data:image/png;base64,'));
      expect(doc, isNot(contains('url(background.png)')));
    });

    test('路径穿越 / 绝对路径 / scheme 的资源不落盘', () async {
      final archive = Archive();
      void add(String name, List<int> bytes) {
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      add('custom.css', utf8.encode('body{color:red}'));
      add('assets/../secret.png', png);
      add('/absolute.png', png);
      add('https://evil.example/x.png', png);
      final encoded = ZipEncoder().encode(archive) ?? const <int>[];
      final theme = await CustomThemeStore.importZipBytes(
        Uint8List.fromList(encoded),
      );
      expect(theme.background, isNull);
      final assets = await CustomThemeStore.loadAssetDataUris(theme.id);
      expect(assets.containsKey('assets/../secret.png'), isFalse);
      expect(assets.keys.any((k) => k.contains('secret')), isFalse);
      expect(
        File('${Storage.docsDir.path}/custom_themes/secret.png').existsSync(),
        isFalse,
      );
    });

    test('复制主题会复制背景；删除会清理资源目录', () async {
      const theme = CustomTheme(
        id: 'theme_bg_source',
        name: '背景源',
        customCss: 'body{background:url(background.png)}',
        background: 'background.png',
      );
      await CustomThemeStore.save(theme, backgroundBytes: png);
      expect(
        await CustomThemeStore.readAssetBytes(theme.id, 'background.png'),
        equals(png),
      );

      final copy = await CustomThemeStore.copyTheme(
        theme,
        id: 'theme_bg_copy',
        name: '背景副本',
      );
      expect(copy.isBuiltIn, isFalse);
      expect(copy.background, 'background.png');
      expect(
        await CustomThemeStore.readAssetBytes(copy.id, 'background.png'),
        equals(png),
      );

      await CustomThemeStore.delete(theme.id);
      expect(await CustomThemeStore.load(theme.id), isNull);
      expect(
        await CustomThemeStore.readAssetBytes(theme.id, 'background.png'),
        isNull,
      );
      final all = await CustomThemeStore.list();
      expect(all.take(3).map((t) => t.id).toList(), [
        'builtin_fresh',
        'builtin_novel',
        'builtin_highlight',
      ]);

      await CustomThemeStore.delete(copy.id);
      expect(
        await CustomThemeStore.readAssetBytes(copy.id, 'background.png'),
        isNull,
      );
    });
  });

  group('内置主题预设', () {
    test('三个预设排在列表最前：有 CSS、无 JS、标记 builtIn', () async {
      final all = await CustomThemeStore.list();
      expect(all.length, greaterThanOrEqualTo(3));
      expect(all.take(3).map((t) => t.id).toList(), [
        'builtin_fresh',
        'builtin_novel',
        'builtin_highlight',
      ]);
      expect(all.take(3).map((t) => t.name).toList(), ['清爽气泡', '小说', '对话高亮']);
      for (final theme in all.take(3)) {
        expect(theme.builtIn, isTrue);
        expect(theme.isBuiltIn, isTrue);
        expect(theme.hasCss, isTrue);
        expect(theme.customJs, isEmpty);
      }
      final css = {for (final t in all.take(3)) t.id: t.customCss};
      // 清爽气泡仍是气泡（紫晕、更松）；小说去壳并区分说者；对话高亮把强调色带进气泡。
      expect(css['builtin_fresh'], contains('padding: 13px 18px'));
      expect(css['builtin_fresh'], contains('--lt-primary'));
      expect(css['builtin_fresh'], contains('--lt-wash-base'));
      expect(css['builtin_fresh'], isNot(contains('border-radius: 0')));
      expect(css['builtin_fresh'], isNot(contains('backdrop-filter')));
      expect(css['builtin_novel'], contains('background: transparent'));
      expect(css['builtin_novel'], contains('border-radius: 0'));
      expect(css['builtin_novel'], contains('blockquote'));
      expect(css['builtin_novel'], contains('font-weight: 500'));
      expect(css['builtin_novel'], contains('html.lt-chat-bg'));
      expect(css['builtin_highlight'], contains('var(--lt-accent)'));
      expect(css['builtin_highlight'], contains('q::before'));
      expect(css['builtin_highlight'], contains('.lt-message.lt-user'));
      expect(css['builtin_highlight'], contains('--lt-wash-base'));
      expect(css['builtin_highlight'], isNot(contains('border-radius: 0')));
    });

    test('load / bindChat / loadForChat 都能解析内置 id', () async {
      final loaded = await CustomThemeStore.load('builtin_novel');
      expect(loaded, isNotNull);
      expect(loaded!.name, '小说');
      expect(loaded.builtIn, isTrue);

      await CustomThemeStore.bindChat('chat-builtin', 'builtin_novel');
      final forChat = await CustomThemeStore.loadForChat('chat-builtin');
      expect(forChat?.id, 'builtin_novel');
      expect(forChat?.customCss, loaded.customCss);

      await CustomThemeStore.bindChat('chat-builtin', null);
      expect(await CustomThemeStore.loadForChat('chat-builtin'), isNull);
    });

    test('delete 内置 id 不会把它从列表里删掉', () async {
      await CustomThemeStore.delete('builtin_fresh');
      final all = await CustomThemeStore.list();
      expect(all.map((t) => t.id), contains('builtin_fresh'));
      expect(await CustomThemeStore.load('builtin_fresh'), isNotNull);
    });

    test('save 拒绝覆盖内置；复制成新用户主题后可保存', () async {
      final preset = await CustomThemeStore.load('builtin_highlight');
      expect(preset, isNotNull);
      await expectLater(
        CustomThemeStore.save(preset!),
        throwsA(isA<StateError>()),
      );

      final copy = preset.copyWith(
        id: CustomThemeStore.newThemeId(),
        name: '我的高亮',
        builtIn: false,
      );
      await CustomThemeStore.save(copy);
      final loaded = await CustomThemeStore.load(copy.id);
      expect(loaded, isNotNull);
      expect(loaded!.builtIn, isFalse);
      expect(loaded.name, '我的高亮');
      expect(loaded.customCss, preset.customCss);

      final all = await CustomThemeStore.list();
      expect(all.map((t) => t.id), contains(copy.id));
      expect(all.map((t) => t.id), contains('builtin_highlight'));
    });

    test('未绑定 / id 缺失仍返回 null（默认 UI 不变）', () async {
      expect(await CustomThemeStore.loadForChat('chat-none'), isNull);
      expect(await CustomThemeStore.load('missing-theme'), isNull);
      expect(await CustomThemeStore.load(''), isNull);
    });

    test('未绑定聊天在有效主题下回落到图书馆；显式关闭则不用主题', () async {
      final effective = await CustomThemeStore.loadEffectiveForChat(
        'chat-none',
      );
      expect(effective, isNotNull);
      expect(effective!.id, CustomThemeStore.defaultChatThemeId);
      expect(effective.id, 'builtin_bg_library');
      expect(effective.hasBackground, isTrue);
      expect(effective.customCss, CustomThemeStore.sceneBubbleCss);

      await CustomThemeStore.bindChat('chat-none', 'builtin_bg_street');
      final street = await CustomThemeStore.loadEffectiveForChat('chat-none');
      expect(street?.id, 'builtin_bg_street');

      await CustomThemeStore.bindChat('chat-none', CustomThemeStore.noThemeId);
      expect(
        await CustomThemeStore.themeIdForChat('chat-none'),
        CustomThemeStore.noThemeId,
      );
      expect(await CustomThemeStore.loadForChat('chat-none'), isNull);
      expect(await CustomThemeStore.loadEffectiveForChat('chat-none'), isNull);

      await CustomThemeStore.bindChat('chat-none', null);
      expect(await CustomThemeStore.themeIdForChat('chat-none'), isNull);
      expect(
        (await CustomThemeStore.loadEffectiveForChat('chat-none'))?.id,
        'builtin_bg_library',
      );
    });
  });

  group('内置场景背景主题', () {
    const scenes = <(String, String, String)>[
      ('builtin_bg_library', '图书馆', 'assets/chat_backgrounds/library.jpg'),
      ('builtin_bg_classroom', '教室', 'assets/chat_backgrounds/classroom.jpg'),
      ('builtin_bg_cafe', '咖啡馆', 'assets/chat_backgrounds/cafe.jpg'),
      ('builtin_bg_bedroom', '卧室', 'assets/chat_backgrounds/bedroom.jpg'),
      ('builtin_bg_street', '雨夜街道', 'assets/chat_backgrounds/street.jpg'),
    ];

    test('五个场景主题排在三个 CSS 预设之后，用户主题仍在最后', () async {
      await CustomThemeStore.save(
        const CustomTheme(id: 'scene_user', name: '用户主题', customCss: '.x{}'),
      );
      final all = await CustomThemeStore.list();
      expect(all.take(8).map((t) => t.id).toList(), [
        'builtin_fresh',
        'builtin_novel',
        'builtin_highlight',
        ...scenes.map((s) => s.$1),
      ]);
      expect(all.take(8).map((t) => t.name).toList(), [
        '清爽气泡',
        '小说',
        '对话高亮',
        ...scenes.map((s) => s.$2),
      ]);
      expect(
        all.indexWhere((t) => t.id == 'scene_user'),
        greaterThanOrEqualTo(8),
      );
      for (final (id, _, _) in scenes) {
        final theme = await CustomThemeStore.load(id);
        expect(theme, isNotNull);
        expect(theme!.builtIn, isTrue);
        expect(theme.hasBackground, isTrue);
        expect(theme.customCss, CustomThemeStore.sceneBubbleCss);
        expect(theme.customCss, contains('padding: 10px 14px'));
        expect(
          theme.customCss,
          contains('color-mix(in srgb, var(--lt-primary) 42%, transparent)'),
        );
        expect(theme.customCss, contains('rgba(16, 14, 18, 0.62)'));
        expect(theme.customCss, contains('border-radius: 16px 16px 4px 16px'));
        expect(theme.customCss, contains('border-radius: 16px 16px 16px 4px'));
        expect(theme.customCss, isNot(contains('backdrop-filter')));
        expect(theme.customJs, isEmpty);
        expect(theme.background, 'background.jpg');
      }
    });

    test('内置背景能从 asset bundle 读成 data:image/jpeg URI', () async {
      for (final (id, _, bundled) in scenes) {
        final theme = await CustomThemeStore.load(id);
        expect(theme?.bundledAsset, bundled);
        final assets = await CustomThemeStore.loadAssetDataUris(id);
        final uri = assets['background.jpg'];
        expect(uri, startsWith('data:image/jpeg;base64,'));
        final bytes = base64Decode(uri!.substring(uri.indexOf(',') + 1));
        expect(bytes[0], 0xFF);
        expect(bytes[1], 0xD8);
      }
    });

    test('复制内置场景主题会把 JPEG 写进新主题资源目录', () async {
      final source = await CustomThemeStore.load('builtin_bg_library');
      expect(source, isNotNull);
      final copy = await CustomThemeStore.copyTheme(
        source!,
        id: 'theme_scene_copy',
        name: '我的图书馆',
      );
      expect(copy.isBuiltIn, isFalse);
      expect(copy.bundledAsset, isNull);
      expect(copy.background, 'background.jpg');
      expect(copy.customCss, source.customCss);
      expect(copy.customCss, CustomThemeStore.sceneBubbleCss);
      final bytes = await CustomThemeStore.readAssetBytes(
        copy.id,
        copy.background,
      );
      expect(bytes, isNotNull);
      expect(bytes![0], 0xFF);
      expect(bytes[1], 0xD8);
      final assets = await CustomThemeStore.loadAssetDataUris(copy.id);
      expect(assets['background.jpg'], startsWith('data:image/jpeg;base64,'));
    });

    test('delete 内置场景 id 不抛错，也不会从 list() 消失', () async {
      await CustomThemeStore.delete('builtin_bg_library');
      final all = await CustomThemeStore.list();
      expect(all.map((t) => t.id), contains('builtin_bg_library'));
      expect(await CustomThemeStore.load('builtin_bg_library'), isNotNull);
    });

    test('和室已移除：目录只有五个场景', () async {
      expect(
        CustomThemeStore.builtins
            .where((t) => t.id.startsWith('builtin_bg_'))
            .length,
        5,
      );
      expect(CustomThemeStore.builtinById('builtin_bg_tatami'), isNull);
      expect(await CustomThemeStore.load('builtin_bg_tatami'), isNull);
      expect(
        CustomThemeStore.builtins.map((t) => t.name),
        isNot(contains('和室')),
      );
      expect(
        ChatBackgroundCache.bundledAssets,
        isNot(contains('assets/chat_backgrounds/tatami.jpg')),
      );
    });

    test('旧 tatami 默认 / 首页设置回落图书馆', () {
      AppSettings.defaultBackgroundId = 'builtin_bg_tatami';
      expect(AppSettings.defaultBackgroundId, 'builtin_bg_library');
      AppSettings.homeBackgroundId = 'builtin_bg_tatami';
      expect(AppSettings.homeBackgroundId, 'builtin_bg_library');
    });

    test('旧 tatami / 已删除背景绑定回落图书馆', () async {
      await CustomThemeStore.setChatPart(
        'chat-old-tatami',
        backgroundId: 'builtin_bg_tatami',
      );
      final tatami = await CustomThemeStore.resolveForChat('chat-old-tatami');
      expect(tatami.backgroundId, 'builtin_bg_library');

      await CustomThemeStore.setChatPart(
        'chat-missing-bg',
        backgroundId: 'user_bg_deleted',
      );
      final missing = await CustomThemeStore.resolveForChat('chat-missing-bg');
      expect(missing.backgroundId, 'builtin_bg_library');
    });

    test('上传背景写入磁盘并出现在 list，删除后清理文件', () async {
      // 1x1 PNG：确认缩略图拿到的是可读的真实图片文件，而不只是 4 字节签名。
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
        '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final theme = await CustomThemeStore.saveUploadedBackground(
        bytes: bytes,
        fileName: '海边.png',
        id: 'user_bg_test',
      );
      expect(theme.id, 'user_bg_test');
      expect(theme.name, '海边');
      expect(theme.hasBackground, isTrue);
      expect(theme.isBuiltIn, isFalse);
      expect(
        (await CustomThemeStore.list()).map((t) => t.id),
        contains('user_bg_test'),
      );
      final stored = await CustomThemeStore.readAssetBytes(
        theme.id,
        theme.background,
      );
      expect(stored, bytes);

      // 选择器缩略图专用的磁盘解析：文件存在、路径落在主题资源目录内。
      final thumbFile = CustomThemeStore.backgroundImageFile(theme);
      expect(thumbFile, isNotNull);
      expect(thumbFile!.existsSync(), isTrue);
      expect(thumbFile.path, endsWith('background.png'));
      expect(await thumbFile.readAsBytes(), bytes);
      expect(
        CustomThemeStore.backgroundImageFile(
          theme.copyWith(background: '../escape.png'),
        ),
        isNull,
      );
      expect(
        CustomThemeStore.backgroundImageFile(CustomThemeStore.builtins.first),
        isNull,
      );

      AppSettings.defaultBackgroundId = theme.id;
      await CustomThemeStore.delete(theme.id);
      expect(
        (await CustomThemeStore.list()).map((t) => t.id),
        isNot(contains('user_bg_test')),
      );
      expect(
        await CustomThemeStore.readAssetBytes(theme.id, theme.background),
        isNull,
      );
      expect(CustomThemeStore.backgroundImageFile(theme), isNull);
    });

    test('文件名缺失时上传背景叫「背景」', () async {
      final theme = await CustomThemeStore.saveUploadedBackground(
        bytes: Uint8List.fromList(<int>[1, 2, 3]),
        fileName: '',
        id: 'user_bg_noname',
      );
      expect(theme.name, '背景');
    });
  });

  group('外观四件套', () {
    File bindingsFile() =>
        File('${Storage.docsDir.path}/custom_themes/bindings.json');

    void writeLegacyBindings(Map<String, String> values) {
      final file = bindingsFile();
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode(values));
    }

    test('旧字符串 themeId 读回时迁移成四件套，旧聊天外观不变', () async {
      const legacy = CustomTheme(
        id: 'theme_legacy_parts',
        name: '旧版主题',
        customCss: '.lt-message { color: #123456; }',
        customJs: 'document.body.dataset.legacy = "1";',
        richTextCss: '.lt-rich-quote { color: pink; }',
        background: 'background.jpg',
      );
      await CustomThemeStore.save(legacy);
      writeLegacyBindings({'chat-legacy': legacy.id});

      // 旧版只存一个 id：按主题内容拆成背景 / 气泡 / 富文本三件。
      final expected = AppearanceParts.fromLegacyThemeId(
        legacy.id,
        theme: legacy,
      );
      expect(expected.backgroundId, legacy.id);
      expect(expected.bubblesId, legacy.id);
      expect(expected.richTextId, legacy.id);
      expect(expected.chromeId, isNull);

      final parts = await CustomThemeStore.partsOverrideForChat('chat-legacy');
      expect(parts, expected);

      // 读回时已经写回四件套 JSON，而不是继续保留字符串。
      final raw =
          jsonDecode(bindingsFile().readAsStringSync()) as Map<String, dynamic>;
      expect(raw['chat-legacy'], isA<Map>());
      expect(raw['chat-legacy'], {
        'backgroundId': legacy.id,
        'bubblesId': legacy.id,
        'chromeId': null,
        'richTextId': legacy.id,
      });

      // 迁移前后聊天实际使用的主题层保持一致。
      final oldView = await CustomThemeStore.load(legacy.id);
      final layers = await CustomThemeStore.loadEffectiveThemeLayers(
        'chat-legacy',
      );
      expect(layers.parts, expected);
      expect(layers.backgroundTheme?.id, legacy.id);
      expect(layers.bubblesTheme?.id, legacy.id);
      expect(layers.richTextTheme?.id, legacy.id);
      final composed = layers.composedTheme;
      expect(composed, isNotNull);
      expect(composed!.customCss, oldView!.customCss);
      expect(composed.customJs, oldView.customJs);
      expect(composed.richTextCss, oldView.richTextCss);
      expect(composed.background, oldView.background);
    });

    test('旧内置场景绑定迁移后仍是同一个背景和气泡', () async {
      expect(
        AppearanceParts.fromLegacyThemeId('builtin_bg_library'),
        const AppearanceParts(
          backgroundId: 'builtin_bg_library',
          bubblesId: 'builtin_bg_library',
        ),
      );
      expect(
        AppearanceParts.fromLegacyThemeId('builtin_fresh'),
        const AppearanceParts(bubblesId: 'builtin_fresh'),
      );

      writeLegacyBindings({'chat-scene': 'builtin_bg_library'});
      final parts = await CustomThemeStore.partsOverrideForChat('chat-scene');
      expect(
        parts,
        const AppearanceParts(
          backgroundId: 'builtin_bg_library',
          bubblesId: 'builtin_bg_library',
        ),
      );
      final raw =
          jsonDecode(bindingsFile().readAsStringSync()) as Map<String, dynamic>;
      expect(raw['chat-scene'], isA<Map>());

      final composed = (await CustomThemeStore.loadEffectiveThemeLayers(
        'chat-scene',
      )).composedTheme;
      expect(composed?.id, 'builtin_bg_library');
      expect(composed?.customCss, CustomThemeStore.sceneBubbleCss);
      expect(composed?.background, 'background.jpg');
      expect(composed?.bundledAsset, 'assets/chat_backgrounds/library.jpg');
    });

    test('独立设置气泡不会改动背景件', () async {
      await CustomThemeStore.setChatPart(
        'chat-independent',
        bubblesId: 'builtin_fresh',
      );
      var parts = await CustomThemeStore.partsOverrideForChat(
        'chat-independent',
      );
      expect(parts?.bubblesId, 'builtin_fresh');
      expect(parts?.backgroundId, isNull);
      var resolved = await CustomThemeStore.resolveForChat('chat-independent');
      expect(resolved.backgroundId, AppSettings.kDefaultBackgroundId);

      await CustomThemeStore.setChatPart(
        'chat-independent',
        backgroundId: 'builtin_bg_cafe',
      );
      await CustomThemeStore.setChatPart(
        'chat-independent',
        bubblesId: 'builtin_highlight',
      );
      parts = await CustomThemeStore.partsOverrideForChat('chat-independent');
      expect(parts?.backgroundId, 'builtin_bg_cafe');
      expect(parts?.bubblesId, 'builtin_highlight');
      resolved = await CustomThemeStore.resolveForChat('chat-independent');
      expect(resolved.backgroundId, 'builtin_bg_cafe');
      expect(resolved.bubblesId, 'builtin_highlight');
    });

    test('默认聊天背景是图书馆', () {
      expect(AppSettings.kDefaultBackgroundId, 'builtin_bg_library');
      expect(AppSettings.defaultBackgroundId, 'builtin_bg_library');
      expect(AppSettings.defaultBackgroundId, AppSettings.kDefaultBackgroundId);

      AppSettings.defaultBackgroundId = 'builtin_bg_cafe';
      expect(AppSettings.defaultBackgroundId, 'builtin_bg_cafe');
      AppSettings.defaultBackgroundId = '';
      expect(AppSettings.defaultBackgroundId, 'builtin_bg_library');
    });

    test('首页壁纸默认教室，且与聊天默认背景独立', () {
      expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');
      expect(
        AppSettings.homeBackgroundId,
        AppSettings.kDefaultHomeBackgroundId,
      );

      AppSettings.defaultBackgroundId = 'builtin_bg_cafe';
      expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');

      AppSettings.homeBackgroundId = 'builtin_bg_street';
      expect(AppSettings.homeBackgroundId, 'builtin_bg_street');
      expect(AppSettings.defaultBackgroundId, 'builtin_bg_cafe');

      AppSettings.homeBackgroundId = '';
      expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');
    });

    test('无覆盖或部件字段为空时回落应用默认', () async {
      AppSettings.defaultBackgroundId = 'builtin_bg_cafe';
      AppSettings.defaultBubblesId = 'builtin_fresh';
      AppSettings.defaultChromeId = null;
      AppSettings.defaultRichTextId = 'builtin_highlight';

      final defaults = CustomThemeStore.appDefaultParts();
      expect(defaults.backgroundId, 'builtin_bg_cafe');
      expect(await CustomThemeStore.resolveForChat('chat-unbound'), defaults);

      // 只覆盖气泡：其它未设置的件（含背景）继续继承 App 默认。
      await CustomThemeStore.bindChatParts(
        'chat-partial',
        const AppearanceParts(bubblesId: 'builtin_novel'),
      );
      final resolved = await CustomThemeStore.resolveForChat('chat-partial');
      expect(resolved.bubblesId, 'builtin_novel');
      expect(resolved.backgroundId, defaults.backgroundId);
      expect(resolved.chromeId, defaults.chromeId);
      expect(resolved.richTextId, defaults.richTextId);
    });
  });

  group('插件挂载解析', () {
    test('有效挂载点与查询参数', () {
      expect(HtmlMount.parse('/chat/body/end')?.surface, '/chat/body/end');
      final m = HtmlMount.parse('/messages/end?role=character&position=last');
      expect(m, isNotNull);
      expect(m!.surface, '/messages/end');
      expect(m.role, 'character');
      expect(m.lastOnly, isTrue);
      expect(m.matchesRole('assistant'), isTrue);
      expect(m.matchesRole('user'), isFalse);
      expect(
        HtmlMount.parse('/messages/start?role=user')!.matchesRole('user'),
        isTrue,
      );
    });

    test('不认识的挂载面 / role / position 返回 null', () {
      expect(HtmlMount.parse('/chat/nope'), isNull);
      expect(HtmlMount.parse('/messages/end?role=host'), isNull);
      expect(HtmlMount.parse('/messages/end?position=first'), isNull);
      expect(HtmlMount.parse('chat/body/end'), isNull);
    });

    test('不安全 src：../、绝对路径、scheme、反斜杠都拒绝', () {
      expect(HtmlFragment.isSafeSrc('ui/panel.html'), isTrue);
      expect(HtmlFragment.isSafeSrc('../secret.html'), isFalse);
      expect(HtmlFragment.isSafeSrc('/etc/passwd'), isFalse);
      expect(HtmlFragment.isSafeSrc('file:///etc/passwd'), isFalse);
      expect(HtmlFragment.isSafeSrc('http://example.com/a.html'), isFalse);
      expect(HtmlFragment.isSafeSrc(r'ui\panel.html'), isFalse);
      expect(HtmlFragment.isSafeSrc('ui/%2e%2e/secret.html'), isFalse);
    });

    test('顶层 htmlFragments 与 contributes.htmlFragments 都接受', () {
      final top = PluginManifest.parse({
        'id': 'com.example.statusbar',
        'name': '示例状态栏',
        'version': '1.0.0',
        'htmlFragments': [
          {
            'id': 'chat-panel',
            'src': 'ui/panel.html',
            'mount': '/chat/body/end',
          },
        ],
      });
      expect(top.id, 'com.example.statusbar');
      expect(top.fragments, hasLength(1));
      expect(top.fragments.first.mount.surface, '/chat/body/end');

      final tavo = PluginManifest.parse({
        'id': 'com.example.tavo',
        'name': 'Tavo 风格',
        'contributes': {
          'htmlFragments': [
            {
              'id': 'tail',
              'src': 'ui/tail.html',
              'mount': '/messages/end?role=character&position=last',
            },
          ],
        },
      });
      expect(tavo.fragments, hasLength(1));
      expect(tavo.fragments.first.mount.role, 'character');
    });

    test('manifest 里的不安全片段会抛 FormatException', () {
      expect(
        () => PluginManifest.parse({
          'id': 'x',
          'htmlFragments': [
            {'src': '../evil.html', 'mount': '/chat/body/end'},
          ],
        }),
        throwsFormatException,
      );
      expect(
        () => PluginManifest.parse({'name': '缺 id'}),
        throwsFormatException,
      );
    });
  });

  group('插件导入与挂载过滤', () {
    test('导入 zip、默认不启用、启用后能读到内联文档', () async {
      final archive = Archive();
      final manifest = '''
{
  "id": "com.example.statusbar",
  "name": "示例状态栏",
  "version": "1.0.0",
  "htmlFragments": [
    { "id": "chat-panel", "src": "ui/panel.html", "mount": "/chat/body/end" }
  ]
}
''';
      final panel = '<div id="p"><span style="color:red">状态</span></div>';
      final mBytes = Uint8List.fromList(utf8.encode(manifest));
      final pBytes = Uint8List.fromList(utf8.encode(panel));
      archive.addFile(ArchiveFile('manifest.json', mBytes.length, mBytes));
      archive.addFile(ArchiveFile('ui/panel.html', pBytes.length, pBytes));
      final encoded = ZipEncoder().encode(archive) ?? const <int>[];

      AppSettings.advancedRenderingEnabled = true;
      final plugin = await HtmlPluginStore.importZipBytes(
        Uint8List.fromList(encoded),
      );
      expect(plugin.id, 'com.example.statusbar');
      expect(plugin.enabled, isFalse);
      final listed = await HtmlPluginStore.list();
      expect(listed, hasLength(1));
      expect(listed.first.enabled, isFalse);

      await HtmlPluginStore.setEnabled(plugin.id, true);
      final loaded = await HtmlPluginStore.loadEnabledFragments(
        themeCss: '.theme { color: blue; }',
        allowScripts: false,
      );
      expect(loaded, hasLength(1));
      expect(loaded.first.document, contains('状态'));
      expect(loaded.first.document, contains('.theme { color: blue; }'));
      expect(loaded.first.document, contains("script-src 'none'"));
      expect(
        loaded.first.matchesMessage(role: 'assistant', isLastOfRole: true),
        isFalse,
      );

      await HtmlPluginStore.delete(plugin.id);
      expect(await HtmlPluginStore.list(), isEmpty);
    });

    test('缺片段文件的包被拒绝', () async {
      final archive = Archive();
      final manifest = '''
{
  "id": "com.example.broken",
  "name": "坏包",
  "htmlFragments": [
    { "src": "ui/missing.html", "mount": "/chat/body/end" }
  ]
}
''';
      final b = Uint8List.fromList(utf8.encode(manifest));
      archive.addFile(ArchiveFile('manifest.json', b.length, b));
      final encoded = ZipEncoder().encode(archive) ?? const <int>[];
      expect(
        () => HtmlPluginStore.importZipBytes(Uint8List.fromList(encoded)),
        throwsFormatException,
      );
    });
  });
}
