/// 对话显示 / 外观 / AR / 键盘 / 路由 / 揭示 / 缓存工作流的规范不变量网。
///
/// 本文件不替代 v50 / chat_open_flash / advanced_rendering / nsfw_gate 的
/// 行为测试，只把散落的隐式契约收成可搜索的属性与参数化回归：
///
/// - A. 揭示门禁：`canRevealMessageList` 的 32 种布尔组合；键盘 inset 与
///   访问滚动位置的数值网格；首开 / 重载隐藏与收敛判定。
/// - B. 路由：AR 开且首帧有背景时必须不透明、只做 300ms 侧滑；AR 关或
///   记住「无背景」时回退 MaterialPageRoute。
/// - C. 键盘：Scaffold 不缩 body；`FrostedChromeBand.bandTopFor` 用整窗
///   高度计算，键盘 inset 只移动裁剪窗口。
/// - D. 磨砂材质：sigma 32 / fadeLength 96；不再有 compose 降采样常量，
///   没有预模糊壁纸时保留且只保留一个实时 BackdropFilter；用户上传图同样
///   按长边 1280 预解码并预模糊。
/// - E. HTML N×N：`listenKey` 恒等稳定，落定某个 key 只通知该 key。
/// - F. 和室移除：内置目录 / bundledAssets 只剩五个场景，旧 id 回落图书馆。
/// - G. AR 关仍是 v0.47：不铺场景、不建磨砂带 / ShaderMask。
/// - H. 输入栏常量 32 / 44 / 4 / 36 不被顺手改掉。
/// - I. 默认值契约：AR 默认开，气泡 / 主题 JS 默认关。
/// - J. NSFW 页脚 5 连点入口只做源码不变量，行为测试仍在 nsfw_gate_test。
/// - K. 选择器选中环 / 首开收敛 / 二次快照已由 v50 / chat_open_flash 覆盖，
///   本文件不再克隆。
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:litetavern/screens/chat_page_route.dart';
import 'package:litetavern/services/chat_background_cache.dart';
import 'package:litetavern/services/chat_reveal.dart';
import 'package:litetavern/services/custom_themes.dart';
import 'package:litetavern/services/html_bubble_renderer.dart';
import 'package:litetavern/services/storage.dart';
import 'package:litetavern/widgets/frosted_chrome.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
    tmp = Directory.systemTemp.createTempSync('litetavern_display_invariants_');
    Storage.initForTest(tmp);
    CustomThemeStore.resetBindingsCacheForTest();
    ChatBackgroundCache.instance.clear();
    HtmlBubbleRenderer.clearHeightCache();
  });

  tearDown(() {
    ChatBackgroundCache.instance.clear();
    HtmlBubbleImageCache.instance.clear();
    CustomThemeStore.resetBindingsCacheForTest();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('A. 揭示门禁（进入闪白 / 白气泡）', () {
    test('canRevealMessageList 穷举 32 种布尔组合', () {
      for (final initialLocated in <bool>[false, true]) {
        for (final themeResolved in <bool>[false, true]) {
          for (final htmlSettled in <bool>[false, true]) {
            for (final followBottom in <bool>[false, true]) {
              for (final atBottom in <bool>[false, true]) {
                final expected =
                    initialLocated &&
                    themeResolved &&
                    htmlSettled &&
                    (!followBottom || atBottom);
                final reason =
                    'located=$initialLocated theme=$themeResolved '
                    'html=$htmlSettled follow=$followBottom '
                    'bottom=$atBottom';
                expect(
                  canRevealMessageList(
                    initialLocated: initialLocated,
                    themeResolved: themeResolved,
                    htmlSettled: htmlSettled,
                    followBottom: followBottom,
                    atBottom: atBottom,
                  ),
                  expected,
                  reason: reason,
                );
              }
            }
          }
        }
      }
    });

    test('旧「仅快照就揭示」缺陷：主题或气泡图未就绪时仍必须透明', () {
      // 历史回归：initialLocated / followBottom / atBottom 都为 true 时，
      // 旧实现只凭快照就揭开，先画一帧浅色 Flutter 气泡再跳成主题图。
      expect(
        canRevealMessageList(
          initialLocated: true,
          themeResolved: false,
          htmlSettled: true,
          followBottom: true,
          atBottom: true,
        ),
        isFalse,
      );
      expect(
        canRevealMessageList(
          initialLocated: true,
          themeResolved: true,
          htmlSettled: false,
          followBottom: true,
          atBottom: true,
        ),
        isFalse,
      );
      expect(
        canRevealMessageList(
          initialLocated: true,
          themeResolved: true,
          htmlSettled: true,
          followBottom: true,
          atBottom: true,
        ),
        isTrue,
      );
    });

    test('keyboardBottomInset 网格：非正归零，正值原样，永不为负', () {
      const grid = <double>[
        -1000,
        -320,
        -1,
        -0.001,
        0,
        0.001,
        1,
        100,
        200,
        320,
        400,
        640,
        800,
        1000,
        5000,
      ];
      for (final input in grid) {
        final result = keyboardBottomInset(input);
        expect(
          result,
          input > 0 ? input : 0.0,
          reason: 'viewInsets.bottom=$input',
        );
        expect(result, greaterThanOrEqualTo(0));
      }
    });

    test('visitInitialScrollOffset 网格：结果在 [0,max]，slack 内钉到底', () {
      const maxes = <double>[-100, -1, 0, 1, 120, 300, 1000, 5000];
      const pixelsGrid = <double>[
        -1000,
        -1,
        0,
        1,
        60,
        119,
        120,
        121,
        200,
        300,
        500,
        879,
        880,
        1000,
        1001,
        5000,
      ];
      for (final max in maxes) {
        final upper = max > 0 ? max : 0.0;
        for (final pixels in pixelsGrid) {
          final result = visitInitialScrollOffset(
            maxScrollExtent: max,
            pixels: pixels,
          );
          final reason = 'max=$max pixels=$pixels';
          expect(
            result,
            inInclusiveRange(0, upper),
            reason: '越界：$reason 得到 $result',
          );
          final saved = pixels > 0 ? pixels : 0.0;
          if (saved >= upper - kVisitAtBottomSlack) {
            expect(result, upper, reason: 'slack 内必须钉到底：$reason');
          } else {
            expect(result, saved, reason: '未到底必须保留非负位置：$reason');
          }
        }
      }
    });

    test('clampScrollOffset 网格：结果在 [0,max]，越界夹紧', () {
      const maxes = <double>[-100, -1, 0, 1, 120, 300, 1000, 5000];
      const desiredGrid = <double>[
        -1000,
        -1,
        0,
        1,
        60,
        120,
        200,
        300,
        500,
        1000,
        1001,
        5000,
      ];
      for (final max in maxes) {
        final upper = max > 0 ? max : 0.0;
        for (final desired in desiredGrid) {
          final result = clampScrollOffset(desired, max);
          final reason = 'desired=$desired max=$max';
          expect(result, inInclusiveRange(0, upper), reason: reason);
          if (max <= 0 || desired <= 0) {
            expect(result, 0, reason: '非正 max / 位置归零：$reason');
          } else if (desired >= max) {
            expect(result, max, reason: '超过 max 夹到 max：$reason');
          } else {
            expect(result, desired, reason: '区间内原样返回：$reason');
          }
        }
      }
    });

    test('首开隐藏 / 重载隐藏 / 重启收敛 / 锁定定位的小布尔域', () {
      for (final hasSnapshot in <bool>[false, true]) {
        expect(
          shouldHideListOnOpen(hasNonemptySnapshot: hasSnapshot),
          !hasSnapshot,
        );
      }
      for (final revealed in <bool>[false, true]) {
        expect(shouldHideListForReload(revealed: revealed), !revealed);
      }
      for (final revealed in <bool>[false, true]) {
        for (final changed in <bool>[false, true]) {
          expect(
            shouldRestartInitialReveal(
              revealed: revealed,
              contentChanged: changed,
            ),
            !revealed || changed,
          );
        }
      }
      for (final hasMessages in <bool>[false, true]) {
        for (final loading in <bool>[false, true]) {
          expect(
            canLockInitialLocate(hasMessages: hasMessages, loading: loading),
            hasMessages || !loading,
          );
        }
      }
    });
  });

  group('B. 聊天路由：不透明侧滑 vs 浅色首页透出', () {
    const convIds = <String>['', 'card-123', 'group_room-1'];

    String visibleId(String convId) => convId.isEmpty ? '空 convId' : convId;

    void seedActiveBundled(String convId) {
      final cache = ChatBackgroundCache.instance;
      cache.clear();
      if (convId.trim().isEmpty) return;
      cache.resolveForChat(
        convId: convId,
        theme: CustomThemeStore.builtinById('builtin_bg_library'),
        advancedRenderingEnabled: true,
        assets: const <String, String>{},
      );
    }

    void seedNone(String convId) {
      final cache = ChatBackgroundCache.instance;
      cache.clear();
      if (convId.trim().isEmpty) return;
      cache.resolveForChat(
        convId: convId,
        theme: null,
        advancedRenderingEnabled: true,
        assets: const <String, String>{},
      );
    }

    for (final convId in convIds) {
      for (final state in <String>['unseen', 'active-bundled']) {
        test('AR 开 · $state · ${visibleId(convId)}：有首帧背景则 300ms 不透明滑入', () {
          if (state == 'active-bundled') {
            seedActiveBundled(convId);
          } else {
            ChatBackgroundCache.instance.clear();
          }
          final initial = ChatBackgroundCache.instance.initialFor(convId);
          expect(initial.active, isTrue, reason: '看不到的缓存条目也应是图书馆');
          expect(
            chatRouteNeedsOpaqueBackground(
              convId: convId,
              advancedRenderingEnabled: true,
            ),
            isTrue,
          );

          final route = buildChatRoute<void>(
            builder: (_) => const SizedBox.shrink(),
            convId: convId,
            advancedRenderingEnabled: true,
          );
          expect(route, isA<PageRouteBuilder<void>>());
          final page = route as PageRoute<void>;
          expect(page.opaque, isTrue);
          expect(page.transitionDuration, kChatOpaqueSlideDuration);
          expect(page.reverseTransitionDuration, kChatOpaqueSlideDuration);
        });
      }
    }

    for (final convId in <String>['card-123', 'group_room-1']) {
      test('AR 开 · ChatBackground.none · $convId：回退 MaterialPageRoute', () {
        seedNone(convId);
        expect(ChatBackgroundCache.instance.initialFor(convId).active, isFalse);
        expect(
          chatRouteNeedsOpaqueBackground(
            convId: convId,
            advancedRenderingEnabled: true,
          ),
          isFalse,
        );
        expect(
          buildChatRoute<void>(
            builder: (_) => const SizedBox.shrink(),
            convId: convId,
            advancedRenderingEnabled: true,
          ),
          isA<MaterialPageRoute<void>>(),
        );
      });
    }

    test('空 convId 无法记住「无背景」：首帧仍按默认图书馆铺背景', () {
      seedNone('');
      expect(ChatBackgroundCache.instance.initialFor('').active, isTrue);
      expect(
        chatRouteNeedsOpaqueBackground(
          convId: '',
          advancedRenderingEnabled: true,
        ),
        isTrue,
      );
    });

    for (final convId in convIds) {
      test('AR 关 · ${visibleId(convId)}：缓存有背景也不铺，MaterialPageRoute', () {
        seedActiveBundled(convId);
        expect(ChatBackgroundCache.instance.initialFor(convId).active, isTrue);
        expect(
          chatRouteNeedsOpaqueBackground(
            convId: convId,
            advancedRenderingEnabled: false,
          ),
          isFalse,
        );
        expect(
          buildChatRoute<void>(
            builder: (_) => const SizedBox.shrink(),
            convId: convId,
            advancedRenderingEnabled: false,
          ),
          isA<MaterialPageRoute<void>>(),
        );
      });
    }

    test('hydrate 后首帧立即跟随当前绑定（教室），仍走 300ms 不透明滑入', () async {
      await CustomThemeStore.hydrateBindings();
      await CustomThemeStore.bindChat('card-bound', 'builtin_bg_classroom');
      final initial = ChatBackgroundCache.instance.initialFor('card-bound');
      expect(initial.active, isTrue);
      expect(
        (initial.provider! as AssetImage).assetName,
        'assets/chat_backgrounds/classroom.jpg',
      );
      expect(
        chatRouteNeedsOpaqueBackground(
          convId: 'card-bound',
          advancedRenderingEnabled: true,
        ),
        isTrue,
      );
      expect(
        buildChatRoute<void>(
          builder: (_) => const SizedBox.shrink(),
          convId: 'card-bound',
          advancedRenderingEnabled: true,
        ),
        isA<PageRouteBuilder<void>>(),
      );
    });

    test('路由源码：只做 Offset(1, 0) 滑动，不做淡入淡出', () {
      final source = File('lib/screens/chat_page_route.dart')
          .readAsStringSync();
      expect(source, contains('SlideTransition'));
      expect(source, contains('Offset(1, 0)'));
      expect(source, isNot(contains('FadeTransition')));
      expect(source, isNot(contains('AnimatedOpacity')));
      expect(source, isNot(contains('Opacity(')));
      expect(source, isNot(contains('Tween<double>')));
    });

    test('kChatOpaqueSlideDuration 恰好 300ms', () {
      expect(kChatOpaqueSlideDuration, const Duration(milliseconds: 300));
    });
  });

  group('C. 键盘不重裁壁纸', () {
    test('聊天页源码：不缩 body，键盘只给列表 / 输入栏 / 底部 scrim 让位', () {
      final source = File('lib/screens/chat_screen.dart').readAsStringSync();
      expect(source, contains('resizeToAvoidBottomInset: false'));
      expect(
        RegExp(r'keyboardBottomInset\(\s*media\.viewInsets\.bottom\s*\)')
            .hasMatch(source),
        isTrue,
      );
      expect(source, contains('final keyboardInset = keyboardBottomInset'));
      expect(source, contains('composerReserve + keyboardInset'));
      expect(source, contains('keyboardInset +'));
      expect(
        source,
        contains('composerReserve: composerReserve + keyboardInset'),
      );
      expect(
        source,
        contains('htmlBottomInset = composerReserve + keyboardInset + listGap'),
      );
      expect(source, contains('bottom: keyboardInset,'));
      // 背景 / body 高度不能减去键盘高度；媒体尺寸保持整窗。
      expect(source, isNot(contains('media.size.height - keyboardInset')));
      expect(source, isNot(contains('size.height - keyboardInset')));
      expect(source, contains('screenSize: media.size'));
    });

    test('bandTopFor 网格：底部带始终按整窗高度计算，键盘只移动窗口', () {
      const screens = <Size>[
        Size(360, 640),
        Size(1080, 2400),
        Size(1440, 3200),
      ];
      const insets = <double>[0, 100, 320, 640, 800];
      const heights = <double>[96, 120, 240];
      for (final screen in screens) {
        for (final inset in insets) {
          for (final height in heights) {
            final top = FrostedChromeBand.bandTopFor(
              screen: screen,
              height: height,
              bottom: inset,
            );
            expect(
              top,
              screen.height - inset - height,
              reason: 'screen=$screen inset=$inset height=$height',
            );
          }
        }
      }
      final screen = screens.first;
      expect(
        FrostedChromeBand.bandTopFor(
          screen: screen,
          height: 100,
          top: 17,
          bottom: 320,
        ),
        17,
      );
      expect(FrostedChromeBand.bandTopFor(screen: screen, height: 100), 0);
    });
  });

  group('D. 磨砂 / 预模糊 / 无 Impeller 残影', () {
    test('blurSigma 32 与 fadeLength 96 固定', () {
      expect(FrostedChromeMaterial.blurSigma, 32);
      expect(FrostedChromeBand.fadeLength, 96);
      expect(FrostedChromeMaterial.backdropTileMode, ui.TileMode.clamp);
    });

    test('用户上传壁纸长边上限 1280，不放大也不丢比例', () {
      expect(ChatBackgroundCache.maxLongEdge, 1280);
      expect(ChatBackgroundCache.scaledSize(4000, 3000), const Size(1280, 960));
      expect(ChatBackgroundCache.scaledSize(3000, 4000), const Size(960, 1280));
      expect(ChatBackgroundCache.scaledSize(720, 1280), const Size(720, 1280));
    });

    test('磨砂源码：没有 compose 降采样，仍保留 BackdropFilter 兜底', () {
      final source = File('lib/widgets/frosted_chrome.dart').readAsStringSync();
      expect(source, isNot(contains('ImageFilter.compose')));
      expect(source, isNot(contains('blurDownsample')));
      expect(source, isNot(contains('backdropBlurSigma')));
      expect(source, contains('BackdropFilter'));
      expect(source, contains('FrostedChromeMaterial.backdropFilter'));
    });

    testWidgets('无 frostedScene 恰好一个 BackdropFilter；有场景时零个', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: [
              FrostedChromeBand(top: 0, height: 120, gradient: _bandGradient()),
            ],
          ),
        ),
      );
      expect(find.byType(BackdropFilter), findsOneWidget);
      final live = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
      expect(live.filter, same(FrostedChromeMaterial.backdropFilter));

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
                gradient: _bandGradient(),
              ),
            ],
          ),
        ),
      );
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(RawImage), findsOneWidget);
    });
  });

  group('E. HTML N×N 重建', () {
    test('listenKey(k) 对同一 key 恒等稳定，不同 key 不同', () {
      final cache = HtmlBubbleImageCache(maxEntries: 4);
      final renderer = HtmlBubbleRenderer(cache: cache);
      try {
        expect(renderer.listenKey('a'), same(renderer.listenKey('a')));
        expect(renderer.listenKey('a'), isNot(same(renderer.listenKey('b'))));
      } finally {
        renderer.dispose();
        cache.clear();
      }
    });

    for (final n in <int>[1, 2, 5, 8]) {
      test('n=$n：落定 key i 只增加 key i 的监听计数', () async {
        final keys = <String>[for (var i = 0; i < n; i++) 'k$i'];
        final cache = HtmlBubbleImageCache(maxEntries: n + 2);
        final renderer = HtmlBubbleRenderer(cache: cache);
        try {
          final counts = List<int>.filled(n, 0);
          for (var k = 0; k < n; k++) {
            renderer.listenKey(keys[k]).addListener(() => counts[k]++);
          }
          for (var i = 0; i < n; i++) {
            final before = List<int>.of(counts);
            final image = await _makeImage();
            renderer.settleCaptureForTest(keys[i], image, height: 30);
            for (var k = 0; k < n; k++) {
              expect(
                counts[k],
                before[k] + (k == i ? 1 : 0),
                reason: 'n=$n settle=$i key=$k：只应通知本次落定的 key',
              );
            }
            expect(renderer.isSettled(keys[i]), isTrue);
          }
        } finally {
          renderer.dispose();
          cache.clear();
        }
      });
    }
  });

  group('F. 和室移除 / 上传删除 / 默认值', () {
    test('和室不在内置目录，removed id 固定，五个场景与 bundledAssets 对齐', () {
      expect(CustomThemeStore.builtinById('builtin_bg_tatami'), isNull);
      expect(AppSettings.kRemovedBackgroundId, 'builtin_bg_tatami');

      final scenes = CustomThemeStore.builtins
          .where((theme) => theme.id.startsWith('builtin_bg_'))
          .toList();
      expect(scenes, hasLength(5));
      expect(
        CustomThemeStore.builtins.map((theme) => theme.name),
        isNot(contains('和室')),
      );
      expect(
        CustomThemeStore.builtins.map((theme) => theme.bundledAsset),
        isNot(contains('assets/chat_backgrounds/tatami.jpg')),
      );

      expect(ChatBackgroundCache.bundledAssets, <String>[
        'assets/chat_backgrounds/library.jpg',
        'assets/chat_backgrounds/classroom.jpg',
        'assets/chat_backgrounds/cafe.jpg',
        'assets/chat_backgrounds/bedroom.jpg',
        'assets/chat_backgrounds/street.jpg',
      ]);
      expect(
        File('assets/chat_backgrounds/tatami.jpg').existsSync(),
        isFalse,
        reason: '下架场景图文件必须真的从仓库删除',
      );
    });

    test('残留和室 id：默认 / 首页都回落图书馆（移除场景映射）', () {
      AppSettings.defaultBackgroundId = AppSettings.kRemovedBackgroundId;
      AppSettings.homeBackgroundId = AppSettings.kRemovedBackgroundId;
      expect(AppSettings.defaultBackgroundId, AppSettings.kDefaultBackgroundId);
      expect(AppSettings.homeBackgroundId, AppSettings.kDefaultBackgroundId);
    });

    for (final leftover in <String>['', '   ']) {
      final label = leftover.isEmpty ? '空' : '空白';
      test('$label首页壁纸回落教室，空聊天默认仍回落图书馆', () {
        AppSettings.defaultBackgroundId = leftover;
        AppSettings.homeBackgroundId = leftover;
        expect(
          AppSettings.defaultBackgroundId,
          AppSettings.kDefaultBackgroundId,
        );
        expect(
          AppSettings.homeBackgroundId,
          AppSettings.kDefaultHomeBackgroundId,
        );
        expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');
      });
    }

    test('默认聊天背景图书馆、首页壁纸教室，并且独立保存', () {
      expect(AppSettings.defaultBackgroundId, AppSettings.kDefaultBackgroundId);
      expect(
        AppSettings.homeBackgroundId,
        AppSettings.kDefaultHomeBackgroundId,
      );
      expect(AppSettings.defaultBackgroundId, 'builtin_bg_library');
      expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');

      AppSettings.defaultBackgroundId = 'builtin_bg_cafe';
      expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');
      AppSettings.homeBackgroundId = 'builtin_bg_street';
      expect(AppSettings.defaultBackgroundId, 'builtin_bg_cafe');
    });
  });

  group('G. AR 关仍是 v0.47', () {
    test('AR 关：不透明背景判定永远 false', () {
      _seedRouteCacheActive('g-off');
      expect(
        chatRouteNeedsOpaqueBackground(
          convId: 'g-off',
          advancedRenderingEnabled: false,
        ),
        isFalse,
      );
      expect(
        buildChatRoute<void>(
          builder: (_) => const SizedBox.shrink(),
          convId: 'g-off',
          advancedRenderingEnabled: false,
        ),
        isA<MaterialPageRoute<void>>(),
      );
    });

    test('聊天页源码：磨砂带 / ShaderMask / 浮动 chrome 只在 advanced 时入树', () {
      final source = File('lib/screens/chat_screen.dart').readAsStringSync();
      expect(
        source,
        contains('final advanced = AppSettings.advancedRenderingEnabled;'),
      );
      expect(source, contains('final frostedChrome = advanced;'));
      expect(source, contains('if (frostedChrome) ...['));
      expect(source, contains('enabled: frostedChrome'));
      expect(source, contains('if (frostedChrome)'));
      expect(source, contains('FrostedContentFade.wrap('));
    });
  });

  group('H. 输入栏常量 32 / 44 / 4 / 36', () {
    test('chat_screen.dart 的四个输入栏常量未被改动', () {
      final source = File('lib/screens/chat_screen.dart').readAsStringSync();
      const expected = <String, int>{
        '_composerSideInset': 32,
        '_composerPillHeight': 44,
        '_composerPillPadding': 4,
        '_composerControlSize': 36,
      };
      expected.forEach((name, value) {
        final pattern = RegExp(
          'static\\s+const\\s+double\\s+$name\\s*=\\s*$value\\s*;',
        );
        expect(pattern.hasMatch(source), isTrue, reason: '$name 必须仍是 $value');
      });
    });
  });

  group('I. 默认值契约', () {
    test('AR / 富文本 / 气泡 JS / 主题 JS 默认全开', () {
      expect(AppSettings.advancedRenderingEnabled, isTrue);
      expect(AppSettings.richTextEnabled, isTrue);
      expect(AppSettings.bubbleJavascriptEnabled, isTrue);
      expect(AppSettings.themeJavascriptEnabled, isTrue);
    });

    test('聊天默认图书馆、首页默认教室，并且互相独立', () {
      expect(AppSettings.kDefaultBackgroundId, 'builtin_bg_library');
      expect(AppSettings.kDefaultHomeBackgroundId, 'builtin_bg_classroom');
      expect(AppSettings.defaultBackgroundId, 'builtin_bg_library');
      expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');

      AppSettings.defaultBackgroundId = 'builtin_bg_cafe';
      expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');
      AppSettings.homeBackgroundId = 'builtin_bg_street';
      expect(AppSettings.defaultBackgroundId, 'builtin_bg_cafe');
    });
  });

  group('J. NSFW 页脚 5 连点（只锁源码入口）', () {
    test(
      'settings_screen 仍有页脚 GestureDetector / _onVersionTap / TapUnlock',
      () {
        final source = File('lib/screens/settings_screen.dart')
            .readAsStringSync();
        expect(
          RegExp(r'GestureDetector\([\s\S]*?onTap:\s*_onVersionTap')
              .hasMatch(source),
          isTrue,
        );
        expect(source, contains(r"'LiteTavern v$kInstalledVersion'"));
        expect(source, contains('TapUnlock'));
        expect(source, contains('_unlockGate.tap()'));
      },
    );
  });
}

void _seedRouteCacheActive(String convId) {
  ChatBackgroundCache.instance
    ..clear()
    ..resolveForChat(
      convId: convId,
      theme: CustomThemeStore.builtinById('builtin_bg_library'),
      advancedRenderingEnabled: true,
      assets: const <String, String>{},
    );
}

LinearGradient _bandGradient() => const LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: <Color>[Color(0x44000000), Color(0x00000000)],
);

Future<ui.Image> _makeImage() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 8, 8),
    ui.Paint()..color = const Color(0xFFFF0000),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(8, 8);
  picture.dispose();
  return image;
}
