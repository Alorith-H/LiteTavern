// 联网搜索（v0.49.0）。
//
// 模型自己不会上网。这里给支持工具调用的接口（例如 deepseek-flash）
// 挂一个 web_search 工具：它决定要不要查，本应用再去打配置好的搜索接口，
// 把结果作为 tool 消息送回去。
//
// 搜索后端由设置决定：博查、Tavily，或一个自定义地址。
// 自定义接口收 POST JSON `{"query","count"}`，并带 Bearer Token。
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_client.dart';
import 'prompt_builder.dart';
import 'sampling_params.dart';

enum SearchProvider { bocha, tavily, custom }

SearchProvider searchProviderFromName(String raw) => switch (raw) {
      'tavily' => SearchProvider.tavily,
      'custom' => SearchProvider.custom,
      _ => SearchProvider.bocha,
    };

class SearchConfig {
  const SearchConfig({
    required this.enabled,
    required this.provider,
    required this.apiKey,
    this.endpoint = '',
  });

  final bool enabled;
  final SearchProvider provider;
  final String apiKey;
  final String endpoint;

  bool get isReady {
    if (!enabled || apiKey.trim().isEmpty) return false;
    if (provider == SearchProvider.custom && endpoint.trim().isEmpty) {
      return false;
    }
    return true;
  }

  String get resolvedEndpoint {
    final custom = endpoint.trim();
    if (custom.isNotEmpty) return custom;
    return switch (provider) {
      SearchProvider.bocha => 'https://api.bochaai.com/v1/web-search',
      SearchProvider.tavily => 'https://api.tavily.com/search',
      SearchProvider.custom => '',
    };
  }
}

class WebSearchHit {
  const WebSearchHit({
    required this.title,
    required this.url,
    required this.snippet,
  });

  final String title;
  final String url;
  final String snippet;
}

const Map<String, dynamic> kWebSearchTool = {
  'type': 'function',
  'function': {
    'name': 'web_search',
    'description': '搜索互联网获取较新的事实。用户问到近况、新闻、你不确定的具体信息时使用。闲聊和角色扮演不要调用。',
    'parameters': {
      'type': 'object',
      'properties': {
        'query': {
          'type': 'string',
          'description': '搜索词，尽量短',
        },
      },
      'required': ['query'],
    },
  },
};

/// 一次补全里模型返回的内容。工具调用和正文可以同时存在。
class CompletionMessage {
  const CompletionMessage({this.content = '', this.toolCalls = const []});

  final String content;
  final List<ToolCall> toolCalls;

  bool get hasTools => toolCalls.isNotEmpty;
}

class ToolCall {
  const ToolCall({
    required this.id,
    required this.name,
    required this.arguments,
  });

  final String id;
  final String name;

  /// 原始 JSON 字符串。
  final String arguments;

  String? get query {
    try {
      final decoded = jsonDecode(arguments);
      if (decoded is Map && decoded['query'] is String) {
        final text = (decoded['query'] as String).trim();
        if (text.isEmpty) return null;
        return text.length > 200 ? text.substring(0, 200) : text;
      }
    } catch (_) {}
    return null;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': 'function',
        'function': {'name': name, 'arguments': arguments},
      };
}

/// 解析非流式 `/chat/completions` 响应。坏 JSON 抛 [FormatException]。
CompletionMessage parseChatCompletion(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! Map) {
    throw const FormatException('响应不是对象');
  }
  final choices = decoded['choices'];
  if (choices is! List || choices.isEmpty || choices.first is! Map) {
    return const CompletionMessage();
  }
  final message = (choices.first as Map)['message'];
  if (message is! Map) return const CompletionMessage();
  final content = message['content'];
  final calls = <ToolCall>[];
  final rawCalls = message['tool_calls'];
  if (rawCalls is List) {
    for (final item in rawCalls) {
      if (item is! Map) continue;
      final function = item['function'];
      if (function is! Map) continue;
      final name = (function['name'] ?? '').toString();
      if (name.isEmpty) continue;
      calls.add(ToolCall(
        id: (item['id'] ?? 'call_${calls.length}').toString(),
        name: name,
        arguments: (function['arguments'] ?? '{}').toString(),
      ));
    }
  }
  return CompletionMessage(
    content: content is String ? content : '',
    toolCalls: calls,
  );
}

/// 几种常见搜索 JSON 都认：博查、Tavily、以及 `{results:[{title,url,snippet}]}`。
List<WebSearchHit> parseSearchResponse(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! Map) return const [];
  final hits = <WebSearchHit>[];

  void add(Object? title, Object? url, Object? snippet) {
    final t = (title ?? '').toString().trim();
    final u = (url ?? '').toString().trim();
    final s = (snippet ?? '').toString().trim();
    if (t.isEmpty && s.isEmpty) return;
    hits.add(WebSearchHit(
      title: t.isEmpty ? u : t,
      url: u,
      snippet: s,
    ));
  }

  final data = decoded['data'];
  if (data is Map) {
    final pages = data['webPages'];
    if (pages is Map && pages['value'] is List) {
      for (final item in pages['value'] as List) {
        if (item is Map) {
          add(item['name'] ?? item['title'], item['url'], item['snippet'] ?? item['summary']);
        }
      }
    }
  }
  if (decoded['results'] is List) {
    for (final item in decoded['results'] as List) {
      if (item is Map) {
        add(item['title'] ?? item['name'], item['url'], item['content'] ?? item['snippet']);
      }
    }
  }
  return hits;
}

