import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:litetavern/app_info.dart';
import 'package:litetavern/services/storage.dart';
import 'package:litetavern/services/whats_new.dart';
import 'package:litetavern/widgets/whats_new_dialog.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
  });

  test('当前版本 0.52.0 登记了版本说明', () {
    expect(kAppVersion, '0.52.0');
    final entry = whatsNewFor(kAppVersion);
    expect(entry, isNotNull);
    expect(entry!.version, '0.52.0');
    expect(whatsNewFor('0.52.0'), entry);
    expect(entry.title, isNotEmpty);
    expect(entry.bullets, isNotEmpty);
    expect(entry.bullets.length, lessThanOrEqualTo(5));

    // 上一版的说明仍然保留，回看时不至于空白。
    final previous = whatsNewFor('0.51.0');
    expect(previous, isNotNull);
    expect(previous!.version, '0.51.0');
    expect(previous.bullets, isNotEmpty);
    expect(whatsNewFor('0.50.0'), isNull);
  });

  test('0.49.0 及更早版本仍有登记说明', () {
    final entry = whatsNewFor('0.49.0');
    expect(entry, isNotNull);
    expect(entry!.version, '0.49.0');
    expect(entry.title, isNotEmpty);
    expect(entry.bullets, isNotEmpty);
    expect(entry.bullets.length, lessThanOrEqualTo(5));
  });

  test('未知版本返回 null', () {
    expect(whatsNewFor('0.0.0-test'), isNull);
  });

  test('当前版本未看过时提示更新，标记已读后不再提示', () async {
    expect(AppSettings.lastSeenVersion, isNull);
    final entry = pendingWhatsNew();
    expect(entry, isNotNull);
    expect(entry!.version, '0.52.0');
    await markWhatsNewSeen('0.52.0');
    expect(pendingWhatsNew(), isNull);
    await markWhatsNewSeen('');
    expect(AppSettings.lastSeenVersion, isNull);
    expect(pendingWhatsNew()?.version, '0.52.0');
  });

  test('lastSeenVersion 可以清空', () async {
    await markWhatsNewSeen('0.42.0');
    expect(AppSettings.lastSeenVersion, '0.42.0');
    await markWhatsNewSeen('');
    expect(AppSettings.lastSeenVersion, isNull);
    // 清空后当前版本（0.52.0）的说明会再次提示。
    expect(pendingWhatsNew()?.version, '0.52.0');
  });

  testWidgets('弹窗显示标题与要点，点「知道了」记为已读', (tester) async {
    final entry = whatsNewFor('0.49.0')!;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: const Color(0xFF9C4632),
        ),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showWhatsNewDialog(ctx, entry: entry),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text(entry.title), findsOneWidget);
    expect(find.text('版本 ${entry.version}'), findsOneWidget);
    expect(find.text(entry.bullets.first), findsOneWidget);
    expect(find.text('知道了'), findsOneWidget);

    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text(entry.title), findsNothing);
    expect(AppSettings.lastSeenVersion, entry.version);
  });

  testWidgets('回看模式不写「已读过」', (tester) async {
    final entry = whatsNewFor('0.49.0')!;
    await markWhatsNewSeen('0.42.0');
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () =>
                    showWhatsNewDialog(ctx, entry: entry, markSeen: false),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('关闭'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(AppSettings.lastSeenVersion, '0.42.0');
  });
}
