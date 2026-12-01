import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:litetavern/app_info.dart';
import 'package:litetavern/services/updater.dart';

Map<String, Object> _asset(String name, {int size = 10}) => <String, Object>{
  'name': name,
  'size': size,
  'browser_download_url': 'https://github.com/x/$name',
};

List<Map<String, Object>> _splits(String version) => <Map<String, Object>>[
  _asset('LiteTavern-$version-arm64-v8a.apk'),
  _asset('LiteTavern-$version-armeabi-v7a.apk'),
  _asset('LiteTavern-$version-x86_64.apk'),
];

String _releaseJson({
  String tag = 'v0.50.0.11',
  List<Map<String, Object>>? assets,
}) => jsonEncode(<String, Object>{
  'tag_name': tag,
  'draft': false,
  'prerelease': false,
  'body': '更新说明',
  'html_url': 'https://github.com/Alorith-H/LiteTavern/releases/tag/$tag',
  'published_at': '2026-12-01T09:00:00Z',
  'assets': assets ?? _splits('0.50.0.11'),
});

void main() {
  tearDown(AppInfo.resetPreferredApkAbiForTest);

  group('UpdateService.pickApkAsset（ABI 分包优先）', () {
    test('三份分包：arm64 / v7a / x86_64 各自命中', () {
      final assets = _splits('0.50.0.11');
      expect(
        UpdateService.pickApkAsset(assets, preferredAbi: 'arm64-v8a')!.url,
        'https://github.com/x/LiteTavern-0.50.0.11-arm64-v8a.apk',
      );
      expect(
        UpdateService.pickApkAsset(assets, preferredAbi: 'armeabi-v7a')!.url,
        'https://github.com/x/LiteTavern-0.50.0.11-armeabi-v7a.apk',
      );
      expect(
        UpdateService.pickApkAsset(assets, preferredAbi: 'x86_64')!.url,
        'https://github.com/x/LiteTavern-0.50.0.11-x86_64.apk',
      );
    });

    test('x86 只用于识别 32 位分包，不会误中 x86_64', () {
      expect(
        UpdateService.pickApkAsset(_splits('0.50.0.11'), preferredAbi: 'x86'),
        isNull,
      );
      expect(
        UpdateService.pickApkAsset(<Object>[
          _asset('app-x86-release.apk'),
          _asset('app-x86_64-release.apk'),
        ], preferredAbi: 'x86')!.url,
        'https://github.com/x/app-x86-release.apk',
      );
    });

    test('只有 app-release.apk：preferred arm64 也选合并包', () {
      expect(
        UpdateService.pickApkAsset(<Object>[
          _asset('app-release.apk'),
        ], preferredAbi: 'arm64-v8a')!.url,
        'https://github.com/x/app-release.apk',
      );
    });

    test('只有 LiteTavern-<version>.apk：识别为合并包', () {
      expect(
        UpdateService.pickApkAsset(<Object>[
          _asset('LiteTavern-0.50.0.1.apk'),
        ], preferredAbi: 'arm64-v8a')!.url,
        'https://github.com/x/LiteTavern-0.50.0.1.apk',
      );
    });

    test('分包 + 合并包都在：选匹配分包，不选合并包', () {
      final assets = <Object>[
        ..._splits('0.50.0.11'),
        _asset('app-release.apk'),
      ];
      expect(
        UpdateService.pickApkAsset(assets, preferredAbi: 'arm64-v8a')!.url,
        'https://github.com/x/LiteTavern-0.50.0.11-arm64-v8a.apk',
      );
    });

    test('没有 preferredAbi：合并包优先 app-release.apk', () {
      expect(
        UpdateService.pickApkAsset(<Object>[
          _asset('other.apk'),
          _asset('app-release.apk'),
        ])!.url,
        'https://github.com/x/app-release.apk',
      );
    });

    test('只有分包且没有匹配架构：返回 null，不回落到错架构', () {
      expect(
        UpdateService.pickApkAsset(
          _splits('0.50.0.11'),
          preferredAbi: 'x86_64',
        ),
        isNotNull,
      );
      final assets = <Object>[
        _asset('LiteTavern-0.50.0.11-arm64-v8a.apk'),
        _asset('LiteTavern-0.50.0.11-armeabi-v7a.apk'),
      ];
      expect(
        UpdateService.pickApkAsset(assets, preferredAbi: 'x86_64'),
        isNull,
      );
    });
  });

  group('parseRelease（dev 分包）', () {
    test('preferred arm64 → 选 arm64 分包', () {
      final info = UpdateService.parseRelease(
        _releaseJson(),
        currentVersion: '0.50.0',
        preferredAbi: 'arm64-v8a',
      )!;
      expect(info.apkUrl, contains('arm64-v8a'));
      expect(info.hasApk, isTrue);
      expect(info.apkSize, 10);
    });

    test('没有 preferredAbi 且只有分包 → hasApk=false', () {
      final info = UpdateService.parseRelease(
        _releaseJson(),
        currentVersion: '0.50.0',
      )!;
      expect(info.hasApk, isFalse);
      expect(info.apkUrl, isEmpty);
    });

    test('preferred 分包缺失且没有合并包 → hasApk=false', () {
      final info = UpdateService.parseRelease(
        _releaseJson(
          assets: <Map<String, Object>>[
            _asset('LiteTavern-0.50.0.11-arm64-v8a.apk'),
            _asset('LiteTavern-0.50.0.11-armeabi-v7a.apk'),
          ],
        ),
        currentVersion: '0.50.0',
        preferredAbi: 'x86_64',
      )!;
      expect(info.hasApk, isFalse);
    });
  });

  group('checkForUpdate（设备 ABI 注入）', () {
    test('混合发布里按注入的 arm64 下载对应分包', () async {
      AppInfo.setPreferredApkAbiForTest('arm64-v8a');
      final client = MockClient(
        (_) async => http.Response.bytes(utf8.encode(_releaseJson()), 200),
      );
      final service = UpdateService(client: client);
      final info = await service.checkForUpdate(currentVersion: '0.50.0');
      expect(info!.version, '0.50.0.11');
      expect(info.apkUrl, contains('arm64-v8a'));
      service.dispose();
    });
  });
}
