import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:litetavern/models/character_card.dart';
import 'package:litetavern/models/chat_message.dart';
import 'package:litetavern/services/api_client.dart';
import 'package:litetavern/services/chat_images.dart';
import 'package:litetavern/services/long_memory.dart';
import 'package:litetavern/services/prompt_builder.dart';
import 'package:litetavern/services/speech_input.dart';
import 'package:litetavern/services/storage.dart';
import 'package:litetavern/services/web_search.dart';

CharacterCard _card() => const CharacterCard(
      name: '阿青',
      description: '安静',
      personality: '',
      scenario: '',
      firstMes: '你好',
      mesExample: '',
      systemPrompt: '',
      alternateGreetings: [],
      tags: [],
      creator: '',
      id: 'c1',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init();
  });

  group('语音听写', () {
    test('中文直接接上，英文单词之间补空格', () {
      expect(joinDictation('你好', '今天'), '你好今天');
      expect(joinDictation('Hello', 'there'), 'Hello there');
      expect(joinDictation('Hello ', 'there'), 'Hello there');
      expect(joinDictation('', '  开始  '), '开始');
    });

    test('临时结果不写死，确认后才收进已输入的字', () {
      final started = Dictation(committed: '嗯');
      expect(started.preview('你好').text, '嗯你好');
      expect(started.text, '嗯');
      expect(started.commit('你好').text, '嗯你好');
      expect(started.commit('你好').partial, isEmpty);
    });

    test('只有真的没授权才提示权限；已授权失败走通用文案', () {
      expect(
        speechErrorMessage('need_permission', null),
        '需要允许麦克风，才能语音输入',
      );
      expect(speechErrorMessage('speech', null), '语音输入失败');
      expect(speechErrorMessage('speech', '系统识别失败'), '系统识别失败');
      expect(speechErrorMessage('no_match', null), '没有听清，再说一次');
      expect(speechErrorMessage('unavailable', null), '这台手机没有系统语音输入');
      expect(speechErrorMessage(null, '未知错误'), '未知错误');
    });
  });

  group('长期记忆', () {
    test('解析、去重，并在超上限时保留手写条目', () {
      final lines = parseMemoryLines('无\n- 用户养了一只猫\n1. 用户养了一只猫\n* 约好周五见面');
      expect(lines, ['用户养了一只猫', '约好周五见面']);
      final manual = MemoryFact(
        id: 'm',
        text: '手写',
        createdAt: 1,
        manual: true,
      );
      final existing = [
        manual,
        for (var i = 0; i < 39; i++)
          MemoryFact(id: 'a$i', text: '自动$i', createdAt: i),
      ];
      final merged = mergeMemoryFacts(
        existing,
        const ['新的约定'],
        maxFacts: 40,
        nowMs: 10,
        newId: () => 'new',
      );
      expect(merged.length, 40);
      expect(merged.any((f) => f.text == '手写'), isTrue);
      expect(merged.any((f) => f.text == '新的约定'), isTrue);
      expect(merged.any((f) => f.text == '自动0'), isFalse);
    });

    test('写在角色目录里，读得回来，空了就删文件', () async {
      final docs = Directory.systemTemp.createTempSync('lt_mem');
      const fact = MemoryFact(id: '1', text: '用户喜欢雨', createdAt: 3, manual: true);
      await MemoryStore.save(
        docs: docs,
        isGroup: false,
        ownerId: 'role',
        facts: const [fact],
      );
      final file = File('${docs.path}/characters/role/memory.json');
      expect(file.existsSync(), isTrue);
      final loaded = await MemoryStore.load(
        docs: docs,
        isGroup: false,
        ownerId: 'role',
      );
      expect(loaded.single.text, '用户喜欢雨');
      expect(loaded.single.manual, isTrue);
      await MemoryStore.save(
        docs: docs,
        isGroup: false,
        ownerId: 'role',
        facts: const [],
      );
      expect(file.existsSync(), isFalse);
      expect(memoryPromptBlock(loaded), contains('用户喜欢雨'));
      expect(memoryPromptBlock(const []), isEmpty);
    });

    test('提示词里带上长期记忆，和摘要分开', () {
      final built = PromptBuilder.build(
        card: _card(),
        history: [
          const ChatMessage(role: 'assistant', content: '你好', timestamp: 1),
          const ChatMessage(role: 'user', content: '我养猫', timestamp: 2),
        ],
        worldBooks: const [],
        userName: '我',
        summaryText: '刚打过招呼',
        memoryText: memoryPromptBlock(const [
          MemoryFact(id: '1', text: '用户养了一只猫', createdAt: 1),
        ]),
      );
      expect(built.systemText, contains('【早期对话摘要】刚打过招呼'));
      expect(built.systemText, contains('【长期记忆】'));
      expect(built.systemText, contains('用户养了一只猫'));
      expect(
        built.systemText.indexOf('早期对话摘要'),
        lessThan(built.systemText.indexOf('长期记忆')),
      );
    });
  });

  group('图片', () {
    test('deepseek-flash 会看图，GLM / Kimi / MiMo 预设默认不看', () {
      expect(modelLikelyAcceptsImages('deepseek-flash'), isTrue);
      expect(modelLikelyAcceptsImages('deepseek-chat'), isTrue);
      expect(modelLikelyAcceptsImages('glm-4.6'), isFalse);
      expect(modelLikelyAcceptsImages('kimi-k3.1-pro'), isFalse);
      expect(modelLikelyAcceptsImages('mimo-v2.6-flash'), isFalse);
      expect(modelLikelyAcceptsImages('glm-4.6v'), isTrue);
      expect(
        shouldAttachImages(model: 'glm-4.6', mode: ImageInputMode.auto),
        isFalse,
      );
      expect(
        shouldAttachImages(model: 'glm-4.6', mode: ImageInputMode.on),
        isTrue,
      );
      expect(
        shouldAttachImages(model: 'deepseek-flash', mode: ImageInputMode.off),
        isFalse,
      );
    });

    test('合法 JPEG 会存进 conversations/images，请求体用 image_url', () {
      final docs = Directory.systemTemp.createTempSync('lt_img');
      final saved = ChatImages.importBytes(
        docs: docs,
        filename: 'photo.jpg',
        bytes: Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xD9]),
        id: 'pic',
      );
      expect(saved, isNotNull);
      expect(saved!.relativePath, 'conversations/images/pic.jpg');
      expect(saved.mime, 'image/jpeg');
      expect(ChatImages.importBytes(
        docs: docs,
        filename: 'note.txt',
        bytes: Uint8List.fromList(const [1, 2, 3]),
      ), isNull);

      final url = ChatImages.dataUrlOf(docs, saved);
      expect(url, startsWith('data:image/jpeg;base64,'));
      final built = PromptBuilder.build(
        card: _card(),
        history: [
          const ChatMessage(role: 'assistant', content: '你好', timestamp: 1),
          ChatMessage(
            role: 'user',
            content: '看这张',
            timestamp: 2,
            images: [saved],
          ),
        ],
        worldBooks: const [],
        userName: '我',
        imageDataUrls: {'pic': url!},
      );
      final user = built.messages.last;
      final json = user.toJson();
      final parts = json['content'] as List;
      expect(parts.first, {'type': 'text', 'text': '看这张'});
      expect(parts.last['type'], 'image_url');
      expect(parts.last['image_url']['url'], url);

      final message = ChatMessage.fromJson({
        'role': 'user',
        'content': '看这张',
        'timestamp': 2,
        'images': [saved.toJson()],
      });
      expect(message.images.single.relativePath, saved.relativePath);
    });

    test('不传图片地址时请求体仍是纯字符串', () {
      final built = PromptBuilder.build(
        card: _card(),
        history: const [
          ChatMessage(role: 'assistant', content: '你好', timestamp: 1),
          ChatMessage(role: 'user', content: '只是文字', timestamp: 2),
        ],
        worldBooks: const [],
        userName: '我',
      );
      expect(built.messages.last.toJson()['content'], '只是文字');
    });
  });

  group('联网搜索', () {
    test('解析工具调用，以及博查 / Tavily / 自定义结果', () {
      final completion = parseChatCompletion('''
{
  "choices": [{
    "message": {
      "content": "",
      "tool_calls": [{
        "id": "call_1",
        "type": "function",
        "function": {"name": "web_search", "arguments": "{\\"query\\":\\"杭州天气\\"}"}
      }]
    }
  }]
}
''');
      expect(completion.toolCalls.single.query, '杭州天气');
      expect(completion.hasTools, isTrue);

      final bocha = parseSearchResponse('''
{"data":{"webPages":{"value":[{"name":"天气","url":"https://example.com","snippet":"小雨"}]}}}
''');
      expect(bocha.single.title, '天气');
      expect(bocha.single.snippet, '小雨');

      final tavily = parseSearchResponse('''
{"results":[{"title":"新闻","url":"https://news.example","content":"今天"}]}
''');
      expect(tavily.single.snippet, '今天');
      expect(formatSearchResults('杭州天气', bocha), contains('https://example.com'));
      expect(formatSearchResults('空', const []), contains('没有搜到'));
    });

    test('没开工具时请求体不含 tools', () {
      final plain = buildChatRequestBody(
        model: 'deepseek-flash',
        messages: const [PromptMessage(role: 'user', content: 'hi')],
        stream: true,
        temperature: 0.8,
        topP: 1,
      );
      expect(plain.containsKey('tools'), isFalse);
      final withTools = buildChatRequestBody(
        model: 'deepseek-flash',
        messages: const [PromptMessage(role: 'user', content: 'hi')],
        stream: false,
        temperature: 0.8,
        topP: 1,
        tools: const [kWebSearchTool],
      );
      expect(withTools['tools'], isNotEmpty);
      expect(withTools['tool_choice'], 'auto');
      expect((withTools['tools'] as List).first['function']['name'], 'web_search');
    });

    test('没填地址的自定义来源不算就绪', () {
      const missing = SearchConfig(
        enabled: true,
        provider: SearchProvider.custom,
        apiKey: 'k',
      );
      expect(missing.isReady, isFalse);
      const bocha = SearchConfig(
        enabled: true,
        provider: SearchProvider.bocha,
        apiKey: 'k',
      );
      expect(bocha.isReady, isTrue);
      expect(bocha.resolvedEndpoint, contains('bochaai.com'));
    });
  });
}
