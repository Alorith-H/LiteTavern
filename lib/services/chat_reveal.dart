import '../models/chat_message.dart';

/// 进入聊天时消息列表的「隐藏 → 收敛到底 → 再显示」判定。
///
/// 这些函数只做纯判断，方便单测；真正的跳转 / 定时器仍在 ChatScreen 里。

/// 本轮收敛完成后，是否可以把列表标记为「已定位」并显示。
///
/// 空列表 + 仍在读盘时不能锁定：文件消息稍后到达还要再跑一轮收敛。
bool canLockInitialLocate({required bool hasMessages, required bool loading}) =>
    hasMessages || !loading;

/// 读盘结果 setState 后，是否需要重新隐藏列表并重启初始收敛。
///
/// 列表已经显示在底部且文件内容与快照一致时保持原状，避免可见列表被
/// 藏起来再出现；内容变了则必须以新内容重新收敛后再显示。
bool shouldRestartInitialReveal({
  required bool revealed,
  required bool contentChanged,
}) => !revealed || contentChanged;

/// 两份消息列表在「显示身份」上是否不同。
///
/// ChatMessage 没有实现 `==`，这里只比较会影响气泡内容 / 定位的字段：
/// 条数、时间戳、角色、正文、群聊发言者。图片、变体等字段的变更最终也会
/// 反映到 content / senderId；快照与文件列表的首轮替换用这组字段足够。
bool chatMessageListsDiffer(
  List<ChatMessage> previous,
  List<ChatMessage> next,
) {
  if (identical(previous, next)) return false;
  if (previous.length != next.length) return true;
  for (var i = 0; i < previous.length; i++) {
    final a = previous[i];
    final b = next[i];
    if (a.timestamp != b.timestamp ||
        a.role != b.role ||
        a.content != b.content ||
        a.senderId != b.senderId) {
      return true;
    }
  }
  return false;
}
