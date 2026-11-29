import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:litetavern/services/advanced_rendering.dart';
import 'package:litetavern/services/custom_themes.dart';
import 'package:litetavern/services/html_plugins.dart';
import 'package:litetavern/services/storage.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
    tmp = Directory.systemTemp.createTempSync('litetavern_advanced_');
    Storage.initForTest(tmp);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('高级前端渲染偏好', () {
    test('三个开关默认都是关（pref 缺失 = false）', () {
      expect(AppSettings.advancedRenderingEnabled, isFalse);
      expect(AppSettings.bubbleJavascriptEnabled, isFalse);
      expect(AppSettings.themeJavascriptEnabled, isFalse);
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
      expect(doc, contains("script-src 'none'"));
      expect(doc, contains('font-size: 16px'));
      expect(doc, contains('.x { color: red; }'));
      expect(AdvancedRendering.cssColor(0xFF112233), contains('17, 34, 51'));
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

    test('删除主题会清掉引用它的聊天绑定', () async {
      const theme =
          CustomTheme(id: 't3', name: '待删', customCss: '.a{}');
      await CustomThemeStore.save(theme);
      await CustomThemeStore.bindChat('chat-b', 't3');
      await CustomThemeStore.delete('t3');
      expect(await CustomThemeStore.load('t3'), isNull);
      expect(await CustomThemeStore.themeIdForChat('chat-b'), isNull);
    });
  });

  group('插件挂载解析', () {
    test('有效挂载点与查询参数', () {
      expect(HtmlMount.parse('/chat/body/end')?.surface, '/chat/body/end');
      final m = HtmlMount.parse(
        '/messages/end?role=character&position=last',
      );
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
          {'id': 'chat-panel', 'src': 'ui/panel.html', 'mount': '/chat/body/end'},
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
      expect(loaded.first.matchesMessage(role: 'assistant', isLastOfRole: true),
          isFalse);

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
