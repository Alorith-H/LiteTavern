import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:litetavern/models/character_card.dart';
import 'package:litetavern/screens/home_screen.dart';
import 'package:litetavern/screens/settings_screen.dart';
import 'package:litetavern/services/storage.dart';

CharacterCard _card({
  String name = '林小满',
  String description = '',
  String personality = '',
}) {
  return CharacterCard(
    name: name,
    description: description,
    personality: personality,
    scenario: '',
    firstMes: '',
    mesExample: '',
    systemPrompt: '',
    alternateGreetings: const <String>[],
    tags: const <String>[],
    creator: '',
    id: 'test',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
    Storage.initForTest(Directory.systemTemp.createTempSync('lt_v50_'));
  });

  group('显示用量信息（v0.50.0）', () {
    test('默认关，写入后读回并落在 show_message_usage 键上', () async {
      expect(AppSettings.showMessageUsage, isFalse);

      AppSettings.showMessageUsage = true;
      expect(AppSettings.showMessageUsage, isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('show_message_usage'), isTrue);
    });

    testWidgets('外观与显示页有「显示用量信息」，点开关立即生效', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: SettingsScreen(section: SettingsSection.appearance),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('显示用量信息'),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('显示用量信息'), findsOneWidget);
      expect(
        find.textContaining('在角色回复下方显示输入 / 输出 token 和模型名'),
        findsOneWidget,
      );

      final row = find
          .ancestor(of: find.text('显示用量信息'), matching: find.byType(Row))
          .first;
      final switchFinder = find.descendant(
        of: row,
        matching: find.byType(Switch),
      );
      expect(tester.widget<Switch>(switchFinder).value, isFalse);

      await tester.tap(switchFinder);
      await tester.pumpAndSettle();

      expect(AppSettings.showMessageUsage, isTrue);
      expect(tester.widget<Switch>(switchFinder).value, isTrue);
    });
  });

  group('首页简介预览', () {
    test('跳过只有「属性：」的标签行，取下一行真正的内容', () {
      final c = _card(description: '属性：\n少女在南方小城长大。');
      expect(characterPreview(c), '少女在南方小城长大。');
    });

    test('只有标签行时退回「（暂无简介）」', () {
      expect(characterPreview(_card(description: '属性：')), '（暂无简介）');
      expect(characterPreview(_card(description: '属性:')), '（暂无简介）');
    });

    test('描述为空时退回性格，最后才是占位文案', () {
      expect(characterPreview(_card(personality: '安静，爱看书。')), '安静，爱看书。');
      expect(characterPreview(_card()), '（暂无简介）');
    });
  });

  testWidgets('首页角色卡：名字 + 两行简介 + 卡片边界', (tester) async {
    const preview = '少女在南方小城长大，今年刚考上大学。';
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: const Color(0xFF9C4632),
        ),
        home: Scaffold(
          body: Center(
            child: HomeCharacterCard(
              key: const ValueKey('home-character-card-test'),
              card: _card(description: '属性：\n$preview'),
              preview: preview,
              onTap: () => tapped = true,
            ),
          ),
        ),
      ),
    );

    final cardFinder = find.byKey(const ValueKey('home-character-card-test'));
    expect(cardFinder, findsOneWidget);
    expect(find.text('林小满'), findsOneWidget);

    final subtitle = tester.widget<Text>(find.text(preview));
    expect(subtitle.maxLines, 2);

    final material = tester.widget<Material>(
      find.descendant(of: cardFinder, matching: find.byType(Material)).first,
    );
    final shape = material.shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, isA<BorderRadius>());
    expect(shape.side.color.a, greaterThan(0));

    await tester.tap(cardFinder);
    expect(tapped, isTrue);
  });
}
