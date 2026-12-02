import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 应用版本号（关于页等展示用）。
///
/// 与 `pubspec.yaml` 的 `version:` 保持一致；test/version_test.dart 会校验，
/// 发版时两处一起改即可。
const String kAppVersion = '0.51.0';

/// 官网与隐私说明地址（关于弹窗、设置页共用）。
const String kOfficialSiteUrl = 'https://alorith-h.github.io/LiteTavern/';
const String kPrivacyPolicyUrl =
    'https://alorith-h.github.io/LiteTavern/privacy.html';

/// 安装包里的实际版号：Android 读 `versionName`（dev 包是 `0.51.0.1` 这类
/// 四段号），其它平台 / 测试环境读不到时回落到 [kAppVersion]。
String _installedVersion = kAppVersion;

/// 当前安装包的版号（用户可见的版本展示与更新检查都用它）。
String get kInstalledVersion => _installedVersion;

/// 安装包版号的读取与测试注入。
class AppInfo {
  const AppInfo._();

  static const MethodChannel _channel = MethodChannel('litetavern/app_info');

  /// 已知的 Android ABI 标识（长的在前，检测时不会让 `x86` 命中 `x86_64`）。
  static const List<String> apkAbiTokens = <String>[
    'arm64-v8a',
    'armeabi-v7a',
    'x86_64',
    'x86',
  ];

  /// 读不到设备架构时的保守默认，与官网下载默认一致。
  static const String defaultApkAbi = 'arm64-v8a';

  static String? _preferredApkAbiCache;
  static String? _preferredApkAbiOverride;

  /// 当前安装包的版号；未读取成功时等于 [kAppVersion]。
  static String get installedVersion => _installedVersion;

  /// 当前设备优先的 APK 分包架构。
  ///
  /// 取 `Build.SUPPORTED_ABIS` 里第一个已知的 ABI；平台通道缺失、为空或
  /// 抛错时回落到 [defaultApkAbi]。结果会缓存，避免每次检查更新都过通道。
  static Future<String> preferredApkAbi() async {
    final override = _preferredApkAbiOverride;
    if (override != null) return override;
    final cached = _preferredApkAbiCache;
    if (cached != null) return cached;

    var resolved = defaultApkAbi;
    try {
      final abis = await _channel.invokeListMethod<String>('getSupportedAbis');
      if (abis != null) {
        for (final raw in abis) {
          final abi = raw.trim().toLowerCase();
          if (apkAbiTokens.contains(abi)) {
            resolved = abi;
            break;
          }
        }
      }
    } catch (_) {
      // MissingPluginException / PlatformException / 非 Android：用默认。
    }
    _preferredApkAbiCache = resolved;
    return resolved;
  }

  /// 测试注入设备 ABI；传 null 清掉注入并重置缓存。
  @visibleForTesting
  static void setPreferredApkAbiForTest(String? abi) {
    final trimmed = abi?.trim().toLowerCase() ?? '';
    _preferredApkAbiOverride = trimmed.isEmpty ? null : trimmed;
    _preferredApkAbiCache = null;
  }

  @visibleForTesting
  static void resetPreferredApkAbiForTest() {
    _preferredApkAbiOverride = null;
    _preferredApkAbiCache = null;
  }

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
