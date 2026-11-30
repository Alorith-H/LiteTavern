import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:litetavern/app_info.dart';
import 'package:litetavern/screens/settings_screen.dart';
import 'package:litetavern/services/apk_installer.dart';
import 'package:litetavern/services/storage.dart';
import 'package:litetavern/services/updater.dart';
import 'package:litetavern/widgets/update_flow.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 安装包版号（v0.50.0.8 这类四段号）的展示与更新检查。
///
/// 单一来源是 Android 的 `versionName`；测试里用
/// `AppInfo.setInstalledVersionForTest` 注入，tearDown 必须重置。

Widget _settingsHost(Widget child) => MaterialApp(
  theme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
  home: child,
);

Widget _dialogHost(Widget child) => MaterialApp(
  theme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
  home: Scaffold(
    body: Builder(
      builder: (context) => TextButton(
        onPressed: () =>
            showDialog<void>(context: context, builder: (_) => child),
        child: const Text('open'),
      ),
    ),
  ),
);

UpdateInfo _updateInfo(String version) => UpdateInfo(
  version: version,
  tag: 'v$version',
  notes: '更新说明',
  apkUrl: 'https://github.com/x/app-release.apk',
  apkSize: 62123456,
  pageUrl: 'https://github.com/Alorith-H/LiteTavern/releases/tag/v$version',
  publishedAt: DateTime.utc(2026, 11, 27),
);

String _releaseJson({required String tag, bool prerelease = true}) {
  return jsonEncode({
    'tag_name': tag,
    'draft': false,
    'prerelease': prerelease,
    'body': '更新说明',
    'html_url': 'https://github.com/Alorith-H/LiteTavern/releases/tag/$tag',
    'published_at': '2026-11-27T09:00:00Z',
    'assets': [
      {
        'name': 'app-release.apk',
        'size': 62123456,
        'browser_download_url': 'https://github.com/x/app-release.apk',
      },
    ],
  });
}

String _releasesJson(List<String> releases) => '[${releases.join(',')}]';

/// 只查版本、不下载的假服务。
class _FakeUpdateService extends UpdateService {
  _FakeUpdateService({this.info});

  final UpdateInfo? info;

