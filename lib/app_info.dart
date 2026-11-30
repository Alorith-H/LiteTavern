import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 应用版本号（关于页等展示用）。
///
/// 与 `pubspec.yaml` 的 `version:` 保持一致；test/version_test.dart 会校验，
/// 发版时两处一起改即可。
const String kAppVersion = '0.50.0';

/// 安装包里的实际版号：Android 读 `versionName`（dev 包是 `0.50.0.8` 这类
/// 四段号），其它平台 / 测试环境读不到时回落到 [kAppVersion]。
String _installedVersion = kAppVersion;

/// 当前安装包的版号（用户可见的版本展示与更新检查都用它）。
String get kInstalledVersion => _installedVersion;

/// 安装包版号的读取与测试注入。
class AppInfo {
  const AppInfo._();

  static const MethodChannel _channel = MethodChannel('litetavern/app_info');

  /// 当前安装包的版号；未读取成功时等于 [kAppVersion]。
  static String get installedVersion => _installedVersion;

  /// 从 Android 安装包读取 `versionName`。
  ///
  /// 读不到（iOS / Windows / 桌面 / 测试 / 渠道异常）时保留 [kAppVersion]，
  /// 这样更新检查和关于页都不会因为平台差异而崩。
  static Future<void> loadInstalledVersion() async {
    try {
      final value = await _channel.invokeMethod<String>('getVersionName');
      final trimmed = value?.trim() ?? '';
      _installedVersion = trimmed.isEmpty ? kAppVersion : trimmed;
    } catch (_) {
      // MissingPluginException / PlatformException / 其它平台：回落到 pubspec 版号。
      _installedVersion = kAppVersion;
    }
  }

  @visibleForTesting
  static void setInstalledVersionForTest(String version) {
    _installedVersion = version;
  }

  @visibleForTesting
  static void resetInstalledVersionForTest() {
    _installedVersion = kAppVersion;
  }
}
