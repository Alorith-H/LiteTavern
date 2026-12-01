import '../models/chat_message.dart';

/// 进入聊天时消息列表的「隐藏 → 收敛到底 → 再显示」判定。
///
/// 这些函数只做纯判断，方便单测；真正的跳转 / 定时器仍在 ChatScreen 里。

/// 判定「用户本来就停在底部」时允许的跟随余量（dp）。
const double kVisitAtBottomSlack = 120;

/// 用上次保存的布局计算 `ScrollController.initialScrollOffset`。
///
/// 上次在底部 [kVisitAtBottomSlack] 以内就钉到 `maxScrollExtent`，让再次
/// 进入时第一帧就在底部；否则恢复用户上次停下的位置。结果不会为负。
double visitInitialScrollOffset({
  required double maxScrollExtent,
  required double pixels,
  double slack = kVisitAtBottomSlack,
}) {
  final max = maxScrollExtent > 0 ? maxScrollExtent : 0.0;
  final savedPixels = pixels > 0 ? pixels : 0.0;
  if (savedPixels >= max - slack) return max;
  return savedPixels;
}

/// 把想要的滚动位置夹进 `[0, maxScrollExtent]`。
///
/// max 为 0（或还没有真实布局时的负数）一律回到 0。
double clampScrollOffset(double desired, double maxScrollExtent) {
  if (maxScrollExtent <= 0 || desired <= 0) return 0;
  if (desired >= maxScrollExtent) return maxScrollExtent;
  return desired;
}

/// 本轮收敛完成后，是否可以把列表标记为「已定位」并显示。
///
/// 空列表 + 仍在读盘时不能锁定：文件消息稍后到达还要再跑一轮收敛。
bool canLockInitialLocate({required bool hasMessages, required bool loading}) =>
    hasMessages || !loading;

/// 首次打开（没有非空快照）时是否要先藏起列表，等 maxScrollExtent
/// 收敛到底后再显示。
///
/// 有上回快照时列表必须第一帧就可见，不能因为收敛还没跑完而藏起来。
bool shouldHideListOnOpen({required bool hasNonemptySnapshot}) =>
    !hasNonemptySnapshot;

/// 读盘 / 文件消息到达时是否还要把列表藏回去。
///
/// 已经显示过的列表永远不再隐藏，只允许可见状态下继续收敛。
bool shouldHideListForReload({required bool revealed}) => !revealed;

/// 读盘结果 setState 后，是否需要重新跑一轮 locate / settle。
///
/// 注意：这里只表示「要再定位」，不表示「要隐藏列表」；隐藏由
/// [shouldHideListOnOpen] / [shouldHideListForReload] 单独决定。列表已经
/// 显示在底部且文件内容与快照一致时保持原状，不再重启收敛；未显示或
/// 内容变了则必须以新内容重新收敛。
bool shouldRestartInitialReveal({
  required bool revealed,
  required bool contentChanged,
}) => !revealed || contentChanged;

/// 消息列表是否已经可以揭开（从透明变可见）。
///
/// 必须同时满足四件事，任何一件没完成都继续透明：
/// - 初始收敛已锁定（[initialLocated]）；
/// - 主题 / 背景已解析（[themeResolved]），否则第二 / 第一次进入会先用
///   默认浅色 Flutter 壳画一帧亮气泡；
/// - 需要图片的 HTML 气泡已经出图或已失败（[htmlSettled]），避免先画
///   Flutter 占位再换成主题图；
/// - 用户本来在底部（[followBottom]）时，列表已经真的在 maxScrollExtent
///   （[atBottom]），保证最后一条（例如「继续」）在键盘弹起前的同一屏。
bool canRevealMessageList({
  required bool initialLocated,
  required bool themeResolved,
  required bool htmlSettled,
  required bool followBottom,
  required bool atBottom,
}) {
  if (!initialLocated || !themeResolved || !htmlSettled) return false;
  if (followBottom && !atBottom) return false;
  return true;
}

/// 键盘占用的底部高度：只用于给列表 / 输入栏让位，背景层保持整窗。
///
/// 输入法 inset 可能为负（测试 / 异常平台值），这里夹到 0。
double keyboardBottomInset(double viewInsetsBottom) =>
    viewInsetsBottom > 0 ? viewInsetsBottom : 0;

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
