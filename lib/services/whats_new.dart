import '../app_info.dart';
import 'storage.dart';

/// 一次版本更新的说明（用于「更新后显示新功能提示」）。
class WhatsNewEntry {
  final String version;
  final String title;
  final List<String> bullets;

  const WhatsNewEntry({
    required this.version,
    required this.title,
    required this.bullets,
  });
}

/// 最近几次更新的说明。只保留用户能感知的变化，不写内部实现。
const List<WhatsNewEntry> kWhatsNew = <WhatsNewEntry>[
  WhatsNewEntry(
    version: '0.52.0',
    title: '说明更清楚，本地模型更好接',
    bullets: <String>[
      '关于页和隐私说明把数据流向写清楚了：对话存在本机，发消息时才交给你配置的模型。系统云备份不会带走 API Key。',
      '本地 / 局域网模型（比如 Ollama）可以只填地址、不填 Key 就能开聊。',
      '对外名称统一为 LiteTavern。',
    ],
  ),
  WhatsNewEntry(
    version: '0.51.0',
    title: '熟悉的界面回来了',
    bullets: <String>[
      '首页和对话恢复成原来的列表和气泡，不是纸卡。默认还是紫色。',
      '发送框是悬浮的圆角长条，发送键在长条里面。',
      '富文本、高级前端渲染、气泡内 JS 和主题脚本默认都开着。新手引导里可以关掉，关掉会失去大部分视觉效果。',
      '首页可以单独选壁纸，默认是教室；聊天默认背景还是图书馆。也可以自己上传，长按删除。',
      '安装包按手机架构分成三个，官网会自动判断，也可以手动选。',
    ],
  ),
  WhatsNewEntry(
    version: '0.49.0',
    title: '语音、记忆、搜索和图片',
    bullets: <String>[
      '输入栏可以语音输入，用的是手机自己的语音识别。',
      '长期记忆跟角色走。在聊天菜单里打开，能看、能改。摘要仍然只压缩当前这段对话。',
      '设置里可以打开联网搜索。模型不会自己上网，它要查的时候由应用去查。',
      '可以从相册发图片。deepseek-flash 能看到图；文字模型默认只显示、不发送。',
    ],
  ),
  WhatsNewEntry(
    version: '0.48.0',
    title: '备份、回收站和统计',
    bullets: <String>[
      '导出备份可以设密码。不设密码的旧备份照样能恢复。',
      '恢复前会自动留下快照，恢复坏了可以在「备份与恢复」里还原。',
      '删掉的消息进回收站，清空对话和删掉整段聊天也可以还原。',
      '聊天统计会按模型分开算。检查更新可以忽略某一个版本。',
    ],
  ),
  WhatsNewEntry(
    version: '0.47.0',
    title: '对话更好看了',
    bullets: <String>[
      '角色回复里的强调、动作描写、「」台词、列表和代码块现在会分别排开，一眼能看出哪句是说出口的。',
      '回复生成时末尾有个闪烁光标，新消息会轻轻浮现。',
      '不习惯的话可以在「设置 → 外观与显示」里关掉「富文本渲染」和「对话动效」。',
    ],
  ),
  WhatsNewEntry(
    version: '0.46.1',
    title: '界面与创建流程微调',
    bullets: <String>[
      '默认主题色改为紫色；之前没改过颜色的会自动换成紫色。',
      '创建角色卡时的初始变量改在对话里确认，不再单独弹窗。',
    ],
  ),
  WhatsNewEntry(
    version: '0.46.0',
    title: 'AI 创建角色卡更自由',
    bullets: <String>[
      '去掉固定步骤：想怎么聊就怎么聊，AI 一次问一个问题，不再显示「第几步」。',
      '生成前会问你要不要初始变量；说不加，角色卡里就不会有变量。',
    ],
  ),
  WhatsNewEntry(
    version: '0.45.1',
    title: '长按菜单精简',
    bullets: <String>['长按角色卡只显示「编辑角色」和「删除角色」两个按钮，不再显示角色名与分组标题。'],
  ),
  WhatsNewEntry(
    version: '0.45.0',
    title: '角色卡与创建流程更新',
    bullets: <String>[
      '首次进入角色卡市场会先显示第三方内容说明，之后可在设置里回看。',
      'AI 创建角色卡改为六步引导，一次只聊一件事，也可以点快速选项。',
      '生成的角色卡可以带初始变量，在「变量与状态」里查看。',
      '编辑角色页新增「AI 修改」：说一句想怎么改，确认后再写回输入框。',
      '点击对话里的头像可直接进入角色编辑。',
    ],
  ),
  WhatsNewEntry(
    version: '0.44.2',
    title: '小幅更新',
    bullets: <String>['修复若干界面细节，部分文案改为更简洁的表述。'],
  ),
  WhatsNewEntry(
    version: '0.44.1',
    title: '界面细节调整',
    bullets: <String>['新手引导最后一页重新排版，要点分组显示。', '导入角色卡弹窗改为四个入口平铺。'],
  ),
  WhatsNewEntry(
    version: '0.44.0',
    title: '更新下载优化',
    bullets: <String>[
      '下载更新时自动选择较快的下载源。',
      '下载中断后可从断点继续。',
      '下载对话框显示当前来源与速度。',
      '设置 → 帮助与关于 → 更新下载源 可调整策略。',
    ],
  ),
  WhatsNewEntry(
    version: '0.43.1',
    title: '关于页和官网都换了样子',
    bullets: <String>[
      '设置 → 帮助与关于 → 关于：现在能直接点开官网和源码。',
      '官网重新做了一版，手机上看着更舒服。',
      '市场、备份这些地方的说明文字又顺了一遍。',
    ],
  ),
  WhatsNewEntry(
    version: '0.43.0',
    title: '这一版更顺手了',
    bullets: <String>[
      '第一次打开会有更清楚的引导，跟着点就行。',
      '更新后会弹出这种说明，告诉你这次改了什么。',
      '各处的说明文字重新写了一遍，少了很多「功能清单」的味道。',
      '官网已经上线，换手机或者推荐给朋友都方便。',
    ],
  ),
  WhatsNewEntry(
    version: '0.42.0',
    title: '长聊天更快了',
    bullets: <String>[
      '对话特别长时，保存只写新增的部分，不再整份重写。',
      '打开长对话先显示最近 200 条，往上滑继续加载。',
      '搜索和统计会记住结果，不用每次重新算。',
      '导出长图有进度条了，不会再像卡住一样。',
    ],
  ),
];

/// 当前版本对应的说明；没有登记就返回 null。
WhatsNewEntry? whatsNewFor(String version) {
  for (final entry in kWhatsNew) {
    if (entry.version == version) return entry;
  }
  return null;
}

/// 需要提示的更新：上次看过的版本比当前旧，且当前版本有登记说明。
WhatsNewEntry? pendingWhatsNew() {
  final entry = whatsNewFor(kAppVersion);
  if (entry == null) return null;
  if (AppSettings.lastSeenVersion == entry.version) return null;
  return entry;
}

/// 记下已经看过这一版说明。
Future<void> markWhatsNewSeen(String version) =>
    AppSettings.setLastSeenVersion(version);