String formatSearchResults(String query, List<WebSearchHit> hits) {
  if (hits.isEmpty) return '没有搜到与「$query」相关的结果。';
  final buf = StringBuffer('关于「$query」的搜索结果：\n');
  final limit = hits.length < 5 ? hits.length : 5;
  for (var i = 0; i < limit; i++) {
    final hit = hits[i];
    buf.writeln('${i + 1}. ${hit.title}');
    if (hit.url.isNotEmpty) buf.writeln(hit.url);
    if (hit.snippet.isNotEmpty) buf.writeln(hit.snippet);
  }
  return buf.toString().trimRight();
}

class WebSearchException implements Exception {
  const WebSearchException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 工具被接口拒绝（通常是这个模型没有工具调用）。
class ToolsUnsupported implements Exception {
  const ToolsUnsupported(this.message);
  final String message;
}

Future<String> _searchText(
  WebSearchClient searcher,
  SearchConfig config,
  String query,
) async {
  try {
    final hits = await searcher.search(config, query);
    return formatSearchResults(query, hits);
  } on WebSearchException catch (e) {
    return '搜索失败：${e.message}';
  } catch (e) {
    return '搜索失败：$e';
  }
}

class WebSearchClient {
  WebSearchClient({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  Future<List<WebSearchHit>> search(SearchConfig config, String query) async {
    final endpoint = config.resolvedEndpoint;
    if (endpoint.isEmpty) {
      throw const WebSearchException('还没有填写搜索接口地址');
    }
    final uri = Uri.parse(endpoint);
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Authorization': 'Bearer ${config.apiKey.trim()}',
    };
    final Object body = switch (config.provider) {
      SearchProvider.tavily => {
          'api_key': config.apiKey.trim(),
          'query': query,
          'max_results': 5,
          'include_answer': false,
        },
      SearchProvider.bocha => {
          'query': query,
          'count': 6,
          'summary': true,
        },
      SearchProvider.custom => {
          'query': query,
          'count': 5,
        },
    };
    final response = await _client
        .post(uri, headers: headers, body: jsonEncode(body))
        .timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw WebSearchException('搜索失败（HTTP ${response.statusCode}）');
    }
    try {
      return parseSearchResponse(response.body);
    } on FormatException {
      throw const WebSearchException('搜索结果不是合法的 JSON');
    }
  }
}

class PreparedSearchTurn {
  const PreparedSearchTurn({
    required this.messages,
    this.directText,
    this.notice,
    this.queries = const [],
  });

  /// 接下来要发给模型的消息。发生过搜索时，末尾是 tool 结果。
  final List<PromptMessage> messages;

  /// 模型没调用工具、已经直接回答时，用这段正文，不必再请求一次。
  final String? directText;

  /// 给界面的一句说明（搜索词，或降级原因）。
  final String? notice;
  final List<String> queries;
}

/// 最多查一轮：有工具调用就搜完把结果接上；没有就把已生成的正文交回去。
Future<PreparedSearchTurn> prepareWebSearchTurn({
  required SearchConfig config,
  required String baseUrl,
  required String apiKey,
  required String model,
  required List<PromptMessage> messages,
  required double temperature,
  required double topP,
  required int maxTokens,
  required SamplingParams sampling,
  WebSearchClient? search,
  http.Client? httpClient,
}) async {
  final client = httpClient ?? http.Client();
  final ownsClient = httpClient == null;
  try {
    final body = buildChatRequestBody(
      model: model,
      messages: messages,
      stream: false,
      temperature: temperature,
      topP: topP,
      maxTokens: maxTokens,
      sampling: sampling,
      tools: const [kWebSearchTool],
    );
    final uri = Uri.parse('${baseUrl.trim().replaceAll(RegExp(r'/+$'), '')}/chat/completions');
    final response = await client
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $apiKey',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 40));
    if (response.statusCode == 400) {
      throw ToolsUnsupported('这个接口不支持工具调用，这次没有联网');
    }
    if (response.statusCode != 200) {
      throw WebSearchException('模型没有接受搜索工具（HTTP ${response.statusCode}）');
    }
    final CompletionMessage completion;
    try {
      completion = parseChatCompletion(response.body);
    } on FormatException {
      throw const WebSearchException('模型返回的内容无法解析');
    }
    if (!completion.hasTools) {
      return PreparedSearchTurn(
        messages: messages,
        directText: completion.content.trim().isEmpty ? null : completion.content,
      );
    }
    final searcher = search ?? WebSearchClient(client: client);
    final queries = <String>[];
    final next = List<PromptMessage>.of(messages)
      ..add(PromptMessage(
        role: 'assistant',
        content: completion.content,
        toolCalls: [
          for (final call in completion.toolCalls)
            ToolCallRef(
              id: call.id,
              name: call.name,
              arguments: call.arguments,
            ),
        ],
      ));
    for (final call in completion.toolCalls) {
      final query = call.name == 'web_search' ? call.query : null;
      final String result;
      if (query == null) {
        result = '没有提供有效的搜索词。';
      } else {
        queries.add(query);
        result = await _searchText(searcher, config, query);
      }
      next.add(PromptMessage(
        role: 'tool',
        content: result,
        toolCallId: call.id,
      ));
    }
    return PreparedSearchTurn(
      messages: next,
      notice: queries.isEmpty ? null : '已搜索：${queries.join('、')}',
      queries: queries,
    );
  } finally {
    if (ownsClient) client.close();
  }
}
