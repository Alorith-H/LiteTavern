import '../models/chat_message.dart';

/// 按模型汇总的用量（v0.48.0）。模型名为空表示旧消息没记下模型。
class ModelUsageStat {
  final String model;
  final int replies;
  final int promptTokens;
  final int completionTokens;
  final int cachedTokens;
  final bool hasUsage;
  final bool approx;

  const ModelUsageStat({
    required this.model,
    required this.replies,
    required this.promptTokens,
    required this.completionTokens,
    required this.cachedTokens,
    required this.hasUsage,
    required this.approx,
  });

  String get label {
    final name = model.trim();
    return name.isEmpty ? '未记录模型' : name;
  }
}

/// 一段会话的统计结果（v0.42.0）。
class ChatAggregate {
  final int messageCount;
  final int userCount;
  final int assistantCount;
  final int promptTokens;
  final int completionTokens;
  final int cachedTokens;
  final bool hasUsage;
  final bool approx;

  /// 按模型拆开。没有助理回复、也没有用量时为空。
  final List<ModelUsageStat> byModel;

  const ChatAggregate({
    required this.messageCount,
    required this.userCount,
    required this.assistantCount,
    required this.promptTokens,
    required this.completionTokens,
    required this.cachedTokens,
    required this.hasUsage,
    required this.approx,
    this.byModel = const [],
  });

  static const empty = ChatAggregate(
    messageCount: 0,
    userCount: 0,
    assistantCount: 0,
    promptTokens: 0,
    completionTokens: 0,
    cachedTokens: 0,
    hasUsage: false,
    approx: false,
  );
}

/// 会话索引缓存（v0.42.0）。
///
/// 长会话里「搜索对话」「聊天统计」每次都会把全部消息扫一遍：搜索还要
/// 反复 `toLowerCase()`（中文不受影响，但英文长文很贵）。这里按「列表对象 +
/// 条数 + 最后一条时间戳」判断有没有变化，没变就直接复用上次的小写文本与聚合。
class ChatIndexCache {
  ChatIndexCache._();

  static final ChatIndexCache instance = ChatIndexCache._();

  List<ChatMessage>? _owner;
  int _length = -1;
  int _lastTs = -1;
  int _lastLen = -1;
  List<String> _lower = const <String>[];
  ChatAggregate _aggregate = ChatAggregate.empty;

  bool _isSame(List<ChatMessage> messages) {
    if (!identical(_owner, messages)) return false;
    if (_length != messages.length) return false;
    if (messages.isEmpty) return true;
    final last = messages.last;
    return _lastTs == last.timestamp && _lastLen == last.content.length;
  }

  /// 全量小写文本（与 [messages] 下标一一对应），用于搜索。
  List<String> lowerTexts(List<ChatMessage> messages) {
    if (_isSame(messages)) return _lower;
    _rebuild(messages);
    return _lower;
  }

  /// 聊天统计聚合。
  ChatAggregate aggregates(List<ChatMessage> messages) {
    if (_isSame(messages)) return _aggregate;
    _rebuild(messages);
    return _aggregate;
  }

  void _rebuild(List<ChatMessage> messages) {
    final lower = List<String>.filled(messages.length, '');
    var users = 0;
    var assistants = 0;
    var inSum = 0;
    var outSum = 0;
    var cachedSum = 0;
    var hasUsage = false;
    var approx = false;
    final buckets = <String, _ModelAcc>{};
    for (var i = 0; i < messages.length; i++) {
      final m = messages[i];
      lower[i] = m.content.toLowerCase();
      if (m.role == 'user') {
        users++;
      } else if (m.role == 'assistant') {
        assistants++;
      }
      final p = m.promptTokens;
      final c = m.completionTokens;
      final hasRow = p != null && c != null;
      if (m.role == 'assistant' || hasRow) {
        final key = (m.model ?? '').trim();
        final acc = buckets.putIfAbsent(key, _ModelAcc.new);
        if (m.role == 'assistant') acc.replies++;
        if (hasRow) {
          acc.hasUsage = true;
          acc.prompt += p;
          acc.completion += c;
          acc.cached += (m.cachedPromptTokens ?? 0).clamp(0, p);
          if (m.tokensEstimated) acc.approx = true;
        }
      }
      if (!hasRow) continue;
      hasUsage = true;
      inSum += p;
      outSum += c;
      cachedSum += (m.cachedPromptTokens ?? 0).clamp(0, p);
      if (m.tokensEstimated) approx = true;
    }
    final byModel = [
      for (final entry in buckets.entries)
        ModelUsageStat(
          model: entry.key,
          replies: entry.value.replies,
          promptTokens: entry.value.prompt,
          completionTokens: entry.value.completion,
          cachedTokens: entry.value.cached,
          hasUsage: entry.value.hasUsage,
          approx: entry.value.approx,
        ),
    ]..sort((a, b) {
        final byTokens = (b.promptTokens + b.completionTokens)
            .compareTo(a.promptTokens + a.completionTokens);
        if (byTokens != 0) return byTokens;
        final byReplies = b.replies.compareTo(a.replies);
        if (byReplies != 0) return byReplies;
        return a.label.compareTo(b.label);
      });
    _owner = messages;
    _length = messages.length;
    _lastTs = messages.isEmpty ? -1 : messages.last.timestamp;
    _lastLen = messages.isEmpty ? -1 : messages.last.content.length;
    _lower = lower;
    _aggregate = ChatAggregate(
      messageCount: messages.length,
      userCount: users,
      assistantCount: assistants,
      promptTokens: inSum,
      completionTokens: outSum,
      cachedTokens: cachedSum,
      hasUsage: hasUsage,
      approx: approx,
      byModel: byModel,
    );
  }

  /// 会话内容被外部改写（隐藏/删除/导入）时清空。
  void invalidate() {
    _owner = null;
    _length = -1;
    _lastTs = -1;
    _lastLen = -1;
    _lower = const <String>[];
    _aggregate = ChatAggregate.empty;
  }

  /// 测试用：重置（单例状态不能跨用例泄漏）。
  void resetForTest() => invalidate();
}

class _ModelAcc {
  int replies = 0;
  int prompt = 0;
  int completion = 0;
  int cached = 0;
  bool hasUsage = false;
  bool approx = false;
}
