import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:litetavern/screens/chat_page_route.dart';
import 'package:litetavern/services/advanced_rendering.dart';
import 'package:litetavern/services/bubble_style.dart';
import 'package:litetavern/models/chat_message.dart';
import 'package:litetavern/services/chat_background_cache.dart';
import 'package:litetavern/services/chat_reveal.dart';
import 'package:litetavern/services/chat_visit_cache.dart';
import 'package:litetavern/services/chat_layout.dart';
import 'package:litetavern/services/custom_themes.dart';
import 'package:litetavern/services/html_bubble_renderer.dart';
import 'package:litetavern/services/storage.dart';
import 'package:litetavern/widgets/frosted_chrome.dart';
import 'package:litetavern/widgets/rich_message_text.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
    tmp = Directory.systemTemp.createTempSync('litetavern_v50_display_');
    Storage.initForTest(tmp);
    CustomThemeStore.resetBindingsCacheForTest();
    ChatBackgroundCache.instance.clear();
    ChatVisitCache.instance.clear();
    HtmlBubbleRenderer.clearHeightCache();
  });

  tearDown(() {
    ChatVisitCache.instance.clear();
    HtmlBubbleImageCache.instance.clear();
    CustomThemeStore.resetBindingsCacheForTest();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  const sceneTheme = CustomTheme(
    id: 'builtin_bg_library',
    name: '图书馆',
    customCss: CustomThemeStore.sceneBubbleCss,
    background: 'background.jpg',
    bundledAsset: 'assets/chat_backgrounds/library.jpg',
    builtIn: true,
  );

  group('消息渲染路径', () {
    test('纯文本 + 场景主题走 Flutter，不再创建 WebView', () {
      expect(
        decideMessageRenderPath(
          text: '普通一句话\n第二行',
          advancedRenderingEnabled: true,
          isUser: false,
          streamingLast: false,
          theme: sceneTheme,
        ),
        MessageRenderPath.flutter,
      );
    });

    test('真实 HTML 走图片路径；流式末条仍走 Flutter 富文本', () {
      const html = '<span style="color:red">红色</span>';
      expect(
        decideMessageRenderPath(
          text: html,
          advancedRenderingEnabled: true,
          isUser: false,
          streamingLast: false,
          theme: sceneTheme,
        ),
        MessageRenderPath.renderedHtml,
      );
      expect(
        decideMessageRenderPath(
          text: html,
          advancedRenderingEnabled: true,
          isUser: false,
          streamingLast: true,
          theme: sceneTheme,
        ),
        MessageRenderPath.flutter,
      );
    });

    test('用户 CSS 写了 .lt-message → 图片；只写页面背景 → Flutter', () {
      const custom = CustomTheme(
        id: 'user_custom',
        name: '自定义',
        customCss: '.lt-message { border-radius: 2px; }',
      );
      const pageOnly = CustomTheme(
        id: 'user_page',
        name: '只画背景',
        customCss: 'html.lt-chat-bg { background: #123456; }',
      );
      expect(
        decideMessageRenderPath(
          text: '普通一句话',
          advancedRenderingEnabled: true,
          isUser: true,
          streamingLast: false,
          theme: custom,
        ),
        MessageRenderPath.renderedHtml,
      );
      expect(
        decideMessageRenderPath(
          text: '普通一句话',
          advancedRenderingEnabled: true,
          isUser: true,
          streamingLast: false,
          theme: pageOnly,
        ),
        MessageRenderPath.flutter,
      );
    });

    test('AR 关着时永远走 v0.47 Flutter 气泡', () {
      expect(
        decideMessageRenderPath(
          text: '<p>段落</p>',
          advancedRenderingEnabled: false,
          isUser: false,
          streamingLast: false,
          theme: sceneTheme,
        ),
        MessageRenderPath.flutter,
      );
    });
  });

  group('FlutterBubbleStyle 数值', () {
    const light = ColorScheme.light(
      primary: Color(0xFF9C27B0),
      surface: Color(0xFFFFFFFF),
      onSurface: Color(0xFF1C1B19),
      outline: Color(0xFF888888),
    );
    const dark = ColorScheme.dark(
      primary: Color(0xFF9C27B0),
      surface: Color(0xFF1E1C1A),
      onSurface: Color(0xFFEDEAE4),
      outline: Color(0xFF555555),
    );

    FlutterBubbleStyle resolve(
      CustomTheme? theme, {
      required bool isUser,
      ColorScheme scheme = light,
      Brightness brightness = Brightness.light,
      bool hasBackground = true,
      bool darkBackdrop = true,
      ChatLayout layout = ChatLayout.bubble,
    }) => FlutterBubbleStyle.resolve(
      theme: theme,
      isUser: isUser,
      scheme: scheme,
      brightness: brightness,
      advancedRenderingEnabled: true,
      layout: layout,
      hasBackground: hasBackground,
      fontSize: 15,
      darkBackdrop: darkBackdrop,
    );

    test('场景主题：10×14、用户 primary 42%、助手深色 62% + 白 14% 描边', () {
      final user = resolve(sceneTheme, isUser: true);
      expect(
        user.padding,
        const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      );
      expect(user.background, light.primary.withValues(alpha: 0.42));
      expect(user.border, isNull);
      expect(
        user.borderRadius,
        const BorderRadius.only(
          topLeft: Radius.circular(16),
          topRight: Radius.circular(16),
          bottomLeft: Radius.circular(16),
          bottomRight: Radius.circular(4),
        ),
      );

      final assistant = resolve(sceneTheme, isUser: false);
      expect(assistant.background, const Color(0x9E100E12));
      expect(assistant.border!.top.color, const Color(0x24FFFFFF));
      expect(assistant.border!.top.width, 1);
      expect(
        assistant.borderRadius,
        const BorderRadius.only(
          topLeft: Radius.circular(16),
          topRight: Radius.circular(16),
          bottomLeft: Radius.circular(4),
          bottomRight: Radius.circular(16),
        ),
      );
      // 背景是深色场景图时，浅色主题也用浅色文字。
      expect(assistant.textColor, const Color(0xFFEDEAE4));
    });

    test('清爽气泡：13×18、20 圆角、1.8 行高、40% / 48% wash', () {
      final fresh = CustomThemeStore.builtinById('builtin_fresh')!;
      final user = resolve(fresh, isUser: true);
      expect(
        user.padding,
        const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      );
      expect(user.background, light.primary.withValues(alpha: 0.40));
      expect(user.height, 1.8);
      expect(
        user.borderRadius,
        const BorderRadius.only(
          topLeft: Radius.circular(20),
          topRight: Radius.circular(20),
          bottomLeft: Radius.circular(20),
          bottomRight: Radius.circular(6),
        ),
      );

      final assistant = resolve(fresh, isUser: false);
      expect(assistant.background, light.surface.withValues(alpha: 0.48));
      expect(assistant.border!.top.color, const Color(0x21FFFFFF));
      expect(
        assistant.borderRadius,
        const BorderRadius.only(
          topLeft: Radius.circular(20),
          topRight: Radius.circular(20),
          bottomLeft: Radius.circular(6),
          bottomRight: Radius.circular(20),
        ),
      );
    });

    test('小说：无填充无描边、2×4、1.95 行高、用户 500 / 助手 400', () {
      final novel = CustomThemeStore.builtinById('builtin_novel')!;
      final user = resolve(novel, isUser: true, hasBackground: false);
      expect(user.background, isNull);
      expect(user.border, isNull);
      expect(user.borderRadius, BorderRadius.zero);
      expect(
        user.padding,
        const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      );
      expect(user.height, 1.95);
      expect(user.fontWeight, FontWeight.w500);
      expect(
        user.textColor,
        Color.alphaBlend(
          light.primary.withValues(alpha: 0.42),
          light.onSurface,
        ),
      );
      expect(user.pageWash, FlutterBubbleStyle.novelPageWash);

      final assistant = resolve(novel, isUser: false, hasBackground: false);
      expect(assistant.fontWeight, FontWeight.w400);
      expect(assistant.textColor, light.onSurface);
    });

    test('对话高亮：38% / 12% 强调色，48% 描边，明暗 accent', () {
      final highlight = CustomThemeStore.builtinById('builtin_highlight')!;
      final user = resolve(highlight, isUser: true);
      expect(user.background, const Color(0xFF7B2FA8).withValues(alpha: 0.38));
      expect(user.accentColor, const Color(0xFF7B2FA8));
      expect(
        user.padding,
        const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      );

      final assistant = resolve(highlight, isUser: false);
      expect(
        assistant.background,
        const Color(0xFF7B2FA8).withValues(alpha: 0.12),
      );
      expect(
        assistant.border!.top.color,
        const Color(0xFF7B2FA8).withValues(alpha: 0.48),
      );

      final darkAssistant = resolve(
        highlight,
        isUser: false,
        scheme: dark,
        brightness: Brightness.dark,
      );
      expect(darkAssistant.accentColor, const Color(0xFFD7A6FF));
      expect(
        darkAssistant.background,
        const Color(0xFFD7A6FF).withValues(alpha: 0.12),
      );
    });

    test('无主题：v0.47 原生 user primary 10% / assistant surface + outline', () {
      final user = resolve(null, isUser: true);
      expect(user.background, light.primary.withValues(alpha: 0.10));
      expect(user.border, isNull);
      expect(
        user.padding,
        const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      );
      expect(
        user.borderRadius,
        const BorderRadius.only(
          topLeft: Radius.circular(16),
          topRight: Radius.circular(16),
          bottomLeft: Radius.circular(16),
          bottomRight: Radius.circular(4),
        ),
      );

      final assistant = resolve(null, isUser: false);
      expect(assistant.background, light.surface);
      expect(assistant.border!.top.color, light.outline);
      expect(
        assistant.borderRadius,
        const BorderRadius.only(
          topLeft: Radius.circular(16),
          topRight: Radius.circular(16),
          bottomLeft: Radius.circular(4),
          bottomRight: Radius.circular(16),
        ),
      );
    });
  });

  group('HTML 图片缓存', () {
    String key({double width = 220, String css = '.a'}) =>
        HtmlBubbleRenderer.imageCacheKey(
          stableMessageId: 'ts|assistant|0|abc',
          width: width,
          fontSize: 15,
          css: css,
          richTextCss: '',
          role: 'assistant',
          brightness: Brightness.dark,
          hasBackground: true,
        );

    test('宽度 / 主题 CSS 变化会换 key', () {
      expect(key(width: 220), isNot(key(width: 240)));
      expect(key(css: '.a'), isNot(key(css: '.b')));
      expect(key(), key());
    });

    test('stableHash 跨调用稳定；同一 CSS 的 key 是摘要，不是 Object.hashCode', () {
      final first = HtmlBubbleRenderer.stableHash('.a');
      expect(first, HtmlBubbleRenderer.stableHash('.a'));
      expect(first, isNot(HtmlBubbleRenderer.stableHash('.b')));
      expect(first, matches(RegExp(r'^[0-9a-f]{16}$')));

      final css = String.fromCharCodes('.a'.codeUnits);
      final a = key(css: css);
      final b = key(css: String.fromCharCodes('.a'.codeUnits));
      expect(a, b);
      expect(a, contains(first));
    });

    test('LRU 淘汰最久未用的一张并 dispose，命中会刷新顺序', () async {
      final cache = HtmlBubbleImageCache(maxEntries: 2);
      final first = await _makeImage();
      final second = await _makeImage();
      final third = await _makeImage();
      cache.put('a', first, height: 30);
      cache.put('b', second, height: 40);
      // 命中 a，让 b 成为最久未用。
      expect(cache.get('a'), isNotNull);
      cache.put('c', third, height: 50);
      expect(cache.contains('a'), isTrue);
      expect(cache.contains('b'), isFalse);
      expect(cache.contains('c'), isTrue);
      expect(cache.disposedCountForTest, 1);
      expect(cache.length, 2);
      cache.clear();
      expect(cache.length, 0);
      expect(cache.disposedCountForTest, 3);
    });

    test('实测高度缓存跨渲染器保留', () {
      HtmlBubbleRenderer.rememberHeightForTest('h1', 88);
      expect(HtmlBubbleRenderer.cachedHeight('h1'), 88);
      // 新实例 / 重进聊天仍读同一个静态缓存。
      final renderer = HtmlBubbleRenderer(
        cache: HtmlBubbleImageCache(maxEntries: 4),
      );
      expect(HtmlBubbleRenderer.cachedHeight('h1'), 88);
      renderer.dispose();
      HtmlBubbleRenderer.clearHeightCache();
      expect(HtmlBubbleRenderer.cachedHeight('h1'), isNull);
    });

    test('isSettled：排队中为 false，出图后为 true', () async {
      final renderer = HtmlBubbleRenderer(
        cache: HtmlBubbleImageCache(maxEntries: 4),
      );
      expect(renderer.isSettled('pending'), isFalse);
      renderer.cache.put('pending', await _makeImage(), height: 30);
      expect(renderer.isSettled('pending'), isTrue);
      renderer.dispose();
    });

    test('listenKey：同一个 key 复用同一个 Listenable', () {
      final renderer = HtmlBubbleRenderer(
        cache: HtmlBubbleImageCache(maxEntries: 4),
      );
      expect(renderer.listenKey('a'), same(renderer.listenKey('a')));
      expect(renderer.listenKey('a'), isNot(same(renderer.listenKey('b'))));
      renderer.dispose();
    });

    test('per-key：A 落定时只通知 A，B 的 listenable 不重建', () async {
      final renderer = HtmlBubbleRenderer(
        cache: HtmlBubbleImageCache(maxEntries: 4),
      );
      var a = 0;
      var b = 0;
      renderer.listenKey('a').addListener(() => a++);
      renderer.listenKey('b').addListener(() => b++);

      renderer.settleCaptureForTest('a', await _makeImage(), height: 30);

      expect(a, 1);
      expect(b, 0);
      expect(renderer.isSettled('a'), isTrue);
      expect(renderer.isSettled('b'), isFalse);
      renderer.dispose();
    });

    test('磁盘：write-through，新实例 hydrate 恢复图片和高度；内存淘汰不删盘', () async {
      final dir = Directory('${tmp.path}/html_disk_roundtrip')
        ..createSync(recursive: true);
      final writer = HtmlBubbleImageCache(maxEntries: 1);
      await writer.attachDisk(dir);
      writer.put(
        'disk-a',
        await _makeImage(width: 8, height: 8),
        height: 42,
        convId: 'chat-disk',
      );
      await writer.flushDisk();
      expect(writer.hasDisk('disk-a'), isTrue);

      // 内存上限 1：塞入第二张会淘汰 disk-a，但磁盘副本必须还在。
      writer.put('disk-b', await _makeImage(), height: 10);
      expect(writer.contains('disk-a'), isFalse);
      expect(writer.hasDisk('disk-a'), isTrue);
      writer.detachDisk();
      writer.clear();

      final reader = HtmlBubbleImageCache(maxEntries: 2);
      await reader.attachDisk(dir);
      expect(reader.hasDisk('disk-a'), isTrue);
      expect(await reader.hydrate('disk-a'), isTrue);
      expect(reader.contains('disk-a'), isTrue);
      expect(reader.get('disk-a')!.height, 42);
      expect(reader.get('disk-a')!.image.width, 8);
      expect(HtmlBubbleRenderer.cachedHeight('disk-a'), 42);
      reader.clear();
      reader.detachDisk();
    });

    test('磁盘：损坏文件当 miss，不抛异常并删掉坏条目', () async {
      final dir = Directory('${tmp.path}/html_disk_corrupt')
        ..createSync(recursive: true);
      final writer = HtmlBubbleImageCache();
      await writer.attachDisk(dir);
      writer.put('corrupt', await _makeImage(), height: 20);
      await writer.flushDisk();
      final file = File(
        '${dir.path}/${HtmlBubbleRenderer.stableHash('corrupt')}.png',
      );
      expect(file.existsSync(), isTrue);
      file.writeAsBytesSync(<int>[1, 2, 3]);

      final reader = HtmlBubbleImageCache();
      await reader.attachDisk(dir);
      expect(reader.hasDisk('corrupt'), isTrue);
      expect(await reader.hydrate('corrupt'), isFalse);
      expect(reader.contains('corrupt'), isFalse);
      expect(reader.hasDisk('corrupt'), isFalse);
      expect(file.existsSync(), isFalse);
      reader.detachDisk();
      writer.detachDisk();
    });

    test(
      '磁盘命中：enqueue 不排 WebView，hydrate 后 isSettled 且 listenKey 通知',
      () async {
        final dir = Directory('${tmp.path}/html_disk_enqueue')
          ..createSync(recursive: true);
        final cache = HtmlBubbleImageCache(maxEntries: 2);
        await cache.attachDisk(dir);
        cache.put(
          'disk-only',
          await _makeImage(),
          height: 77,
          convId: 'chat-warm',
        );
        await cache.flushDisk();
        cache.clear(); // 内存空，磁盘命中仍在
        expect(cache.contains('disk-only'), isFalse);
        expect(cache.hasDisk('disk-only'), isTrue);

        final renderer = HtmlBubbleRenderer(cache: cache);
        var notified = 0;
        renderer.listenKey('disk-only').addListener(() => notified++);
        renderer.enqueue(
          const HtmlBubbleRequest(
            key: 'disk-only',
            document: '<html><body>cached</body></html>',
            width: 200,
            estimatedHeight: 30,
          ),
        );
        expect(renderer.queuedRequestCountForTest, 0);
        expect(renderer.isSettled('disk-only'), isFalse);
        await pumpEventQueue(times: 100);
        expect(renderer.isSettled('disk-only'), isTrue);
        expect(notified, 1);
        expect(renderer.queuedRequestCountForTest, 0);
        expect(HtmlBubbleRenderer.cachedHeight('disk-only'), 77);
        renderer.dispose();
        cache.clear();
        cache.detachDisk();
      },
    );

    test('hydrateChat 只恢复该聊天记录的 key', () async {
      final dir = Directory('${tmp.path}/html_disk_chat')
        ..createSync(recursive: true);
      final writer = HtmlBubbleImageCache(maxEntries: 8);
      await writer.attachDisk(dir);
      writer.put('chat-a-1', await _makeImage(), height: 11, convId: 'chat-a');
      writer.put('chat-a-2', await _makeImage(), height: 12, convId: 'chat-a');
      writer.put('chat-b-1', await _makeImage(), height: 13, convId: 'chat-b');
      await writer.flushDisk();
      writer.detachDisk();
      writer.clear();

      final reader = HtmlBubbleImageCache(maxEntries: 8);
      await reader.attachDisk(dir);
      await reader.hydrateChat('chat-a');
      expect(reader.contains('chat-a-1'), isTrue);
      expect(reader.contains('chat-a-2'), isTrue);
      expect(reader.contains('chat-b-1'), isFalse);
      reader.clear();
      reader.detachDisk();
    });
  });

  group('聊天背景首帧', () {
    test('没有缓存时首帧选默认图书馆 AssetImage，而不是无背景', () {
      final cache = ChatBackgroundCache.instance;
      final initial = cache.initialFor('chat-a');
      expect(initial.active, isTrue);
      expect(initial.provider, isA<AssetImage>());
      expect(
        (initial.provider! as AssetImage).assetName,
        ChatBackgroundCache.defaultBundledAsset,
      );
      final plan = cache.planForBuild(
        advancedRenderingEnabled: true,
        resolved: false,
        resolvedBackground: null,
        initial: initial,
      );
      expect(plan, isNotNull);
      expect(plan!.provider, isNotNull);
    });

    test('内置场景用 AssetImage(bundledAsset)，重进聊天复用上次背景', () {
      final cache = ChatBackgroundCache.instance;
      final classroom = CustomThemeStore.builtinById('builtin_bg_classroom')!;
      final resolved = cache.resolveForChat(
        convId: 'chat-b',
        theme: classroom,
        advancedRenderingEnabled: true,
        assets: const <String, String>{},
      );
      expect(resolved, isNotNull);
      expect(resolved!.provider, isA<AssetImage>());
      expect(
        (resolved.provider! as AssetImage).assetName,
        'assets/chat_backgrounds/classroom.jpg',
      );
      final initial = cache.initialFor('chat-b');
      expect(initial.provider, resolved.provider);
      expect(initial.bundledAsset, 'assets/chat_backgrounds/classroom.jpg');
    });

    test('用户主题背景仍可用 data URI 生成 MemoryImage', () {
      final cache = ChatBackgroundCache.instance;
      final theme = const CustomTheme(
        id: 'user_theme',
        name: '用户主题',
        background: 'background.png',
      );
      final resolved = cache.resolveForChat(
        convId: 'chat-c',
        theme: theme,
        advancedRenderingEnabled: true,
        assets: const <String, String>{
          'background.png': 'data:image/png;base64,AQID',
        },
      );
      expect(resolved, isNotNull);
      expect(resolved!.provider, isA<MemoryImage>());
      expect((resolved.provider! as MemoryImage).bytes, <int>[1, 2, 3]);
    });

    test('显式不用主题：加载完成后没有背景层，下次进入也不再先铺图书馆', () {
      final cache = ChatBackgroundCache.instance;
      final resolved = cache.resolveForChat(
        convId: 'chat-none',
        theme: null,
        advancedRenderingEnabled: true,
        assets: const <String, String>{},
      );
      expect(resolved, isNull);
      final initial = cache.initialFor('chat-none');
      expect(initial.active, isFalse);
      expect(initial.provider, isNull);
      expect(
        cache.planForBuild(
          advancedRenderingEnabled: true,
          resolved: false,
          resolvedBackground: null,
          initial: initial,
        ),
        isNull,
      );
    });

    test('AR 关着不画聊天场景', () {
      final cache = ChatBackgroundCache.instance;
      expect(
        cache.planForBuild(
          advancedRenderingEnabled: false,
          resolved: false,
          resolvedBackground: null,
          initial: cache.defaultBackground,
        ),
        isNull,
      );
      expect(
        cache.resolveForChat(
          convId: 'chat-off',
          theme: CustomThemeStore.builtinById('builtin_bg_library'),
          advancedRenderingEnabled: false,
          assets: const <String, String>{},
        ),
        isNull,
      );
    });
  });

  group('聊天背景首帧跟随当前默认 / 绑定', () {
    String assetOf(ChatBackground background) =>
        (background.provider! as AssetImage).assetName;

    test('hydrate + 无覆盖：默认改咖啡馆后首帧是咖啡馆，不是上次的图书馆', () async {
      final cache = ChatBackgroundCache.instance;
      cache.resolveForChat(
        convId: 'chat-switch',
        theme: CustomThemeStore.builtinById('builtin_bg_library'),
        advancedRenderingEnabled: true,
        assets: const <String, String>{},
      );
      expect(
        assetOf(cache.initialFor('chat-switch')),
        'assets/chat_backgrounds/library.jpg',
      );

      await CustomThemeStore.hydrateBindings();
      AppSettings.defaultBackgroundId = 'builtin_bg_cafe';

      final initial = cache.initialFor('chat-switch');
      expect(initial.active, isTrue);
      expect(assetOf(initial), 'assets/chat_backgrounds/cafe.jpg');
      expect(initial.bundledAsset, 'assets/chat_backgrounds/cafe.jpg');
    });

    test('hydrate + 无覆盖：默认改成用户上传壁纸后首帧不铺上次图书馆', () async {
      final cache = ChatBackgroundCache.instance;
      cache.resolveForChat(
        convId: 'chat-upload-default',
        theme: CustomThemeStore.builtinById('builtin_bg_library'),
        advancedRenderingEnabled: true,
        assets: const <String, String>{},
      );
      await CustomThemeStore.hydrateBindings();
      AppSettings.defaultBackgroundId = 'user_upload_theme';

      final initial = cache.initialFor('chat-upload-default');
      expect(initial.active, isTrue);
      expect(initial.provider, isNull);
      expect(initial.bundledAsset, isNull);
      expect(initial.sourceKey, startsWith('user_upload_theme|'));
      expect(initial.provider, isNot(isA<AssetImage>()));
      final plan = cache.planForBuild(
        advancedRenderingEnabled: true,
        resolved: false,
        resolvedBackground: null,
        initial: initial,
      );
      expect(plan, isNotNull);
      expect(plan!.active, isTrue);
      expect(plan.provider, isNull);
      expect(initial.expectsBitmap, isTrue);
      expect(plan.expectsBitmap, isTrue);
      expect(
        chatRouteNeedsOpaqueBackground(
          convId: 'chat-upload-default',
          advancedRenderingEnabled: true,
        ),
        isTrue,
      );
    });

    test('hydrate + 无覆盖：默认用户上传且记住同一张上传图时复用', () async {
      final cache = ChatBackgroundCache.instance;
      const uploadTheme = CustomTheme(
        id: 'user_upload_theme',
        name: '上传壁纸',
        background: 'background.png',
      );
      final resolved = cache.resolveForChat(
        convId: 'chat-upload-default',
        theme: uploadTheme,
        advancedRenderingEnabled: true,
        assets: const <String, String>{
          'background.png': 'data:image/png;base64,AQID',
        },
      );
      expect(resolved, isNotNull);
      expect(resolved!.provider, isA<MemoryImage>());
      await CustomThemeStore.hydrateBindings();
      AppSettings.defaultBackgroundId = 'user_upload_theme';

      final initial = cache.initialFor('chat-upload-default');
      expect(initial.active, isTrue);
      expect(initial, same(resolved));
      expect(initial.sourceKey, startsWith('user_upload_theme|'));
      expect(
        cache.planForBuild(
          advancedRenderingEnabled: true,
          resolved: false,
          resolvedBackground: null,
          initial: initial,
        ),
        initial,
      );
    });

    test('hydrate + 绑定教室：默认仍是图书馆，首帧立即教室', () async {
      await CustomThemeStore.hydrateBindings();
      await CustomThemeStore.bindChat('chat-bind', 'builtin_bg_classroom');
      final initial = ChatBackgroundCache.instance.initialFor('chat-bind');
      expect(initial.active, isTrue);
      expect(assetOf(initial), 'assets/chat_backgrounds/classroom.jpg');
    });

    test('hydrate + 显式不用主题：即使记住过上次场景，首帧也不再铺图', () async {
      final cache = ChatBackgroundCache.instance;
      cache.resolveForChat(
        convId: 'chat-none-hydrated',
        theme: CustomThemeStore.builtinById('builtin_bg_library'),
        advancedRenderingEnabled: true,
        assets: const <String, String>{},
      );
      expect(cache.initialFor('chat-none-hydrated').active, isTrue);

      await CustomThemeStore.hydrateBindings();
      await CustomThemeStore.bindChat(
        'chat-none-hydrated',
        CustomThemeStore.noThemeId,
      );

      final initial = cache.initialFor('chat-none-hydrated');
      expect(initial.active, isFalse);
      expect(initial.provider, isNull);
      expect(
        cache.planForBuild(
          advancedRenderingEnabled: true,
          resolved: false,
          resolvedBackground: null,
          initial: initial,
        ),
        isNull,
      );
    });

    test('空 convId 不能记住 none；默认咖啡馆时首帧就是咖啡馆', () async {
      final cache = ChatBackgroundCache.instance;
      expect(
        cache.resolveForChat(
          convId: '',
          theme: null,
          advancedRenderingEnabled: true,
          assets: const <String, String>{},
        ),
        isNull,
      );
      AppSettings.defaultBackgroundId = 'builtin_bg_cafe';
      final initial = cache.initialFor('');
      expect(initial.active, isTrue);
      expect(assetOf(initial), 'assets/chat_backgrounds/cafe.jpg');
    });

    test('未 hydrate：仍复用上次记住的场景（v50 兼容路径）', () async {
      final cache = ChatBackgroundCache.instance;
      cache.resolveForChat(
        convId: 'chat-unhydrated',
        theme: CustomThemeStore.builtinById('builtin_bg_classroom'),
        advancedRenderingEnabled: true,
        assets: const <String, String>{},
      );
      expect(
        assetOf(cache.initialFor('chat-unhydrated')),
        'assets/chat_backgrounds/classroom.jpg',
      );
    });
  });

  group('聊天背景兜底与路由', () {
    test('场景兜底色为不透明深色，不是浅色 scaffold 奶油色', () {
      const fallback = ChatBackground.sceneFallbackColor;
      expect(fallback.a, 1.0);
      expect(fallback.computeLuminance(), lessThan(0.12));
      expect(fallback, isNot(const Color(0xFFFAF9F6)));
      expect(fallback, isNot(ThemeData.light().scaffoldBackgroundColor));
    });

    test('AR 开 + 首帧有背景：聊天路由 opaque 且 300ms 不透明滑入', () {
      final route = buildChatRoute<void>(
        builder: (_) => const SizedBox.shrink(),
        convId: 'chat-route',
        advancedRenderingEnabled: true,
      );
      expect(route, isA<PageRouteBuilder<void>>());
      expect(kChatOpaqueSlideDuration, const Duration(milliseconds: 300));
      final pageRoute = route as PageRoute<void>;
      expect(pageRoute.opaque, isTrue);
      expect(pageRoute.transitionDuration, kChatOpaqueSlideDuration);
      expect(pageRoute.transitionDuration, isNot(Duration.zero));
      expect(pageRoute.reverseTransitionDuration, kChatOpaqueSlideDuration);
      expect(pageRoute.reverseTransitionDuration, isNot(Duration.zero));

      final source = File('lib/screens/chat_page_route.dart')
          .readAsStringSync();
      expect(source, contains('SlideTransition'));
      expect(source, contains('Curves.fastOutSlowIn'));
      expect(source, isNot(contains('FadeTransition')));
      expect(source, isNot(contains('AnimatedOpacity')));
      expect(source, isNot(contains('Opacity(')));
      expect(source, isNot(contains('Tween<double>')));
    });

    test('AR 关 / 记住无背景：回退 MaterialPageRoute', () {
      final off = buildChatRoute<void>(
        builder: (_) => const SizedBox.shrink(),
        convId: 'chat-route',
        advancedRenderingEnabled: false,
      );
      expect(off, isA<MaterialPageRoute<void>>());
      expect((off as PageRoute<void>).opaque, isTrue);

      ChatBackgroundCache.instance.resolveForChat(
        convId: 'chat-none-route',
        theme: null,
        advancedRenderingEnabled: true,
        assets: const <String, String>{},
      );
      final noBackground = buildChatRoute<void>(
        builder: (_) => const SizedBox.shrink(),
        convId: 'chat-none-route',
        advancedRenderingEnabled: true,
      );
      expect(noBackground, isA<MaterialPageRoute<void>>());
    });

    test('convId 规则与 ChatScreenState 一致', () {
      expect(chatConvIdFor(charId: 'card-1'), 'card-1');
      expect(chatConvIdFor(groupId: 'g1'), Storage.groupConvId('g1'));
      expect(chatConvIdFor(charId: 'card-1', convId: 'explicit'), 'explicit');
    });
  });

  group('磨砂 chrome 材质', () {
    test('sigma 固定；场景玻璃是深色半透明，不是实心白/黑卡片', () {
      expect(FrostedChromeMaterial.blurSigma, 32);
      expect(FrostedChromeMaterial.backdropTileMode, ui.TileMode.clamp);
      expect(FrostedChromeMaterial.sceneFill.a, greaterThanOrEqualTo(0.45));
      expect(FrostedChromeMaterial.sceneFill.a, lessThan(0.72));
      expect(FrostedChromeMaterial.sceneFill.computeLuminance(), lessThan(0.2));
      expect(FrostedChromeMaterial.lightFill.a, lessThan(0.8));
      expect(FrostedChromeMaterial.darkFill.a, lessThan(0.8));
      expect(FrostedChromeMaterial.lightFill.a, greaterThanOrEqualTo(0.55));
      expect(FrostedChromeMaterial.darkFill.a, greaterThanOrEqualTo(0.5));
      expect(
        FrostedChromeMaterial.lightHairline,
        const Color.fromRGBO(0, 0, 0, 0.14),
      );
      expect(
        FrostedChromeMaterial.darkHairline,
        const Color.fromRGBO(255, 255, 255, 0.18),
      );
    });

    test('有场景照片时浅色主题也走 sceneFill，描边用浅发丝', () {
      expect(
        FrostedChromeMaterial.fill(dark: false, scene: true),
        FrostedChromeMaterial.sceneFill,
      );
      expect(
        FrostedChromeMaterial.fill(dark: true, scene: true),
        FrostedChromeMaterial.sceneFill,
      );
      expect(
        FrostedChromeMaterial.fill(dark: false),
        FrostedChromeMaterial.lightFill,
      );
      expect(
        FrostedChromeMaterial.fill(dark: true),
        FrostedChromeMaterial.darkFill,
      );
      expect(
        FrostedChromeMaterial.hairline(dark: false, scene: true),
        FrostedChromeMaterial.darkHairline,
      );
      expect(
        FrostedChromeMaterial.hairline(dark: false),
        FrostedChromeMaterial.lightHairline,
      );
      final deco = FrostedChromeMaterial.decoration(
        dark: false,
        scene: true,
        borderRadius: BorderRadius.circular(22),
      );
      expect(deco.color, FrostedChromeMaterial.sceneFill);
      expect(deco.border, isNotNull);
    });

    testWidgets('胶囊只画填充 / 描边，自己不再跑 BackdropFilter', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: FrostedChrome(
                borderRadius: BorderRadius.circular(22),
                dark: false,
                child: const SizedBox(width: 80, height: 40),
              ),
            ),
          ),
        ),
      );

      final chrome = find.byType(FrostedChrome);
      expect(chrome, findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(
        find.descendant(of: chrome, matching: find.byType(ClipRRect)),
        findsOneWidget,
      );

      final decorated = tester.widget<DecoratedBox>(
        find.descendant(of: chrome, matching: find.byType(DecoratedBox)),
      );
      final decoration = decorated.decoration as BoxDecoration;
      expect(decoration.color, FrostedChromeMaterial.lightFill);
      expect(decoration.border, isNotNull);
      expect(decoration.borderRadius, BorderRadius.circular(22));
    });

    testWidgets('没有预模糊壁纸时磨砂带回落实时 BackdropFilter，并用 dstIn 渐隐外缘', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: [
              FrostedChromeBand(
                top: 0,
                height: 120,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.2),
                    Colors.transparent,
                  ],
                ),
              ),
            ],
          ),
        ),
      );

      expect(find.byType(FrostedChromeBand), findsOneWidget);
      expect(find.byType(BackdropFilter), findsOneWidget);
      final band = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
      expect(band.filter, same(FrostedChromeMaterial.backdropFilter));

      // 遮罩必须罩住「模糊 + tint」整块输出，而不是只给某段文字做渐隐。
      expect(find.byType(ShaderMask), findsOneWidget);
      final mask = tester.widget<ShaderMask>(find.byType(ShaderMask));
      expect(mask.blendMode, BlendMode.dstIn);
      expect(
        find.descendant(
          of: find.byType(ShaderMask),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );
    });

    testWidgets('有预模糊壁纸时磨砂带直接裁窗口，不再建 BackdropFilter', (tester) async {
      final scene = await _makeImage();
      addTearDown(scene.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: [
              FrostedChromeBand(
                top: 0,
                height: 120,
                frostedScene: scene,
                screenSize: const Size(400, 800),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.2),
                    Colors.transparent,
                  ],
                ),
              ),
            ],
          ),
        ),
      );

      expect(find.byType(FrostedChromeBand), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ShaderMask), findsOneWidget);
      final mask = tester.widget<ShaderMask>(find.byType(ShaderMask));
      expect(mask.blendMode, BlendMode.dstIn);
      expect(find.byType(RawImage), findsOneWidget);
      final raw = tester.widget<RawImage>(find.byType(RawImage));
      expect(raw.image, same(scene));
      expect(raw.fit, BoxFit.cover);
      expect(raw.alignment, Alignment.center);
      expect(FrostedChromeBand.fadeLength, 96);
    });

    testWidgets('用户上传的 sourceKey 预模糊副本同样让磨砂带免建 BackdropFilter', (tester) async {
      final cache = ChatBackgroundCache.instance;
      cache.clear();
      const sourceKey = 'user_theme||background.png';
      final blurred = await _makeImage();
      cache.pinBlurredForTest(sourceKey, blurred);
      final background = ChatBackground(
        provider: MemoryImage(Uint8List.fromList(<int>[1, 2, 3])),
        sourceKey: sourceKey,
      );
      final scene = cache.blurredImageForBackground(background);
      expect(scene, same(blurred));

      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: [
              FrostedChromeBand(
                top: 0,
                height: 120,
                frostedScene: scene,
                screenSize: const Size(400, 800),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.2),
                    Colors.transparent,
                  ],
                ),
              ),
            ],
          ),
        ),
      );

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(RawImage), findsOneWidget);
      expect(
        tester.widget<RawImage>(find.byType(RawImage)).image,
        same(blurred),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      cache.clear();
    });

    test('霜面带 fadeLength 拉到 96dp，顶 / 底方向 alpha 正确', () {
      expect(FrostedChromeBand.fadeLength, 96);
      expect(FrostedChromeBand.fadeLength, greaterThan(24));
      expect(FrostedChromeBand.fadeLength, greaterThan(28));

      // 顶带：0 处不透明，实心区结束后到 1 处透明。
      final top = FrostedChromeBand.maskGradient(height: 120, solidAtTop: true);
      expect(top.colors.first, const Color(0xFFFFFFFF));
      expect(top.colors.last, const Color(0x00FFFFFF));
      // solidHeight = 120 - 96 = 24
      expect(top.stops![1], closeTo(24 / 120, 0.0001));

      // 底带：0 处透明，96dp 后进入不透明实心区。
      final bottom = FrostedChromeBand.maskGradient(
        height: 160,
        solidAtTop: false,
      );
      expect(bottom.colors.first, const Color(0x00FFFFFF));
      expect(bottom.colors.last, const Color(0xFFFFFFFF));
      expect(bottom.stops![1], closeTo(96 / 160, 0.0001));
    });

    test('霜面带可传短 fade：底带 48dp 只罩输入保留区 + 短尾巴', () {
      expect(FrostedContentFade.bottomFadeLength, 48);
      final bottom = FrostedChromeBand.maskGradient(
        height: 160,
        solidAtTop: false,
        fade: FrostedContentFade.bottomFadeLength,
      );
      expect(bottom.stops![1], closeTo(48 / 160, 0.0001));
      // 默认（顶带）仍是 96。
      final defaultBottom = FrostedChromeBand.maskGradient(
        height: 160,
        solidAtTop: false,
      );
      expect(defaultBottom.stops![1], closeTo(96 / 160, 0.0001));
    });

    test('聊天页源码：顶带用 band 96、底带用内容 48，不再用 24/28 短尾巴', () {
      final source = File('lib/screens/chat_screen.dart').readAsStringSync();
      expect(source, isNot(contains('_topScrimFade')));
      expect(source, isNot(contains('_bottomScrimFade')));
      expect(source, contains('FrostedChromeBand.fadeLength'));
      expect(source, contains('FrostedContentFade.bottomFadeLength'));
      // 底带必须同时用内容渐隐做高度、渐隐长度和 gradient stop。
      expect(
        source,
        contains('composerReserve + FrostedContentFade.bottomFadeLength'),
      );
      expect(source, contains('fade: FrostedContentFade.bottomFadeLength'));
      expect(source, contains('FrostedContentFade.bottomFadeLength / height'));
      expect(source, contains('solidAtTop: true'));
      expect(source, contains('solidAtTop: false'));
      // AR 关时两条带仍不会入 Stack。
      expect(source, contains('if (frostedChrome) ...['));
    });

    test('三处背景网格共用选中缩略图：3dp primary 环 + primary 对勾', () {
      final source = File('lib/screens/custom_themes_screen.dart')
          .readAsStringSync();
      // 1 处构造 + 3 处网格使用。
      expect(
        RegExp(r'_BackgroundThumb\(').allMatches(source).length,
        greaterThanOrEqualTo(4),
      );
      expect(source, contains('static const double selectedRingWidth = 3;'));
      expect(source, contains('Icons.check'));
      expect(source, contains('color: scheme.primary'));
      expect(source, isNot(contains('width: selected ? 2 : 1')));
    });

    test('三处背景选择首开：聊天默认图书馆，首页默认教室', () async {
      expect(AppSettings.defaultBackgroundId, AppSettings.kDefaultBackgroundId);
      expect(
        AppSettings.homeBackgroundId,
        AppSettings.kDefaultHomeBackgroundId,
      );
      expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');
      final parts = await CustomThemeStore.resolveForChat('fresh-chat');
      expect(parts.backgroundId, 'builtin_bg_library');
    });
  });

  test('列表内容渐隐比旧 scrim 长，AR 关时不产生 ShaderMask', () {
    expect(FrostedContentFade.topFadeLength, greaterThan(24));
    expect(FrostedContentFade.bottomFadeLength, greaterThan(28));
    expect(FrostedContentFade.topFadeLength, 72);
    expect(FrostedContentFade.bottomFadeLength, 48);

    const bounds = Rect.fromLTWH(0, 0, 400, 2000);
    final g = FrostedContentFade.maskGradient(
      bounds: bounds,
      headerBottom: 200,
      composerReserve: 160,
    );
    expect(g.colors.length, 6);
    expect(g.stops, isNotNull);
    // stops 单调
    final stops = g.stops!;
    for (var i = 1; i < stops.length; i++) {
      expect(stops[i], greaterThanOrEqualTo(stops[i - 1]));
    }
    // 顶栏盒子以上透明，输入栏保留区内透明
    expect(stops[1], closeTo(200 / 2000, 0.0001));
    expect(stops[4], closeTo((2000 - 160) / 2000, 0.0001));
    // 底部实心区在保留区上沿再往上 48dp 结束，不再把末条气泡的
    // 文字 / token 行淡掉。
    expect(stops[3], closeTo((2000 - 160 - 48) / 2000, 0.0001));

    // wrap 关闭时不建 ShaderMask
    const child = SizedBox();
    final off = FrostedContentFade.wrap(
      enabled: false,
      headerBottom: 200,
      composerReserve: 160,
      child: child,
    );
    expect(off, same(child));
    expect(off, isNot(isA<ShaderMask>()));
    final on = FrostedContentFade.wrap(
      enabled: true,
      headerBottom: 200,
      composerReserve: 160,
      child: child,
    );
    expect(on, isA<ShaderMask>());
    expect((on as ShaderMask).blendMode, BlendMode.dstIn);
  });

  test('聊天页源码：底部留白 ≥ 内容渐隐 + 8，HTML inset 跟随同一 gap', () {
    final source = File('lib/screens/chat_screen.dart').readAsStringSync();
    final gapMatch = RegExp(r'_listBottomGapAboveComposer\s*=\s*([0-9.]+)')
        .firstMatch(source);
    expect(gapMatch, isNotNull);
    final listGap = double.parse(gapMatch!.group(1)!);
    expect(listGap, 60);
    expect(
      listGap,
      greaterThanOrEqualTo(FrostedContentFade.bottomFadeLength + 8),
    );
    // 不是 96-class 的空井。
    expect(listGap, lessThan(96));

    // AR 关仍走 v0.47 的 +12，AR 开才用上面的 gap。
    expect(
      source,
      contains(
        'final listGap = frostedChrome ? _listBottomGapAboveComposer : 12.0;',
      ),
    );
    expect(
      source,
      contains(
        'final listBottomPadding = composerReserve + keyboardInset + listGap;',
      ),
    );
    expect(
      source,
      contains(
        'final htmlBottomInset = composerReserve + keyboardInset + listGap;',
      ),
    );

    // 底 scrim 的高度 / mask 都跟内容渐隐的 48 走。
    expect(
      source,
      contains('composerReserve + FrostedContentFade.bottomFadeLength'),
    );
    expect(source, contains('fade: FrostedContentFade.bottomFadeLength'));
    expect(source, contains('FrostedContentFade.bottomFadeLength / height'));
  });

  test('聊天页源码：AR 开才套 ShaderMask，不在照片上铺深色矩形', () {
    final source = File('lib/screens/chat_screen.dart').readAsStringSync();
    expect(source, contains('FrostedContentFade.wrap('));
    expect(source, contains('enabled: frostedChrome'));
    expect(source, isNot(contains('alpha: 0.42')));
    expect(source, isNot(contains('alpha: 0.50')));
  });

  group('HTML 文本辅助', () {
    test('plainTextFromHtml 去标签并解码实体', () {
      expect(
        AdvancedRendering.plainTextFromHtml(
          '<style>.x{}</style><p>你好 &amp; <b>旅人</b></p>',
        ),
        '你好 & 旅人',
      );
    });

    test('singleHttpLink 只在恰好一个链接时返回', () {
      expect(
        AdvancedRendering.singleHttpLink('看这里 https://example.com/a。'),
        'https://example.com/a',
      );
      expect(
        AdvancedRendering.singleHttpLink(
          'a https://example.com b https://example.org',
        ),
        isNull,
      );
      expect(AdvancedRendering.singleHttpLink('没有链接'), isNull);
    });
  });

  group('聊天首帧消息快照', () {
    ChatMessage message(String text) =>
        ChatMessage(role: 'assistant', content: text, timestamp: text.hashCode);

    test('remember / read 返回副本，空缓存返回 null', () {
      final cache = ChatVisitCache.instance;
      expect(cache.read('chat-a'), isNull);

      cache.remember('chat-a', [message('第一帧')]);
      final first = cache.read('chat-a');
      expect(first, isNotNull);
      expect(first!.single.content, '第一帧');

      // 读出来的是副本：调用方修改不会污染缓存。
      first.add(message('本地追加'));
      expect(cache.read('chat-a')!.length, 1);
    });

    test('最多 48 段，超过后淘汰最早记住的聊天', () {
      final cache = ChatVisitCache.instance;
      for (var i = 0; i <= ChatVisitCache.maxChats; i++) {
        cache.remember('chat-$i', [message('消息 $i')]);
      }
      expect(cache.length, ChatVisitCache.maxChats);
      expect(cache.read('chat-0'), isNull);
      expect(cache.read('chat-1'), isNotNull);
      expect(cache.read('chat-${ChatVisitCache.maxChats}'), isNotNull);
    });

    test('remember 空列表会清掉旧快照，不会在清空对话后闪旧消息', () {
      final cache = ChatVisitCache.instance;
      cache.remember('chat-b', [message('旧消息')]);
      expect(cache.read('chat-b'), isNotNull);

      cache.remember('chat-b', const <ChatMessage>[]);
      expect(cache.read('chat-b'), isNull);
      expect(cache.length, 0);
    });

    test('clear 清空所有快照，测试之间互不影响', () {
      final cache = ChatVisitCache.instance;
      cache.remember('chat-c', [message('一')]);
      cache.remember('chat-d', [message('二')]);
      expect(cache.length, 2);

      cache.clear();
      expect(cache.length, 0);
      expect(cache.read('chat-c'), isNull);
      expect(cache.read('chat-d'), isNull);
    });

    test('remember 同时保存消息与布局，readLayout 可读回', () {
      final cache = ChatVisitCache.instance;
      const layout = ChatVisitLayout(maxScrollExtent: 1200, pixels: 1180);
      cache.remember('chat-layout', [message('带布局')], layout: layout);

      expect(cache.read('chat-layout')!.single.content, '带布局');
      expect(cache.readLayout('chat-layout'), layout);
    });

    test('空列表 remember 把消息和布局一起清掉', () {
      final cache = ChatVisitCache.instance;
      cache.remember('chat-empty-layout', [
        message('旧消息'),
      ], layout: const ChatVisitLayout(maxScrollExtent: 900, pixels: 880));
      expect(cache.readLayout('chat-empty-layout'), isNotNull);

      cache.remember('chat-empty-layout', const <ChatMessage>[]);
      expect(cache.read('chat-empty-layout'), isNull);
      expect(cache.readLayout('chat-empty-layout'), isNull);
      expect(cache.length, 0);
    });

    test('LRU 淘汰整条聊天时布局一起丢掉', () {
      final cache = ChatVisitCache.instance;
      for (var i = 0; i <= ChatVisitCache.maxChats; i++) {
        cache.remember(
          'chat-layout-$i',
          [message('消息 $i')],
          layout: ChatVisitLayout(
            maxScrollExtent: 100 + i.toDouble(),
            pixels: 50,
          ),
        );
      }
      expect(cache.length, ChatVisitCache.maxChats);
      expect(cache.readLayout('chat-layout-0'), isNull);
      expect(cache.read('chat-layout-0'), isNull);
      expect(cache.readLayout('chat-layout-1'), isNotNull);
      expect(
        cache.readLayout('chat-layout-${ChatVisitCache.maxChats}'),
        isNotNull,
      );
    });

    test('remember 不带布局时保留上一次的布局', () {
      final cache = ChatVisitCache.instance;
      const layout = ChatVisitLayout(maxScrollExtent: 1000, pixels: 400);
      cache.remember('chat-keep-layout', [message('一')], layout: layout);

      cache.remember('chat-keep-layout', [message('二')]);
      expect(cache.read('chat-keep-layout')!.single.content, '二');
      expect(cache.readLayout('chat-keep-layout'), layout);
    });

    test('rememberLayout 只更新已有消息条目，孤立布局被忽略', () {
      final cache = ChatVisitCache.instance;
      const orphan = ChatVisitLayout(maxScrollExtent: 500, pixels: 20);
      cache.rememberLayout('chat-orphan', orphan);
      expect(cache.readLayout('chat-orphan'), isNull);

      cache.remember('chat-existing', [
        message('有快照'),
      ], layout: const ChatVisitLayout(maxScrollExtent: 100, pixels: 20));
      const updated = ChatVisitLayout(maxScrollExtent: 300, pixels: 250);
      cache.rememberLayout('chat-existing', updated);
      expect(cache.readLayout('chat-existing'), updated);
    });
  });

  group('聊天首帧消息快照落盘', () {
    ChatMessage message(String text, {int timestamp = 1}) =>
        ChatMessage(role: 'assistant', content: text, timestamp: timestamp);

    File cacheFile() =>
        File('${Storage.docsDir.path}/${ChatVisitCache.fileName}');

    test('remember + persistNow + clearMemory + hydrate 恢复消息与布局', () async {
      final cache = ChatVisitCache.instance;
      const layout = ChatVisitLayout(maxScrollExtent: 2400, pixels: 2380);
      cache.remember('disk-a', [
        message('持久化一'),
        message('持久化二'),
      ], layout: layout);

      await cache.persistNow();
      expect(cacheFile().existsSync(), isTrue);

      // 模拟进程被杀：内存清空，磁盘仍在。
      cache.clearMemory();
      expect(cache.length, 0);

      await cache.hydrate();
      final restored = cache.read('disk-a');
      expect(restored, isNotNull);
      expect(restored!.map((m) => m.content).toList(), ['持久化一', '持久化二']);
      expect(cache.readLayout('disk-a'), layout);
    });

    test('空 remember 清掉内存条目，也清掉磁盘里的同一段聊天', () async {
      final cache = ChatVisitCache.instance;
      cache.remember('disk-b', [message('会被清掉')]);
      await cache.persistNow();

      cache.remember('disk-b', const <ChatMessage>[]);
      await cache.persistNow();
      expect(cache.read('disk-b'), isNull);

      cache.clearMemory();
      await cache.hydrate();
      expect(cache.read('disk-b'), isNull);
      expect(cache.length, 0);
    });

    test('落盘后仍最多 48 段，LRU 最早的条目不会被 hydrate 带回来', () async {
      final cache = ChatVisitCache.instance;
      for (var i = 0; i <= ChatVisitCache.maxChats; i++) {
        cache.remember(
          'disk-lru-$i',
          [message('消息 $i')],
          layout: ChatVisitLayout(
            maxScrollExtent: 100 + i.toDouble(),
            pixels: 50,
          ),
        );
      }
      await cache.persistNow();

      cache.clearMemory();
      await cache.hydrate();
      expect(cache.length, ChatVisitCache.maxChats);
      expect(cache.read('disk-lru-0'), isNull);
      expect(cache.read('disk-lru-1'), isNotNull);
      expect(cache.read('disk-lru-${ChatVisitCache.maxChats}'), isNotNull);
    });

    test('每段只落盘最后 200 条消息', () async {
      final cache = ChatVisitCache.instance;
      final messages = [
        for (var i = 0; i < 250; i++) message('第 $i 条', timestamp: i),
      ];
      cache.remember('disk-cap', messages);
      await cache.persistNow();

      cache.clearMemory();
      await cache.hydrate();
      final restored = cache.read('disk-cap');
      expect(restored, isNotNull);
      expect(restored!.length, ChatVisitCache.maxMessagesPerChat);
      expect(restored.first.content, '第 50 条');
      expect(restored.last.content, '第 249 条');
    });

    test('hydrate 遇到缺失或损坏文件不抛异常，并保持空缓存', () async {
      final cache = ChatVisitCache.instance;
      final file = cacheFile();
      if (file.existsSync()) file.deleteSync();

      cache.remember('disk-missing-pre', [message('内存残留')]);
      await cache.hydrate();
      expect(cache.length, 0);
      expect(cache.read('disk-missing-pre'), isNull);

      file.writeAsStringSync('{ 这不是合法 JSON');
      cache.remember('disk-corrupt-pre', [message('内存残留')]);
      await cache.hydrate();
      expect(cache.length, 0);
      expect(cache.read('disk-corrupt-pre'), isNull);
    });
  });

  group('场景图提前解码', () {
    test('pin 住的 ui.Image 可被读出，clear 后释放', () async {
      final cache = ChatBackgroundCache.instance;
      cache.clear();
      const asset = ChatBackgroundCache.defaultBundledAsset;
      final image = await _makeImage();
      cache.pinDecodedForTest(asset, image);
      expect(cache.decodedImageFor(asset), same(image));
      expect(
        cache.decodedImageForBackground(cache.defaultBackground),
        same(image),
      );
      // 默认不跑光栅化 blur：flutter_tester 不阻塞在图片滤镜上。
      expect(cache.blurredImageFor(asset), isNull);

      cache.clear();
      expect(cache.decodedImageFor(asset), isNull);
      expect(cache.decodedImageForBackground(cache.defaultBackground), isNull);
    });

    test('预模糊副本按 asset 读出，clear 一并释放', () async {
      final cache = ChatBackgroundCache.instance;
      cache.clear();
      const asset = ChatBackgroundCache.defaultBundledAsset;
      final sharp = await _makeImage();
      final blurred = await _makeImage();
      cache.pinDecodedForTest(asset, sharp);
      cache.pinBlurredForTest(asset, blurred);

      expect(cache.blurredImageFor(asset), same(blurred));
      expect(
        cache.blurredImageForBackground(cache.defaultBackground),
        same(blurred),
      );
      expect(cache.blurredImageFor('assets/other.jpg'), isNull);

      cache.clear();
      expect(cache.blurredImageFor(asset), isNull);
      expect(cache.blurredImageForBackground(cache.defaultBackground), isNull);
    });

    test('预模糊 σ 与磨砂带一致，半分辨率不改变视觉半径', () {
      expect(ChatBackgroundCache.blurredSigma, 32);
      expect(ChatBackgroundCache.blurredSigma, FrostedChromeMaterial.blurSigma);
      expect(ChatBackgroundCache.blurredDownsample, 0.5);
    });

    test('scaledSize 网格：长边封顶、不放大、保持比例', () {
      const cap = ChatBackgroundCache.maxLongEdge;
      expect(cap, 1280);
      final cases = <(int, int, double, double)>[
        (100, 100, 100, 100),
        (720, 1280, 720, 1280),
        (1280, 720, 1280, 720),
        (1280, 1280, 1280, 1280),
        (1280, 3000, 546, 1280),
        (1281, 720, 1280, 719),
        (1920, 1080, 1280, 720),
        (1080, 1920, 720, 1280),
        (4000, 3000, 1280, 960),
        (3000, 4000, 960, 1280),
        (4000, 4000, 1280, 1280),
        (1, 5000, 1, 1280),
      ];
      for (final (width, height, expectedWidth, expectedHeight) in cases) {
        final size = ChatBackgroundCache.scaledSize(width, height);
        expect(
          size,
          Size(expectedWidth, expectedHeight),
          reason: '$width×$height',
        );
      }
      expect(
        ChatBackgroundCache.scaledSize(400, 200, maxLongEdge: 100),
        const Size(100, 50),
      );
      expect(
        ChatBackgroundCache.scaledSize(200, 400, maxLongEdge: 100),
        const Size(50, 100),
      );
      expect(ChatBackgroundCache.scaledSize(0, 100), Size.zero);
      expect(ChatBackgroundCache.scaledSize(100, -1), Size.zero);

      for (final width in <int>[1, 2, 17, 720, 1279, 1280, 1281, 3000, 4000]) {
        for (final height in <int>[
          1,
          2,
          17,
          720,
          1279,
          1280,
          1281,
          3000,
          4000,
        ]) {
          final size = ChatBackgroundCache.scaledSize(width, height);
          final longIn = width > height ? width : height;
          final shortIn = width > height ? height : width;
          final reason = '$width×$height -> $size';
          expect(size.width, greaterThanOrEqualTo(1), reason: reason);
          expect(size.height, greaterThanOrEqualTo(1), reason: reason);
          expect(size.longestSide, lessThanOrEqualTo(cap), reason: reason);
          if (longIn <= cap) {
            expect(
              size,
              Size(width.toDouble(), height.toDouble()),
              reason: reason,
            );
          } else {
            expect(size.longestSide, cap, reason: reason);
          }
          // 短边就是等比缩放后四舍五入的结果（至少 1），不会额外变形。
          final expectedShort = longIn <= cap
              ? shortIn
              : (shortIn * cap / longIn).round().clamp(1, cap);
          expect(size.shortestSide, expectedShort.toDouble(), reason: reason);
        }
      }
    });

    test('用户上传按 sourceKey 读出原图 / 预模糊副本', () async {
      final cache = ChatBackgroundCache.instance;
      cache.clear();
      const sourceKey = 'user_theme||background.png';
      final sharp = await _makeImage();
      final blurred = await _makeImage();
      cache.pinDecodedForTest(sourceKey, sharp);
      cache.pinBlurredForTest(sourceKey, blurred);
      final background = ChatBackground(
        provider: MemoryImage(Uint8List.fromList(<int>[1, 2, 3])),
        sourceKey: sourceKey,
      );

      expect(background.bundledAsset, isNull);
      expect(cache.decodedImageForBackground(background), same(sharp));
      expect(cache.blurredImageForBackground(background), same(blurred));

      // 纯 CSS（有 active 但没有图片 provider / key）仍然没有像素可裁。
      const cssOnly = ChatBackground(provider: null);
      expect(cache.decodedImageForBackground(cssOnly), isNull);
      expect(cache.blurredImageForBackground(cssOnly), isNull);
      // resolveForChat 即使给 CSS-only 主题生成了 sourceKey，只要没有
      // 图片 provider 也不能误用缓存里的同名 key。
      const cssOnlyWithKey = ChatBackground(
        provider: null,
        sourceKey: 'css_theme||background.css',
      );
      expect(cache.decodedImageForBackground(cssOnlyWithKey), isNull);
      expect(cache.blurredImageForBackground(cssOnlyWithKey), isNull);
      // 显式无背景同样不走缓存。
      expect(
        cache.decodedImageForBackground(
          ChatBackground(provider: MemoryImage(Uint8List(0)), active: false),
        ),
        isNull,
      );

      cache.clear();
      expect(cache.decodedImageForBackground(background), isNull);
      expect(cache.blurredImageForBackground(background), isNull);
    });

    test('用户图 LRU 只淘汰最早用户 key，内置资源不受影响', () async {
      final cache = ChatBackgroundCache.instance;
      cache.clear();
      const bundled = ChatBackgroundCache.defaultBundledAsset;
      final bundledImage = await _makeImage();
      cache.pinDecodedForTest(bundled, bundledImage);

      final firstSharp = await _makeImage();
      final firstBlurred = await _makeImage();
      cache.pinDecodedForTest('user_0||bg.png', firstSharp);
      cache.pinBlurredForTest('user_0||bg.png', firstBlurred);
      for (var i = 1; i <= ChatBackgroundCache.maxUserPinnedKeys; i++) {
        cache.pinDecodedForTest('user_$i||bg.png', await _makeImage());
        cache.pinBlurredForTest('user_$i||bg.png', await _makeImage());
      }

      expect(ChatBackgroundCache.maxUserPinnedKeys, 8);
      expect(cache.decodedImageFor('user_0||bg.png'), isNull);
      expect(cache.blurredImageFor('user_0||bg.png'), isNull);
      expect(firstSharp.debugDisposed, isTrue);
      expect(firstBlurred.debugDisposed, isTrue);
      expect(
        cache.decodedImageFor(
          'user_${ChatBackgroundCache.maxUserPinnedKeys}'
          '||bg.png',
        ),
        isNotNull,
      );
      expect(cache.decodedImageFor(bundled), same(bundledImage));

      cache.clear();
      expect(cache.decodedImageFor(bundled), isNull);
    });

    test('assetDecodeEnabled=false 时 decodeBytes 直接返回 null', () async {
      final cache = ChatBackgroundCache.instance;
      cache.clear();
      final previous = ChatBackgroundCache.assetDecodeEnabled;
      ChatBackgroundCache.assetDecodeEnabled = false;
      try {
        final result = await cache
            .decodeBytes(
              'user_off||bg.png',
              Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47]),
            )
            .timeout(const Duration(seconds: 2));
        expect(result, isNull);
        expect(cache.decodedImageFor('user_off||bg.png'), isNull);
      } finally {
        ChatBackgroundCache.assetDecodeEnabled = previous;
      }
    });

    test('decodeBytes 按文件头把长边压到 1280 并 pin 预模糊', () async {
      final cache = ChatBackgroundCache.instance;
      cache.clear();
      final previous = ChatBackgroundCache.assetDecodeEnabled;
      ChatBackgroundCache.assetDecodeEnabled = true;
      try {
        final source = await _makeImage(width: 2000, height: 100);
        final data = await source.toByteData(format: ui.ImageByteFormat.png);
        source.dispose();
        expect(data, isNotNull);
        const key = 'user_cap||wide.png';
        final decoded = await cache
            .decodeBytes(
              key,
              data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            )
            .timeout(const Duration(seconds: 20));
        expect(decoded, isNotNull);
        expect(decoded!.width, 1280);
        expect(decoded.height, 64);
        expect(cache.decodedImageFor(key), same(decoded));
        final blurred = cache.blurredImageFor(key);
        if (blurred != null) {
          expect(blurred.width, 640);
          expect(blurred.height, 32);
        }
      } finally {
        ChatBackgroundCache.assetDecodeEnabled = previous;
        cache.clear();
      }
    });
  });

  group('首页入口带聊天名', () {
    test('HomeScreen 推送 ChatScreen 时传入已知角色名 / 群名', () {
      final source = File('lib/screens/home_screen.dart').readAsStringSync();
      expect(
        source,
        contains('ChatScreen(charId: card.id, chatName: card.name)'),
      );
      expect(
        source,
        contains('ChatScreen.group(groupId: groupId, chatName: name)'),
      );
      expect(source, contains('_openGroupChat(g.id, name: g.name)'));
    });
  });

  group('聊天列表首帧显示判定', () {
    ChatMessage msg(String text, {int ts = 1, String role = 'assistant'}) =>
        ChatMessage(role: role, content: text, timestamp: ts);

    test('空列表且仍在加载时不能锁定初始定位', () {
      expect(canLockInitialLocate(hasMessages: false, loading: true), isFalse);
      expect(canLockInitialLocate(hasMessages: true, loading: true), isTrue);
      expect(canLockInitialLocate(hasMessages: false, loading: false), isTrue);
    });

    test('已显示且内容没变则不必重新隐藏；未显示或内容变了要重启', () {
      expect(
        shouldRestartInitialReveal(revealed: true, contentChanged: false),
        isFalse,
      );
      expect(
        shouldRestartInitialReveal(revealed: false, contentChanged: false),
        isTrue,
      );
      expect(
        shouldRestartInitialReveal(revealed: true, contentChanged: true),
        isTrue,
      );
    });

    test('上次在底部钉到 max，离开底部恢复 pixels，负数归零', () {
      expect(
        visitInitialScrollOffset(maxScrollExtent: 1000, pixels: 900),
        1000,
      );
      // 边界：正好在 slack 上算「在底部」。
      expect(
        visitInitialScrollOffset(maxScrollExtent: 1000, pixels: 880),
        1000,
      );
      expect(visitInitialScrollOffset(maxScrollExtent: 1000, pixels: 879), 879);
      expect(visitInitialScrollOffset(maxScrollExtent: 1000, pixels: -20), 0);
      expect(visitInitialScrollOffset(maxScrollExtent: 0, pixels: 0), 0);
    });

    test('clampScrollOffset：超大夹到 max，max<=0 或负数位置归零', () {
      expect(clampScrollOffset(500, 300), 300);
      expect(clampScrollOffset(120, 300), 120);
      expect(clampScrollOffset(-10, 300), 0);
      expect(clampScrollOffset(50, 0), 0);
      expect(clampScrollOffset(50, -1), 0);
    });

    test('非空快照第一帧可见；已显示的列表不再因文件消息隐藏', () {
      expect(shouldHideListOnOpen(hasNonemptySnapshot: true), isFalse);
      expect(shouldHideListOnOpen(hasNonemptySnapshot: false), isTrue);
      expect(shouldHideListForReload(revealed: true), isFalse);
      expect(shouldHideListForReload(revealed: false), isTrue);
    });

    test('揭示条件：定位 / 主题 / 气泡图 / 底部缺一不可', () {
      bool can({
        bool located = true,
        bool theme = true,
        bool html = true,
        bool follow = true,
        bool bottom = true,
      }) => canRevealMessageList(
        initialLocated: located,
        themeResolved: theme,
        htmlSettled: html,
        followBottom: follow,
        atBottom: bottom,
      );
      expect(can(), isTrue);
      expect(can(located: false), isFalse);
      expect(can(theme: false), isFalse);
      expect(can(html: false), isFalse);
      expect(can(bottom: false), isFalse);
      // 用户上次停在中间：不要求列表在底部。
      expect(can(follow: false, bottom: false), isTrue);
    });

    test('键盘 inset 夹到非负，只用于列表 / 输入栏让位', () {
      expect(keyboardBottomInset(320), 320);
      expect(keyboardBottomInset(0), 0);
      expect(keyboardBottomInset(-12), 0);
    });

    test('消息列表比较：条数 / 时间戳 / 角色 / 正文 / 发言者', () {
      final a = [msg('你好', ts: 1), msg('我是用户', ts: 2, role: 'user')];
      expect(chatMessageListsDiffer(a, List.of(a)), isFalse);
      expect(chatMessageListsDiffer(a, [a[0]]), isTrue);
      expect(
        chatMessageListsDiffer(a, [
          msg('你好', ts: 1),
          msg('变了', ts: 2, role: 'user'),
        ]),
        isTrue,
      );
      expect(
        chatMessageListsDiffer(a, [
          msg('你好', ts: 1),
          msg('我是用户', ts: 99, role: 'user'),
        ]),
        isTrue,
      );
    });
  });

  group('T-154 布局与揭示源码约束', () {
    File chatSource() => File('lib/screens/chat_screen.dart');
    File pickerSource() => File('lib/screens/custom_themes_screen.dart');

    test('键盘不缩 body，只给列表 / 输入栏 / 底部 scrim 让位', () {
      final source = chatSource().readAsStringSync();
      expect(source, contains('resizeToAvoidBottomInset: false'));
      expect(
        source,
        contains(
          'final keyboardInset = keyboardBottomInset(media.viewInsets.bottom);',
        ),
      );
      expect(source, contains('composerReserve + keyboardInset'));
      expect(
        source,
        contains('composerReserve: composerReserve + keyboardInset'),
      );
      expect(source, contains('bottom: keyboardInset,'));
      // 底部 scrim 仍接收 keyboardInset（现在参数已换行，不能按整行匹配）。
      expect(source, contains('_buildBottomScrim('));
      expect(
        RegExp(
          r'_buildBottomScrim\([\s\S]*?keyboardInset,[\s\S]*?frostedScene:',
        ).hasMatch(source),
        isTrue,
      );
      // 背景仍是整窗 Positioned.fill + cover，没有被包进键盘 padding。
      expect(source, contains('fit: BoxFit.cover'));
      expect(source, contains('alignment: Alignment.center'));
    });

    test('有快照也不再无条件亮消息面：等主题 + 气泡图 + 底部', () {
      final source = chatSource().readAsStringSync();
      expect(
        source,
        contains(
          '_listRevealed = !hideListOnOpen && !AppSettings.advancedRenderingEnabled;',
        ),
      );
      expect(source, contains('_htmlRenderer.isSettled(key)'));
      expect(source, contains('canRevealMessageList('));
      expect(source, contains('_backgroundResolved'));
      expect(source, contains('_revealTimedOut'));
      expect(source, contains('..addListener(_onHtmlRendererChanged)'));
    });

    test('三处背景网格最后一格是上传背景，用户项可长按删除', () {
      final source = pickerSource().readAsStringSync();
      expect(
        RegExp(r'_UploadBackgroundTile\(').allMatches(source).length,
        greaterThanOrEqualTo(4),
      );
      expect(
        RegExp(r'itemCount: scenes.length \+ 1').allMatches(source).length,
        greaterThanOrEqualTo(3),
      );
      expect(source, contains("'上传背景'"));
      expect(source, contains('onLongPress: theme.isBuiltIn'));
      expect(source, contains('_confirmDeleteBackground'));
      expect(source, contains('saveUploadedBackground'));
      // 用户上传背景没有 bundledAsset，缩略图必须从主题资源目录读磁盘图。
      expect(source, contains('CustomThemeStore.backgroundImageFile(theme)'));
      expect(source, contains('Image.file('));
    });
  });

  group('富文本行内代码对比度', () {
    TextSpan codeSpanOf(WidgetTester tester) {
      final selectable = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );
      final root = selectable.textSpan!;
      late TextSpan found;
      root.visitChildren((span) {
        if (span is TextSpan && span.text == 'code') {
          found = span;
          return false;
        }
        return true;
      });
      return found;
    }

    testWidgets('浅色文字在浅色主题气泡里用深色半透明代码底', (tester) async {
      final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF6200EE));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(colorScheme: scheme),
          home: const Scaffold(
            body: RichMessageText(
              text: 'a `code` b',
              style: TextStyle(color: Colors.white),
            ),
          ),
        ),
      );
      final span = codeSpanOf(tester);
      final background = span.style!.backgroundColor!;
      // 0x59000000 叠在深灰上应仍是深色，且文字保持浅色。
      final blended = Color.alphaBlend(background, const Color(0xFF222222));
      expect(blended.computeLuminance(), lessThan(0.2));
      expect(span.style!.color, Colors.white);
    });

    testWidgets('深色文字沿用原 surfaceContainerHighest 代码底', (tester) async {
      final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF6200EE));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(colorScheme: scheme),
          home: const Scaffold(
            body: RichMessageText(
              text: 'a `code` b',
              style: TextStyle(color: Colors.black),
            ),
          ),
        ),
      );
      final span = codeSpanOf(tester);
      expect(span.style!.backgroundColor, scheme.surfaceContainerHighest);
    });
  });
}

Future<ui.Image> _makeImage({int width = 8, int height = 8}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const Color(0xFFFF0000),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  return image;
}