  @override
  Future<UpdateInfo?> checkForUpdate({
    String? currentVersion,
    bool? includeDevChannel,
  }) async {
    return info;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const appInfoChannel = MethodChannel('litetavern/app_info');
  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
    tmp = Directory.systemTemp.createTempSync('lt_installed_version_');
    Storage.initForTest(tmp);
  });

  tearDown(() {
    AppInfo.resetInstalledVersionForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(appInfoChannel, null);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('设置页展示安装包版号', () {
    testWidgets('设置首页帮助与关于显示四段版号', (tester) async {
      AppInfo.setInstalledVersionForTest('0.50.0.8');
      await tester.pumpWidget(_settingsHost(const SettingsScreen()));
      await tester.pumpAndSettle();

      final helpRow = find.text('版本 v0.50.0.8 · 重看新手引导 · 作者 Alorith');
      await tester.scrollUntilVisible(
        helpRow,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(helpRow, findsOneWidget);
      expect(find.text('版本 v0.50.0 · 重看新手引导 · 作者 Alorith'), findsNothing);
    });

    testWidgets('帮助与关于子页、关于弹窗和页脚都显示四段版号', (tester) async {
      AppInfo.setInstalledVersionForTest('0.50.0.8');
      await tester.pumpWidget(
        _settingsHost(const SettingsScreen(section: SettingsSection.help)),
      );
      await tester.pumpAndSettle();

      expect(find.text('当前 v0.50.0.8 · 有新版本时直接下载安装'), findsOneWidget);
      expect(find.text('当前 v0.50.0 · 有新版本时直接下载安装'), findsNothing);

      final aboutRow = find.text('版本 v0.50.0.8 · 作者 Alorith');
      await tester.scrollUntilVisible(
        aboutRow,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(aboutRow, findsOneWidget);
      expect(find.text('版本 v0.50.0 · 作者 Alorith'), findsNothing);

      await tester.tap(aboutRow);
      await tester.pumpAndSettle();
      expect(find.text('版本 v0.50.0.8'), findsOneWidget);
      expect(find.text('版本 v0.50.0'), findsNothing);

      await tester.tap(find.text('关掉'));
      await tester.pumpAndSettle();

      final footer = find.text('LiteTavern v0.50.0.8');
      await tester.scrollUntilVisible(
        footer,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(footer, findsOneWidget);
      expect(find.text('LiteTavern v0.50.0'), findsNothing);
    });
  });

  group('更新弹窗展示安装包版号', () {
    testWidgets('已是最新：显示当前四段版号，不显示三段号', (tester) async {
      AppInfo.setInstalledVersionForTest('0.50.0.8');
      await tester.pumpWidget(
        _dialogHost(
          UpdateDialog(
            service: _FakeUpdateService(info: null),
            installer: ApkInstaller(),
            autoCheck: true,
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('当前 v0.50.0.8 已经是最新版本。'), findsOneWidget);
      expect(find.text('当前 v0.50.0 已经是最新版本。'), findsNothing);
    });

    testWidgets('有新版本：当前与新版都显示正确版号', (tester) async {
      AppInfo.setInstalledVersionForTest('0.50.0.8');
      await tester.pumpWidget(
        _dialogHost(
          UpdateDialog(
            service: _FakeUpdateService(info: _updateInfo('0.50.0.9')),
            installer: ApkInstaller(),
            autoCheck: true,
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('当前 v0.50.0.8 → 新版 v0.50.0.9'), findsOneWidget);
    });
  });

  group('UpdateService.checkForUpdate 默认用安装包版号', () {
    Future<UpdateInfo?> check(String installed, List<String> releases) async {
      AppInfo.setInstalledVersionForTest(installed);
      final service = UpdateService(
        client: MockClient(
          (_) async => http.Response(
            _releasesJson(releases),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );
      try {
        return await service.checkForUpdate(includeDevChannel: true);
      } finally {
        service.dispose();
      }
    }

    test('已装 0.50.0.8，最新预发布也是 0.50.0.8 → 已是最新', () async {
      final info = await check('0.50.0.8', [_releaseJson(tag: 'v0.50.0.8')]);
      expect(info, isNull);
    });

    test('已装 0.50.0.8，预发布 0.50.0.9 → 提示 0.50.0.9', () async {
      final info = await check('0.50.0.8', [
        _releaseJson(tag: 'v0.50.0.8'),
        _releaseJson(tag: 'v0.50.0.9'),
      ]);
      expect(info, isNotNull);
      expect(info!.version, '0.50.0.9');
    });

    test('正式版 0.50.0 能看到预发布 0.50.0.8', () async {
      final info = await check('0.50.0', [_releaseJson(tag: 'v0.50.0.8')]);
      expect(info, isNotNull);
      expect(info!.version, '0.50.0.8');
    });
  });

  group('loadInstalledVersion 回落', () {
    test('测试环境没有原生通道 → 回落到 kAppVersion', () async {
      AppInfo.setInstalledVersionForTest('0.50.0.8');
      await AppInfo.loadInstalledVersion();
      expect(AppInfo.installedVersion, kAppVersion);
      expect(kInstalledVersion, kAppVersion);
    });

    test('通道返回空白 → 回落到 kAppVersion', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(appInfoChannel, (call) async {
            expect(call.method, 'getVersionName');
            return '   ';
          });
      AppInfo.setInstalledVersionForTest('0.50.0.8');
      await AppInfo.loadInstalledVersion();
      expect(AppInfo.installedVersion, kAppVersion);
    });

    test('通道返回有效值 → 去掉空白后采用', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(appInfoChannel, (call) async {
            expect(call.method, 'getVersionName');
            return ' 0.50.0.8 ';
          });
      await AppInfo.loadInstalledVersion();
      expect(kInstalledVersion, '0.50.0.8');
    });

    test('注入四段版号不改变 kAppVersion', () {
      AppInfo.setInstalledVersionForTest('0.50.0.8');
      expect(kInstalledVersion, '0.50.0.8');
      expect(AppInfo.installedVersion, '0.50.0.8');
      expect(kAppVersion, '0.50.0');
    });
  });
}
