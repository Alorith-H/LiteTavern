import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:litetavern/screens/onboarding_screen.dart';
import 'package:litetavern/services/api_presets.dart';
import 'package:litetavern/services/storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 新手指引（7 步版）的 widget 测试。
///
/// 全部离线：只翻页、填表单、点「测试连接」的空值校验分支，
/// 不触发任何真实 HTTP / 文件选择 / 外链跳转。
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
    Storage.initForTest(Directory.systemTemp.createTempSync('lt_onboarding_'));
  });

  testWidgets('第 1 步：讲清「本身不带 AI 模型」并给出三步概览', (tester) async {
    await _pump(tester);

    expect(find.text('第 1 / 7 步'), findsOneWidget);
    expect(find.text('欢迎使用 LiteTavern'), findsOneWidget);
    // 关键认知：必须自备 API Key，费用由服务商收取
    expect(find.textContaining('本身不带 AI 模型'), findsOneWidget);
    expect(find.textContaining('API Key'), findsWidgets);
    // 三步概览
    expect(find.text('三步就能开始'), findsOneWidget);
    expect(find.text('配置模型服务'), findsOneWidget);
    expect(find.text('导入角色卡'), findsOneWidget);
    expect(find.text('开始聊天'), findsOneWidget);
    // 跳过入口常驻
    expect(find.text('跳过'), findsOneWidget);
  });

  testWidgets('底部主按钮按步骤给文案，并能一步步翻到第 7 步', (tester) async {
    await _pump(tester);

    await _tapPrimary(tester, '我知道了，下一步');
    expect(find.text('第 2 / 7 步'), findsOneWidget);
    expect(find.text('获取 API Key'), findsOneWidget);

    await _tapPrimary(tester, '已经拿到 Key，下一步');
    expect(find.text('第 3 / 7 步'), findsOneWidget);
    expect(find.text('填写并测试连接'), findsOneWidget);

    await _tapPrimary(tester, '下一步：选择聊天方式');
    await _clearSnackBar(tester);
    expect(find.text('第 4 / 7 步'), findsOneWidget);
    expect(find.text('选一种顺手的方式'), findsOneWidget);

    await _tapPrimary(tester, '下一步：导入角色');
    await _clearSnackBar(tester);
    expect(find.text('第 5 / 7 步'), findsOneWidget);
    expect(find.text('导入第一张角色卡'), findsOneWidget);

    await _tapPrimary(tester, '下一步：选择界面');
    expect(find.text('第 6 / 7 步'), findsOneWidget);
    expect(find.text('主页与视觉效果'), findsOneWidget);

    await _tapPrimary(tester, '下一步');
    expect(find.text('第 7 / 7 步'), findsOneWidget);
    expect(find.text('设置完成'), findsOneWidget);
    expect(find.text('进入 LiteTavern'), findsOneWidget);
  });

  testWidgets('第 2 步：全部服务商 + 自定义接口都列出，并给出选择建议', (tester) async {
    await _pump(tester);
    await _tapPrimary(tester, '我知道了，下一步');

    for (final preset in kApiPresets) {
      expect(find.text(preset.label), findsOneWidget, reason: preset.label);
    }
    // 每张「需 Key」的卡片都能打开获取 Key 的帮助入口（Ollama 是下载页）
    final remote = kApiPresets.where((p) => !p.note.contains('无需 Key')).length;
    expect(find.text('去官网获取 Key'), findsNWidgets(remote));
    expect(find.text('去下载 Ollama'), findsOneWidget);
    // v0.22.0：DeepSeek 排第一，智谱只留一家、不再有「免费」徽章
    expect(kApiPresets.first.label, 'DeepSeek');
    expect(find.text('免费'), findsNothing);
    expect(find.text('智谱 GLM'), findsOneWidget, reason: '智谱只保留一家服务商卡片');
    // 自定义接口（v0.18.0）
    expect(find.text('自定义接口'), findsOneWidget);
    expect(find.text('用自定义接口'), findsOneWidget);
    // 新手建议放在最上面（标题在第一张服务商卡之前）
    expect(find.textContaining('Ollama 是在自己电脑上跑模型'), findsOneWidget);
    expect(find.textContaining('API Key 相当于账号密码'), findsOneWidget);
    final advice = tester.getTopLeft(find.text('新手怎么选、要注意什么')).dy;
    final firstCard = tester.getTopLeft(find.text(kApiPresets.first.label)).dy;
    expect(advice, lessThan(firstCard), reason: '新手提示应在服务商列表上面');
  });

  testWidgets('第 3 步：点预设只填地址与模型，不动已填的 Key', (tester) async {
    await _pump(tester);
    await _goToStep(tester, 3);

    final keyField = find.byType(TextField).at(1);
    await tester.ensureVisible(keyField);
    await tester.pumpAndSettle();
    await tester.enterText(keyField, 'sk-test-123');
    await tester.pump();
    expect(AppSettings.apiKey, 'sk-test-123');

    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'DeepSeek'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'DeepSeek'));
    await tester.pump();

    expect(AppSettings.baseUrl, 'https://api.deepseek.com/v1');
    expect(AppSettings.model, 'deepseek-flash');
    // Key 不被预设覆盖
    expect(AppSettings.apiKey, 'sk-test-123');
  });

  testWidgets('第 3 步：空表单点测试连接 → 提示先填，并展示常见错误对照', (tester) async {
    await _pump(tester);
    await _goToStep(tester, 3);

    await tester.ensureVisible(find.widgetWithText(FilledButton, '测试连接'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '测试连接'));
    await tester.pumpAndSettle();

    expect(find.textContaining('请先填写 Base URL 和 API Key'), findsOneWidget);
    expect(find.text('常见错误对照'), findsOneWidget);
    expect(find.textContaining('401 / Unauthorized'), findsOneWidget);
    expect(find.textContaining('404'), findsWidgets);
  });

  testWidgets('第 3 步：没配好就往前走 → 提示之后可在设置里再配，并落盘已填内容', (tester) async {
    await _pump(tester);
    await _goToStep(tester, 3);

    final urlField = find.byType(TextField).first;
    await tester.enterText(urlField, 'https://api.example.com/v1');
    await tester.pump();

    await _tapPrimary(tester, '下一步：选择聊天方式');

    expect(find.textContaining('设置 → 模型服务 里再配'), findsOneWidget);
    expect(AppSettings.baseUrl, 'https://api.example.com/v1');
    await _clearSnackBar(tester);
  });

  testWidgets('第 5 步：三个导入入口按推荐顺序给出', (tester) async {
    await _pump(tester);
    await _goToStep(tester, 5);

    expect(find.text('从角色卡市场导入'), findsOneWidget);
    expect(find.text('从本地文件导入'), findsOneWidget);
    expect(find.text('稍后添加'), findsOneWidget);
    expect(find.text('推荐'), findsOneWidget);
    expect(find.textContaining('主页右下角「导入」'), findsOneWidget);
  });

  testWidgets('第 6 步：五个场景按顺序给出，默认教室，选咖啡馆只改首页', (tester) async {
    await _pump(tester);
    await _goToStep(tester, 6);

    expect(find.text('第 6 / 7 步'), findsOneWidget);
    for (final name in <String>['图书馆', '教室', '咖啡馆', '卧室', '雨夜街道']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    expect(find.text('和室'), findsNothing);
    expect(find.text('上传背景'), findsNothing);
    expect(find.byIcon(Icons.check), findsOneWidget);

    expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');
    expect(AppSettings.defaultBackgroundId, 'builtin_bg_library');

    final cafe = find.byKey(const ValueKey('onboarding_bg_builtin_bg_cafe'));
    await tester.ensureVisible(cafe);
    await tester.pumpAndSettle();
    await tester.tap(cafe);
    await tester.pumpAndSettle();

    expect(AppSettings.homeBackgroundId, 'builtin_bg_cafe');
    expect(AppSettings.defaultBackgroundId, 'builtin_bg_library');
    expect(find.byIcon(Icons.check), findsOneWidget);
  });

  testWidgets('第 6 步：四项默认开启，离开该步落盘 true 且首页教室', (tester) async {
    await _pump(tester);
    await _goToStep(tester, 6);

    for (final name in <String>['富文本渲染', '高级前端渲染', '气泡内 JS', '主题脚本']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    expect(find.text('保持开启'), findsOneWidget);
    expect(find.text('全部关闭'), findsOneWidget);
    expect(find.text('推荐'), findsOneWidget);

    await _tapPrimary(tester, '下一步');

    final sp = await SharedPreferences.getInstance();
    for (final key in <String>[
      'rich_text_enabled',
      'advanced_rendering_enabled',
      'bubble_javascript_enabled',
      'theme_javascript_enabled',
    ]) {
      expect(sp.getBool(key), isTrue, reason: key);
    }
    expect(sp.getString('home_background_id'), 'builtin_bg_classroom');
    expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');
  });

  testWidgets('第 6 步：全部关闭写四个 false，再点保持开启写回 true', (tester) async {
    await _pump(tester);
    await _goToStep(tester, 6);

    await tester.ensureVisible(find.text('全部关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部关闭'));
    await tester.pumpAndSettle();

    expect(find.textContaining('失去沉浸感'), findsOneWidget);
    expect(find.textContaining('界面回到原来的简洁样式'), findsOneWidget);
    expect(AppSettings.richTextEnabled, isFalse);
    expect(AppSettings.advancedRenderingEnabled, isFalse);
    expect(AppSettings.bubbleJavascriptEnabled, isFalse);
    expect(AppSettings.themeJavascriptEnabled, isFalse);

    await tester.ensureVisible(find.text('保持开启'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保持开启'));
    await tester.pumpAndSettle();

    expect(AppSettings.richTextEnabled, isTrue);
    expect(AppSettings.advancedRenderingEnabled, isTrue);
    expect(AppSettings.bubbleJavascriptEnabled, isTrue);
    expect(AppSettings.themeJavascriptEnabled, isTrue);
  });

  testWidgets('第 1 步跳过：不写四项视觉开关和首页壁纸，读取仍默认开启 + 教室', (tester) async {
    AppSettings.autoCheckUpdates = false;
    await _pump(tester);

    await tester.tap(find.text('跳过'));
    // HomeScreen 有异步壁纸解码，不用 pumpAndSettle 等它无限排帧；
    // 等路由转场结束即可验证「跳过」写了什么。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final sp = await SharedPreferences.getInstance();
    for (final key in <String>[
      'rich_text_enabled',
      'advanced_rendering_enabled',
      'bubble_javascript_enabled',
      'theme_javascript_enabled',
      'home_background_id',
    ]) {
      expect(sp.containsKey(key), isFalse, reason: key);
    }
    expect(AppSettings.richTextEnabled, isTrue);
    expect(AppSettings.advancedRenderingEnabled, isTrue);
    expect(AppSettings.bubbleJavascriptEnabled, isTrue);
    expect(AppSettings.themeJavascriptEnabled, isTrue);
    expect(AppSettings.homeBackgroundId, 'builtin_bg_classroom');
  });

  testWidgets('第 7 步：分组排版 + 使用说明 + 自动摘要 + 本地数据说明', (tester) async {
    await _pump(tester);
    await _goToStep(tester, 7);

    // 两个分组标题 + 步骤序号，避免整页一条条平铺
    expect(find.text('基本操作'), findsOneWidget);
    expect(find.text('自动处理'), findsOneWidget);
    expect(find.text('01'), findsOneWidget);
    expect(find.text('02'), findsOneWidget);
    expect(find.text('03'), findsOneWidget);

    expect(find.text('进入聊天'), findsOneWidget);
    expect(find.text('输入栏辅助按钮'), findsOneWidget);
    expect(find.textContaining('均可在设置中调整'), findsOneWidget);
    expect(find.textContaining('长对话自动摘要'), findsOneWidget);
    expect(find.textContaining('安装新版本后首次启动会显示更新说明'), findsOneWidget);
    expect(find.text('数据存储'), findsOneWidget);
    expect(find.textContaining('重看新手引导'), findsOneWidget);
  });

  testWidgets('第 4 步：三种辅助方式只能选一种，点选即落盘', (tester) async {
    await _pump(tester);
    await _goToStep(tester, 4);

    // 三种都列出来
    expect(find.text('生成建议回复'), findsOneWidget);
    expect(find.text('替我说一句'), findsOneWidget);
    expect(find.text('都关闭'), findsOneWidget);

    // 点「替我说一句」→ 只保留这一种
    await tester.ensureVisible(find.text('替我说一句'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('替我说一句'));
    await tester.pumpAndSettle();
    expect(AppSettings.assistMode, AssistMode.impersonate);

    // 再点「都关闭」
    await tester.ensureVisible(find.text('都关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('都关闭'));
    await tester.pumpAndSettle();
    expect(AppSettings.assistMode, AssistMode.off);
  });

  testWidgets('第 2 步：点「用自定义接口」翻到第 3 步并清空地址', (tester) async {
    await _pump(tester);
    await _tapPrimary(tester, '我知道了，下一步');

    await tester.ensureVisible(find.text('用自定义接口'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('用自定义接口'));
    await tester.pumpAndSettle();

    expect(find.text('第 3 / 7 步'), findsOneWidget);
    expect(AppSettings.baseUrl, '');
  });

  testWidgets('「上一步」回到上一页', (tester) async {
    await _pump(tester);
    await _tapPrimary(tester, '我知道了，下一步');
    expect(find.text('第 2 / 7 步'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '上一步'));
    await tester.pumpAndSettle();
    expect(find.text('第 1 / 7 步'), findsOneWidget);
  });

  testWidgets('小屏 360×520：七步翻完不溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pump(tester);
    expect(tester.takeException(), isNull);

    for (var step = 1; step < _labels.length; step++) {
      await _tapPrimary(tester, _labels[step - 1]);
      await _clearSnackBar(tester);
      expect(tester.takeException(), isNull, reason: '第 ${step + 1} 步出现布局溢出');
    }
    expect(find.text('进入 LiteTavern'), findsOneWidget);
  });
}

/// 与页面底部主按钮一一对应的文案（第 1~7 步）。
const List<String> _labels = <String>[
  '我知道了，下一步',
  '已经拿到 Key，下一步',
  '下一步：选择聊天方式',
  '下一步：导入角色',
  '下一步：选择界面',
  '下一步',
  '进入 LiteTavern',
];

Widget _host() {
  return MaterialApp(
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF9C4632),
        brightness: Brightness.dark,
      ),
    ),
    home: const OnboardingScreen(),
  );
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pumpWidget(_host());
  await tester.pumpAndSettle();
}

/// 点底部主按钮（必须唯一命中）。
Future<void> _tapPrimary(WidgetTester tester, String label) async {
  final finder = find.widgetWithText(FilledButton, label);
  expect(finder, findsOneWidget, reason: '底部主按钮「$label」');
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// 翻到第 [step] 步（1 是初始页，不翻）。
Future<void> _goToStep(WidgetTester tester, int step) async {
  for (var current = 1; current < step; current++) {
    await _tapPrimary(tester, _labels[current - 1]);
    await _clearSnackBar(tester);
  }
}

/// 等当前 SnackBar 自己走完，避免它盖住底部按钮影响后续点击。
Future<void> _clearSnackBar(WidgetTester tester) async {
  if (find.byType(SnackBar).evaluate().isEmpty) return;
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}
