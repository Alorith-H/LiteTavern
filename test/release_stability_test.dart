import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:litetavern/models/character_card.dart';
import 'package:litetavern/models/chat_message.dart';
import 'package:litetavern/services/api_client.dart';
import 'package:litetavern/services/storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 发版稳定性回归：损坏数据要能跳过，本地模型要能直接开聊。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory docs;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
    docs = Directory.systemTemp.createTempSync('lt_release_stability_');
    Storage.initForTest(docs);
  });

  tearDown(() {
    if (docs.existsSync()) docs.deleteSync(recursive: true);
  });

  ChatMessage msg(String role, String content, {int ts = 0}) =>
      ChatMessage(role: role, content: content, timestamp: ts);

  Future<void> configure(String baseUrl, String key) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'api_base_url': baseUrl,
      'api_key': key,
    });
    await AppSettings.init();
  }

  group('损坏文件不拖垮启动', () {
    test('坏 card.json 被跳过，同目录的有效角色仍能加载', () async {
      final broken = Directory('${docs.path}/characters/broken')
        ..createSync(recursive: true);
      File('${broken.path}/card.json').writeAsStringSync('{oops');

      await Storage.saveCharacter(
        const CharacterCard(
          name: '有效角色',
          description: '还在',
          personality: '',
          scenario: '',
          firstMes: '',
          mesExample: '',
          systemPrompt: '',
          alternateGreetings: [],
          tags: [],
          creator: '',
        ),
      );

      final loaded = await Storage.loadCharacters();
      expect(loaded, hasLength(1));
      expect(loaded.single.name, '有效角色');
    });

    test('非 JSON 会话文件读成可增长的空列表', () async {
      final convDir = Directory('${docs.path}/conversations')
        ..createSync(recursive: true);
      File('${convDir.path}/bad.json').writeAsStringSync('not json at all');

      final messages = await Storage.loadConversation('bad');
      expect(messages, isEmpty);
      expect(() => messages.add(msg('user', '还能发')), returnsNormally);
      expect(messages, hasLength(1));
    });

    test('截断的 journal 行被跳过，快照消息不丢', () async {
      final convDir = Directory('${docs.path}/conversations')
        ..createSync(recursive: true);
      File('${convDir.path}/journaled.json').writeAsStringSync(
        jsonEncode({
          'messages': [msg('user', '快照里的话', ts: 1).toJson()],
          'gen': 0,
        }),
      );
      File('${convDir.path}/journaled.journal').writeAsStringSync(
        '{"o":"a","g":0,"m":{"role":"user"\n'
        '${jsonEncode({'o': 'a', 'g': 0, 'm': msg('assistant', '日志里的话', ts: 2).toJson()})}\n'
        '{"o":"a","g":0',
      );

      Storage.initForTest(docs);
      final data = await Storage.loadConversationData('journaled');
      expect(data.messages.map((m) => m.content).toList(), ['快照里的话', '日志里的话']);
    });
  });

  group('长会话', () {
    test('250 条消息落盘再读回仍是 250 条（高于页面窗口 200）', () async {
      final messages = [
        for (var i = 0; i < 250; i++)
          msg(i.isEven ? 'user' : 'assistant', '第 $i 条', ts: i),
      ];
      await Storage.saveConversation('long', messages);
      Storage.initForTest(docs); // 清进程内缓存，强制从磁盘读

      final loaded = await Storage.loadConversation('long');
      expect(loaded, hasLength(250));
      expect(loaded.first.content, '第 0 条');
      expect(loaded.last.content, '第 249 条');
    });

    test('聊天页分页窗口仍是 200 条', () {
      final source = File('lib/screens/chat_screen.dart').readAsStringSync();
      expect(source, contains('static const int _pageSize = 200'));
    });
  });

  group('apiConfigured：本地模型无需 Key', () {
    test('空地址 / 空 Key：未配置', () async {
      await configure('', '');
      expect(AppSettings.apiConfigured, isFalse);
    });

    test('公网 OpenAI 地址 + 空 Key：未配置', () async {
      await configure('https://api.openai.com/v1', '');
      expect(AppSettings.apiConfigured, isFalse);
    });

    test('Ollama 私有地址 + 空 Key：已配置', () async {
      await configure('http://192.168.0.10:11434/v1', '');
      expect(AppSettings.apiConfigured, isTrue);
    });

    test('loopback 地址 + 空 Key：已配置', () async {
      await configure('http://127.0.0.1:11434/v1', '');
      expect(AppSettings.apiConfigured, isTrue);
    });

    test('公网 https 地址 + 有 Key：仍已配置', () async {
      await configure('https://api.deepseek.com/v1', 'sk-test');
      expect(AppSettings.apiConfigured, isTrue);
    });

    test('无 scheme 的局域网地址也能识别', () {
      expect(
        AppSettings.endpointRequiresApiKey('192.168.0.10:11434/v1'),
        isFalse,
      );
      expect(AppSettings.endpointRequiresApiKey('localhost:11434/v1'), isFalse);
    });

    test('本机 / 私有网段 / .local / Ollama 端口不要求 Key', () {
      for (final url in [
        'http://localhost:8080/v1',
        'http://127.0.0.1/v1',
        'http://[::1]:11434/v1',
        'http://0.0.0.0:11434/v1',
        'http://10.1.2.3/v1',
        'http://172.16.0.1/v1',
        'http://172.31.255.254/v1',
        'http://192.168.1.2/v1',
        'http://mylaptop.local/v1',
        'http://mylaptop.lan:11434/v1',
      ]) {
        expect(AppSettings.endpointRequiresApiKey(url), isFalse, reason: url);
      }
    });

    test('公网地址、非私有 172 段仍要求 Key', () {
      for (final url in [
        'https://api.openai.com/v1',
        'http://8.8.8.8:8080/v1',
        'http://172.32.0.1/v1',
        'http://192.169.0.1/v1',
      ]) {
        expect(AppSettings.endpointRequiresApiKey(url), isTrue, reason: url);
      }
    });
  });

  group('空 Key 请求头', () {
    // ApiClient 的请求直接 new http.Client()，没法在单测里注入假网络；
    // 这里直接覆盖所有请求路径共用的 header 构造函数。
    test('空 Key / 空白 Key 不生成 Authorization', () {
      expect(ApiClient.authHeaders(''), isEmpty);
      expect(ApiClient.authHeaders('   '), isEmpty);
    });

    test('有 Key 时生成 Bearer 头（云端行为不变）', () {
      expect(ApiClient.authHeaders(' sk-test '), {
        'Authorization': 'Bearer sk-test',
      });
    });
  });
}
