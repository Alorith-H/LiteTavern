import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:litetavern/services/storage.dart';
import 'package:litetavern/widgets/composer_action_menu.dart';

void main() {
  group('动作列表', () {
    test('相册常驻，替我说一句 / 建议回复跟随 AssistMode', () {
      List<ComposerAction> valuesFor(AssistMode mode) =>
          buildComposerActionItems(
            assistMode: mode,
            busy: false,
            impersonating: false,
            suggesting: false,
          ).map((item) => item.value).toList();

      expect(valuesFor(AssistMode.impersonate), [
        ComposerAction.album,
        ComposerAction.impersonate,
      ]);
      expect(valuesFor(AssistMode.suggestions), [
        ComposerAction.album,
        ComposerAction.suggestions,
      ]);
      expect(valuesFor(AssistMode.off), [ComposerAction.album]);

      final labels = buildComposerActionItems(
        assistMode: AssistMode.suggestions,
        busy: false,
        impersonating: false,
        suggesting: false,
      ).map((item) => item.label).toList();
      expect(labels, ['从相册添加图片', '生成建议回复']);
      for (final forbidden in ['拍照', '选择文件', '照片或视频']) {
        expect(labels, isNot(contains(forbidden)));
      }
    });

    test('busy / 进行中保持禁用与 spinner', () {
      final busyItems = buildComposerActionItems(
        assistMode: AssistMode.suggestions,
        busy: true,
        impersonating: false,
        suggesting: false,
      );
      expect(busyItems.every((item) => !item.enabled), isTrue);
      expect(busyItems.every((item) => !item.loading), isTrue);

      final impersonating = buildComposerActionItems(
        assistMode: AssistMode.impersonate,
        busy: false,
        impersonating: true,
        suggesting: false,
      );
      final item = impersonating.firstWhere(
        (entry) => entry.value == ComposerAction.impersonate,
      );
      expect(item.enabled, isFalse);
      expect(item.loading, isTrue);

      final suggesting = buildComposerActionItems(
        assistMode: AssistMode.suggestions,
        busy: false,
        impersonating: false,
        suggesting: true,
      );
      final suggestionItem = suggesting.firstWhere(
        (entry) => entry.value == ComposerAction.suggestions,
      );
      expect(suggestionItem.enabled, isFalse);
      expect(suggestionItem.loading, isFalse);
    });
  });

  group('动作卡外观', () {
    testWidgets('单项：18 圆角、24 线性图标、48 行高、无 Tooltip', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: ComposerActionMenuCard<int>(
                dark: true,
                items: const [
                  ComposerActionMenuItem(
                    value: 1,
                    label: '从相册添加图片',
                    icon: Icons.image_outlined,
                  ),
                ],
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      );

      final card = find.byKey(composerActionMenuCardKey);
      expect(card, findsOneWidget);
      final container = tester.widget<Container>(card);
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.color, ComposerActionMenuCard.darkSurface);
      expect(decoration.borderRadius, BorderRadius.circular(18));
      expect(decoration.border, isNotNull);

      final icon = tester.widget<Icon>(find.byIcon(Icons.image_outlined));
      expect(icon.size, 24);
      final row = find.byKey(const ValueKey<String>('composer-action-row-1'));
      expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
      expect(
        find.descendant(of: card, matching: find.byType(Tooltip)),
        findsNothing,
      );
    });

    testWidgets('多项比单项更高，行数与图标数一致', (tester) async {
      Future<double> pumpWith(int count) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: ComposerActionMenuCard<int>(
                  dark: false,
                  items: List.generate(
                    count,
                    (i) => ComposerActionMenuItem(
                      value: i,
                      label: '动作 $i',
                      icon: Icons.image_outlined,
                    ),
                  ),
                  onSelected: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        return tester.getSize(find.byKey(composerActionMenuCardKey)).height;
      }

      final one = await pumpWith(1);
      final three = await pumpWith(3);
      expect(three, greaterThan(one));
      expect(find.byIcon(Icons.image_outlined), findsNWidgets(3));
    });

    testWidgets('浅色 / 深色都会构建，浅色用 scheme.surface + 细描边', (tester) async {
      Future<BoxDecoration> pumpCard({required bool dark}) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              colorScheme: ColorScheme.fromSeed(seedColor: Colors.brown),
            ),
            home: Scaffold(
              body: Center(
                child: ComposerActionMenuCard<int>(
                  dark: dark,
                  items: const [
                    ComposerActionMenuItem(
                      value: 1,
                      label: '从相册添加图片',
                      icon: Icons.image_outlined,
                    ),
                  ],
                  onSelected: (_) {},
                ),
              ),
            ),
          ),
        );
        final container = tester.widget<Container>(
          find.byKey(composerActionMenuCardKey),
        );
        return container.decoration! as BoxDecoration;
      }

      final light = await pumpCard(dark: false);
      final scheme = Theme.of(
        tester.element(find.byKey(composerActionMenuCardKey)),
      ).colorScheme;
      expect(light.color, scheme.surface);
      expect(light.border, isNotNull);
      expect(light.boxShadow, isNotEmpty);

      final dark = await pumpCard(dark: true);
      expect(dark.color, ComposerActionMenuCard.darkSurface);
      expect(dark.border, isNotNull);
      expect(dark.boxShadow, isNotEmpty);
    });

    testWidgets('loading 行用 spinner 替代图标，禁用行不可点', (tester) async {
      var selected = -1;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: ComposerActionMenuCard<int>(
                items: const [
                  ComposerActionMenuItem(
                    value: 1,
                    label: '替我说一句',
                    icon: Icons.record_voice_over_outlined,
                    enabled: false,
                    loading: true,
                  ),
                  ComposerActionMenuItem(
                    value: 2,
                    label: '生成建议回复',
                    icon: Icons.auto_awesome,
                    enabled: false,
                  ),
                ],
                onSelected: (value) => selected = value,
              ),
            ),
          ),
        ),
      );

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byIcon(Icons.record_voice_over_outlined), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey<String>('composer-action-row-2')),
      );
      expect(selected, -1);
    });
  });

  group('锚定弹层', () {
    testWidgets('卡片向上弹在 + 按钮上方 8dp，左对齐并可点选关闭', (tester) async {
      final anchorKey = GlobalKey();
      var selected = -1;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  left: 32,
                  bottom: 20,
                  child: IconButton(
                    key: anchorKey,
                    onPressed: () {},
                    icon: const Icon(Icons.add),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final future = showComposerActionMenu<int>(
        context: tester.element(find.byType(Scaffold)),
        anchorKey: anchorKey,
        dark: true,
        items: const [
          ComposerActionMenuItem(
            value: 7,
            label: '从相册添加图片',
            icon: Icons.image_outlined,
          ),
          ComposerActionMenuItem(
            value: 8,
            label: '替我说一句',
            icon: Icons.record_voice_over_outlined,
          ),
        ],
        onSelected: (value) => selected = value,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final card = find.byKey(composerActionMenuCardKey);
      expect(card, findsOneWidget);
      final anchorRect = tester.getRect(find.byKey(anchorKey));
      final cardRect = tester.getRect(card);
      expect(cardRect.bottom, closeTo(anchorRect.top - 8, 0.5));
      expect(cardRect.left, closeTo(anchorRect.left, 0.5));
      expect(cardRect.top, lessThan(anchorRect.top));

      await tester.tap(
        find.byKey(const ValueKey<String>('composer-action-row-7')),
      );
      await tester.pumpAndSettle();
      expect(selected, 7);
      expect(card, findsNothing);
      await future;
    });

    testWidgets('靠近右缘时卡片左移，不越出屏幕', (tester) async {
      final anchorKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  left: 760,
                  bottom: 20,
                  child: IconButton(
                    key: anchorKey,
                    onPressed: () {},
                    icon: const Icon(Icons.add),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final future = showComposerActionMenu<int>(
        context: tester.element(find.byType(Scaffold)),
        anchorKey: anchorKey,
        items: const [
          ComposerActionMenuItem(
            value: 1,
            label: '从相册添加图片',
            icon: Icons.image_outlined,
          ),
        ],
        onSelected: (_) {},
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final screenWidth =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      final cardRect = tester.getRect(find.byKey(composerActionMenuCardKey));
      expect(
        cardRect.left,
        lessThanOrEqualTo(
          screenWidth - ComposerActionMenuCard.defaultWidth - 12 + 0.5,
        ),
      );
      expect(cardRect.left, greaterThanOrEqualTo(12));

      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      await future;
    });
  });
}
