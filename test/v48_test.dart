import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:litetavern/models/chat_message.dart';
import 'package:litetavern/services/backup_crypto.dart';
import 'package:litetavern/services/backup_service.dart';
import 'package:litetavern/services/chat_index.dart';
import 'package:litetavern/services/chat_index_cache.dart';
import 'package:litetavern/services/message_trash.dart';
import 'package:litetavern/services/storage.dart';
import 'package:litetavern/services/updater.dart';
import 'package:litetavern/widgets/backup_sheet.dart';

Directory _docs(String name) {
  final dir = Directory.systemTemp.createTempSync('lt_v48_$name');
  for (final sub in BackupService.dataDirs) {
    Directory('${dir.path}${Platform.pathSeparator}$sub').createSync(recursive: true);
  }
  return dir;
}

void _write(Directory root, String rel, String content) {
  final file = File(
    '${root.path}${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}',
  );
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content);
}

ChatMessage _msg(
  String role,
  String content, {
  int ts = 1,
  String? model,
  int? prompt,
  int? completion,
}) {
  return ChatMessage(
    role: role,
    content: content,
    timestamp: ts,
    model: model,
    promptTokens: prompt,
    completionTokens: completion,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
    ChatIndexCache.instance.resetForTest();
    ChatIndex.resetForTest();
  });

  group('备份加密', () {
    test('默认迭代次数足够，短密码会被拒绝', () {
      expect(BackupSeal.defaultIterations, greaterThanOrEqualTo(100000));
    });

    test('设了密码的备份打不开内层，密码对了才能读回 API Key', () async {
      final docs = _docs('seal');
      _write(docs, 'conversations/c1.json', '[{"content":"秘密对话"}]');
      final salt = Uint8List(BackupSeal.saltLength);
      final nonce = Uint8List(BackupSeal.nonceLength);
      for (var i = 0; i < salt.length; i++) {
        salt[i] = i + 1;
      }
      for (var i = 0; i < nonce.length; i++) {
        nonce[i] = 20 + i;
      }
      final sealed = await BackupService.createBackup(
        docs: docs,
        prefs: {'api_key': 'sk-test'},
        password: '正确密码',
        kdfIterations: 2000,
        salt: salt,
        nonce: nonce,
      );
      expect(BackupSeal.looksSealed(sealed), isTrue);
      expect(String.fromCharCodes(sealed.take(2)), isNot('PK'));
      expect(
        () => BackupService.parseBackup(sealed),
        throwsA(
          isA<BackupException>().having(
            (e) => e.message,
            'message',
            contains('已加密'),
          ),
        ),
      );
      expect(
        () => BackupService.openBackup(sealed),
        throwsA(isA<BackupException>()),
      );
      expect(
        () => BackupService.openBackup(sealed, password: '错误密码'),
        throwsA(
          isA<BackupException>().having(
            (e) => e.message,
            'message',
            contains('密码'),
          ),
        ),
      );

      final opened = await BackupService.openBackup(sealed, password: '正确密码');
      expect(opened.prefs['api_key'], 'sk-test');
      expect(
        utf8.decode(opened.files['conversations/c1.json']!),
        contains('秘密对话'),
      );

      final tampered = Uint8List.fromList(sealed);
      tampered[tampered.length - 1] ^= 0xff;
      expect(
        () => BackupService.openBackup(tampered, password: '正确密码'),
        throwsA(isA<BackupException>()),
      );
    });

    test('不设密码仍是普通 zip，openBackup 不用密码也能打开', () async {
      final docs = _docs('plain');
      _write(docs, 'characters/1/card.json', '{"name":"旧卡"}');
      final plain = await BackupService.createBackup(
        docs: docs,
        prefs: {'api_key': 'legacy'},
      );
      expect(BackupSeal.looksSealed(plain), isFalse);
      final archive = await BackupService.openBackup(plain);
      expect(archive.prefs['api_key'], 'legacy');
      expect(
        utf8.decode(archive.files['characters/1/card.json']!),
        '{"name":"旧卡"}',
      );
      // 带一个用不上的密码也不该把它当成加密包。
      final again = await BackupService.openBackup(plain, password: 'ignored');
      expect(again.files.length, archive.files.length);
    });
  });

  group('恢复前快照', () {
    test('快照能把恢复覆盖掉的内容和设置还原回来', () async {
      final docs = _docs('snap');
      Storage.initForTest(docs);
      _write(docs, 'conversations/c.json', 'OLD');
      AppSettings.userName = '旧名字';

      final snap = await BackupService.snapshotCurrent(
        docs: docs,
        prefs: AppSettings.exportPrefs(),
        now: DateTime.utc(2026, 11, 29, 3, 0, 0),
      );
      expect(snap.file.existsSync(), isTrue);
      expect(snap.fileCount, 1);

      _write(docs, 'conversations/c.json', 'NEW');
      AppSettings.userName = '新名字';
      expect(
        File('${docs.path}/conversations/c.json').readAsStringSync(),
        'NEW',
      );

      final undone = await BackupService.readSnapshot(snap);
      await BackupService.restoreBackup(undone, docs: docs);
      expect(
        File('${docs.path}/conversations/c.json').readAsStringSync(),
        'OLD',
      );
      expect(AppSettings.userName, '旧名字');
    });

    test('快照目录不会被打进下一次备份，多了会丢掉最旧的', () async {
      final docs = _docs('prune');
      _write(docs, 'conversations/c.json', 'body');
      for (var i = 0; i < BackupService.maxSnapshots + 2; i++) {
        await BackupService.snapshotCurrent(
          docs: docs,
          prefs: const {'user_name': '甲'},
          now: DateTime.utc(2026, 11, 1, 0, 0, i),
        );
      }
      final left = await BackupService.listSnapshots(docs: docs);
      expect(left, hasLength(BackupService.maxSnapshots));
      expect(
        left.first.createdAt.isAfter(left.last.createdAt),
        isTrue,
      );

      final packed = await BackupService.createBackup(docs: docs);
      final archive = BackupService.parseBackup(packed);
      expect(
        archive.files.keys.where((k) => k.startsWith('snapshots/')),
        isEmpty,
      );
      expect(archive.files.containsKey('conversations/c.json'), isTrue);
    });
  });

  group('消息回收站', () {
    late Directory docs;

    setUp(() {
      docs = _docs('trash');
      Storage.initForTest(docs);
    });

    test('单条插回原位；超过 30 天的在下次写入时丢掉', () async {
      final current = [
        _msg('user', '一', ts: 1),
        _msg('assistant', '二', ts: 2),
        _msg('user', '三', ts: 3),
      ];
      final batch = await MessageTrash.add(
        convId: 'c1',
        ownerId: 'owner',
        chatName: '日常',
        kind: TrashKind.single,
        insertAt: 1,
        messages: [current[1]],
        docs: docs,
        now: DateTime.utc(2026, 11, 29),
      );
      expect(batch, isNotNull);
      final without = [current[0], current[2]];
      final restored = insertMessages(without, batch!.insertAt, batch.messages);
      expect(restored.map((m) => m.content), ['一', '二', '三']);

      await MessageTrash.add(
        convId: 'c1',
        ownerId: 'owner',
        chatName: '日常',
        kind: TrashKind.single,
        insertAt: 0,
        messages: [_msg('user', '很久以前', ts: 9)],
        docs: docs,
        id: 'old',
        now: DateTime.now().subtract(const Duration(days: 40)),
      );
      final left = await MessageTrash.load('c1', docs: docs);
      expect(left.map((b) => b.id), isNot(contains('old')));
      expect(left, isNotEmpty);
    });

    test('删除整段聊天后能按原 id 还原，并带上摘要', () async {
      await Storage.saveConversation(
        'chat-a',
        [_msg('user', '还在', ts: 1), _msg('assistant', '嗯', ts: 2)],
      );
      final data = await Storage.loadConversationData('chat-a');
      final batch = await MessageTrash.add(
        convId: 'chat-a',
        ownerId: 'role-1',
        chatName: '分支甲',
        kind: TrashKind.chat,
        insertAt: 0,
        messages: data.messages,
        summary: data.summary,
        parentId: 'parent',
        forkIndex: 2,
        docs: docs,
      );
      await Storage.deleteConversation('chat-a');
      await ChatIndex.remove('role-1', 'chat-a');
      expect(File('${docs.path}/conversations/chat-a.json').existsSync(), isFalse);

      final found = await MessageTrash.loadForOwner(
        'role-1',
        docs: docs,
        kind: TrashKind.chat,
      );
      expect(found, hasLength(1));
      expect(found.single.chatName, '分支甲');
      expect(found.single.parentId, 'parent');
      expect(found.single.forkIndex, 2);

      await Storage.saveConversation(
        batch!.convId,
        batch.messages,
        summary: batch.summary,
      );
      await ChatIndex.touch(
        'role-1',
        convId: batch.convId,
        messageCount: batch.messages.length,
        name: batch.chatName,
        parentId: batch.parentId,
        forkIndex: batch.forkIndex,
      );
      await MessageTrash.remove(batch.convId, batch.id, docs: docs);

      final back = await Storage.loadConversation('chat-a');
      expect(back.map((m) => m.content), ['还在', '嗯']);
      final info = await ChatIndex.find('role-1', 'chat-a');
      expect(info?.name, '分支甲');
      expect(info?.isBranch, isTrue);
      expect(await MessageTrash.load('chat-a', docs: docs), isEmpty);
    });

    test('路径不合法的会话 id 不会写文件', () async {
      final batch = await MessageTrash.add(
        convId: '../evil',
        ownerId: 'o',
        chatName: 'x',
        kind: TrashKind.single,
        insertAt: 0,
        messages: [_msg('user', 'no', ts: 1)],
        docs: docs,
      );
      expect(batch, isNull);
    });
  });

  group('聊天统计按模型', () {
    test('不同模型分开计回复和 token，空模型归到未记录', () {
      final agg = ChatIndexCache.instance.aggregates([
        _msg('user', 'hi', ts: 1),
        _msg('assistant', 'a', ts: 2, model: 'deepseek-flash', prompt: 10, completion: 4),
        _msg('assistant', 'b', ts: 3, model: 'deepseek-flash', prompt: 12, completion: 6),
        _msg('assistant', 'c', ts: 4, model: 'glm-4.6', prompt: 30, completion: 8),
        _msg('assistant', 'old', ts: 5, prompt: 3, completion: 1),
      ]);
      expect(agg.assistantCount, 4);
      expect(agg.promptTokens, 55);
      expect(agg.byModel.map((m) => m.label), [
        'glm-4.6',
        'deepseek-flash',
        '未记录模型',
      ]);
      final deepseek = agg.byModel.firstWhere((m) => m.model == 'deepseek-flash');
      expect(deepseek.replies, 2);
      expect(deepseek.promptTokens, 22);
      expect(deepseek.completionTokens, 10);
      final unknown = agg.byModel.firstWhere((m) => m.model.isEmpty);
      expect(unknown.replies, 1);
      expect(unknown.label, '未记录模型');
    });
  });

  group('自动更新忽略版本', () {
    test('只跳过被点名的那一版，更新的版本仍提醒', () {
      expect(
        shouldAutoPromptUpdate(latest: '0.48.0', ignored: ''),
        isTrue,
      );
      expect(
        shouldAutoPromptUpdate(latest: '0.48.0', ignored: 'v0.48.0'),
        isFalse,
      );
      expect(
        shouldAutoPromptUpdate(latest: '0.49.0', ignored: '0.48.0'),
        isTrue,
      );
      expect(
        shouldAutoPromptUpdate(latest: '0.48.0', ignored: '0.47.0'),
        isTrue,
      );
    });
  });

  group('导出备份对话框', () {
    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<ExportBackupRequest>(
                context: context,
                builder: (_) => const ExportBackupDialog(),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
    }

    testWidgets('默认要求密码，太短或两次不一致都不关闭', (tester) async {
      await open(tester);
      expect(find.text('用密码加密'), findsOneWidget);
      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();
      expect(find.textContaining('请先设置密码'), findsOneWidget);

      await tester.enterText(find.byType(TextField).at(0), 'abc');
      await tester.enterText(find.byType(TextField).at(1), 'abc');
      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();
      expect(find.text('密码至少 4 位'), findsOneWidget);

      await tester.enterText(find.byType(TextField).at(0), 'abcd');
      await tester.enterText(find.byType(TextField).at(1), 'abce');
      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();
      expect(find.text('两次输入的密码不一致'), findsOneWidget);
      expect(find.text('导出备份'), findsOneWidget);
    });

    testWidgets('关掉加密可以不设密码导出', (tester) async {
      ExportBackupRequest? result;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<ExportBackupRequest>(
                  context: context,
                  builder: (_) => const ExportBackupDialog(),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();
      expect(result, isNotNull);
      expect(result!.encrypted, isFalse);
    });

    testWidgets('两次密码一致时带回密码', (tester) async {
      ExportBackupRequest? result;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<ExportBackupRequest>(
                  context: context,
                  builder: (_) => const ExportBackupDialog(),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(0), '  口令口令  ');
      await tester.enterText(find.byType(TextField).at(1), '口令口令');
      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();
      expect(result?.password, '口令口令');
      expect(result?.encrypted, isTrue);
    });
  });
}
