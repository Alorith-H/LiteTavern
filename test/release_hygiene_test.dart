import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 发版前的文件级检查（不依赖设备）：隐私 / 备份 / 16KB / 版本号。
///
/// `flutter test` 的工作目录是包根目录，直接按相对路径读仓库文件即可。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  File repoFile(String path) => File(path);

  String read(String path) => repoFile(path).readAsStringSync();

  group('Android 发布配置', () {
    test('Manifest 关闭系统备份并引用字符串资源标签', () {
      final manifest = read('android/app/src/main/AndroidManifest.xml');
      expect(manifest, contains('android:allowBackup="false"'));
      expect(
        manifest,
        contains('android:fullBackupContent="@xml/backup_rules"'),
      );
      expect(
        manifest,
        contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
      );
      expect(manifest, contains('android:label="@string/app_name"'));
      expect(
        manifest,
        isNot(contains('android:label="LiteTavern"')),
        reason: '标签必须走 resources，values-en 才能保持 LiteTavern',
      );
    });

    test('应用名与备份规则文件存在', () {
      expect(
        read('android/app/src/main/res/values/strings.xml'),
        contains('LiteTavern'),
      );
      expect(
        repoFile('android/app/src/main/res/xml/backup_rules.xml').existsSync(),
        isTrue,
      );
      expect(
        repoFile('android/app/src/main/res/xml/data_extraction_rules.xml')
            .existsSync(),
        isTrue,
      );
    });

    test('NDK 使用 16KB page size 就绪的版本', () {
      final gradle = read('android/app/build.gradle.kts');
      expect(
        gradle,
        allOf(
          contains('ndkVersion = "28.2.13676358"'),
          isNot(contains('27.0.12077973')),
        ),
      );
    });
  });

  group('隐私说明与设置页文案', () {
    test('docs/privacy.html 覆盖数据流向且不声称完全不联网', () {
      final privacy = repoFile('docs/privacy.html');
      expect(privacy.existsSync(), isTrue);
      final text = privacy.readAsStringSync();
      for (final keyword in ['本机', 'API Key', '模型服务商']) {
        expect(text, contains(keyword), reason: '隐私说明缺少 $keyword');
      }
      expect(
        text,
        anyOf(contains('统计'), contains('统计分析')),
        reason: '需要说明是否做统计',
      );
      expect(
        text,
        anyOf(contains('Chub'), contains('角色卡市场')),
        reason: '需要说明角色卡市场会出网',
      );
      expect(text, isNot(contains('不经过任何服务器')));
    });

    test('设置页关于弹窗不再声称不经过服务器，并接入隐私说明链接', () {
      final settings = read('lib/screens/settings_screen.dart');
      expect(settings, isNot(contains('不经过任何服务器')));
      expect(
        settings,
        anyOf(contains('kPrivacyPolicyUrl'), contains('privacy.html')),
      );
    });
  });

  group('版本号保持发布版', () {
    test('pubspec 与 kAppVersion 在最新正式版保持一致', () {
      final pubspec = read('pubspec.yaml');
      expect(
        RegExp(
          r'^version:\s*0\.52\.0\+86\s*$',
          multiLine: true,
        ).hasMatch(pubspec),
        isTrue,
      );
      expect(read('lib/app_info.dart'), contains("kAppVersion = '0.52.0'"));
    });
  });
}
