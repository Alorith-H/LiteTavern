# 轻酒馆 LiteTavern

> 简洁、克制的 Android AI 角色扮演客户端。兼容 SillyTavern 角色卡与世界书，直连任意 OpenAI 兼容接口。当前版本 **v0.51.0**。

[![Release](https://img.shields.io/github/v/release/Alorith-H/LiteTavern?sort=semver&label=Release)](https://github.com/Alorith-H/LiteTavern/releases)
[![Site](https://img.shields.io/badge/site-alorith--h.github.io-111111)](https://alorith-h.github.io/LiteTavern/)
[![Platform](https://img.shields.io/badge/platform-Android%207.0%2B-3ddc84)](https://alorith-h.github.io/LiteTavern/)
[![Flutter](https://img.shields.io/badge/Flutter-3.x-02569b?logo=flutter&logoColor=white)](https://flutter.dev)
[![Tests](https://img.shields.io/badge/tests-719%20passed-brightgreen)](#开发)
[![License](https://img.shields.io/github/license/Alorith-H/LiteTavern)](LICENSE)

**作者：Alorith** · 问题与建议：[Issues](https://github.com/Alorith-H/LiteTavern/issues)

## 简介

轻酒馆（LiteTavern）是一个 Android 端的 AI 角色扮演客户端：不内嵌模型，填入自己的 API 地址与密钥即可开始。界面走深色极简风，对话、角色和设置都留在这台手机上。

界面恢复为 v0.47.0 的样子：首页仍是列表，对话不是纸卡。默认主题色是紫色 `#9C27B0`。发送框是悬浮的圆角长条（高 44dp，左右各留 32dp），左边加号、中间输入、右边麦克风，发送键在长条里面。

v0.48 / v0.49 补上的这些日常能力也仍然在：

- **加密备份与恢复前快照。** 导出可以设密码；不设密码时仍是普通 zip，旧的未加密备份也能恢复。每次恢复前会在本机留一份快照，用来撤销。
- **消息回收站。** 删除一条、删除这条及以后、清空对话、删除整段聊天，都可以还原。
- **按模型拆开的聊天统计，以及自动更新忽略某一个版本。**
- **语音输入。** 用手机系统语音识别，不需要另一把语音 Key。没有语音朗读。
- **长期记忆。** 事实跟角色（或群）走，可以查看和修改；早期摘要仍然只压缩当前这段对话。
- **可选联网搜索。** 在设置里填写博查、Tavily 或自定义接口。支持工具调用的模型可以请求搜索，由应用去查，模型自己不会打开网页。
- **相册发图。** JPEG、PNG、GIF、WebP。deepseek-flash 能看到图并只回文字；当前的 GLM / Kimi / MiMo 文字预设默认只显示、不发送。没有图像生成。

v0.51.0 还带上了这些：

- **视觉效果默认开启。** 富文本渲染、高级前端渲染、气泡内 JS、主题脚本在未设置时都是开着的。新手引导共 7 步，第 6 步可以选首页壁纸（默认教室），也可以关掉这四项；关掉会失去沉浸感和大部分视觉效果。聊天默认背景仍是图书馆。关掉高级渲染时，界面仍是原来的不透明 v0.47 样子。
- **场景壁纸。** 内置图书馆、教室、咖啡馆、卧室、雨夜街道五个场景。可以从相册上传，长按自己上传的图可删除。
- **按架构下载。** 正式版分成三个安装包。官网会自动判断手机架构（认不出时默认 64 位 ARM），也可以手动选择。旧版本如果只有合并包，会回退下载那个。应用内更新同样优先匹配手机架构，找不到分包再用合并包，不会下错架构。「从 dev 渠道更新」默认关闭。

## 功能

### 对话
- **单人聊天**：与单个角色长期对话，支持重新生成、继续生成、编辑消息、多版本变体切换。
- **群聊**：多个角色同场，按顺序轮转发言，各自人设；单人/群聊以胶囊滑动切换。
- **流式输出**：逐字显示，可在设置里关闭改为整段返回。
- **语音输入**：输入栏麦克风使用手机系统语音识别，不需要额外的语音 Key。
- **图片**：可从相册发送 JPEG / PNG / GIF / WebP。deepseek-flash 能看到图并只回文字；文字模型默认只显示、不发送。
- **长期记忆**：事实跟角色（或群）走，存在本机角色目录里，可以查看和修改。早期摘要仍然只压缩当前这段对话。
- **联网搜索**：在设置里填写博查、Tavily 或自定义接口。支持工具调用的模型可以在这一轮请求搜索，应用再去查，模型自己不会打开网页。
- **消息操作**：对模型隐藏（本地保留、不发给模型）、删除这一条、删除这条及以后，均二次确认。删掉的消息进回收站，可以还原；清空对话和删除整段聊天也一样。
- **对话内搜索**：在这段聊天里搜关键词，点结果直接跳到那条消息。
- **后台生成**：退出会话页不会中断生成，回来自动接管并恢复「停止」按钮；停止即取消请求。

### 提示词与上下文
- **角色卡与世界书**：解析 SillyTavern `chara_card_v2` 卡片（PNG/JSON）与世界书（关键词触发注入）。
- **提示词构建**：系统提示、{{char}} / {{user}} 宏、深度提示、示例对话按配置拼装。
- **上下文管理**：历史条数与 token 预算裁剪、超长自动摘要、真实/估算 token 记账。
- **上下文占用**：输入框上方一行细线提示当前占用百分比，点开可看系统/世界书/摘要/历史的分项。
- **聊天统计**：条数、token、缓存命中和预计花费，并按模型拆开。

### 生成参数
- **预设系统**：多套生成预设，激活的预设对**所有**出网请求（聊天、摘要、建卡）统一生效。
- **真实采样参数**：temperature、top_p、max_tokens；高级设置含 frequency/presence/repetition penalty、top_k、min_p、seed、stop 序列（默认值不会出现在请求里）。

### 建议回复
- 开启后，AI 回复完成会给出 **3 条不同语气/风格**、贴合角色卡与当前剧情的**你可发送的话**，点选即作为你的消息发出；也可随时 ✨ 换一批。

### 角色卡市场
- 内置 [Chub.ai](https://chub.ai) 搜索：关键词、排序（相关/热门/新上架/趋势/随机/名称）、标签（可选可输入，最多 8 个）、排除标签、语言、token 长度、最少标签数、图片/Lore/表情等高级筛选。
- 列表同时展示**原文与译文**，单卡可按需翻译；NSFW 卡片带明确标记。
- 一键下载并导入，下载过程显示进度。

### 翻译
- 翻译源按顺序自动尝试：**必应（Azure Key）→ 本地 LibreTranslate → 必应网页版 → MyMemory → Google**，都失败时才报出**预计消耗 token**，由你确认是否改用自己配置的模型翻译。
- 在 设置 → 翻译 里填入 Azure 翻译 Key（免费层每月 200 万字符）即可用最稳的必应引擎；也可以填自己电脑上跑的 **LibreTranslate** 地址（免费、不限额度，手机与电脑连同一个 WiFi）；都不填则用免 Key 的公共免费源。
- 角色编辑页可整卡翻译（原文/译文对照、一键应用、可恢复原文）。

### 其他
- 角色卡导入/导出、从链接下载角色卡、聊天记录导出。
- **应用内自动更新**：启动后每 24 小时静默检查一次新版，设置 → 帮助与关于里也能手动「检查更新」；可以忽略某一个版本，更新的版本仍会提醒。更新会优先下载与手机架构匹配的分包，没有分包时才用合并包，不会下错架构。设置里可打开「从 dev 渠道更新」（默认关闭），才会检查预发布版。下载带进度、可直接交给系统安装器覆盖升级，聊天记录与角色卡保留。
- **整库备份**：设置里导出一个文件，可选密码。不设密码时仍是普通 zip，以前的未加密备份也能恢复。恢复前会在本机自动留一份快照，用来撤销。
- 深色主题、可调字号、快捷回复、命中率统计。

## 下载

官网：[alorith-h.github.io/LiteTavern](https://alorith-h.github.io/LiteTavern/)。安装包按手机架构分成三个，官网会自动判断，也可以手动选择。也可以在 [Releases](https://github.com/Alorith-H/LiteTavern/releases) 下载：

- `LiteTavern-0.51.0-arm64-v8a.apk`：64 位 ARM（绝大多数手机）
- `LiteTavern-0.51.0-armeabi-v7a.apk`：32 位 ARM
- `LiteTavern-0.51.0-x86_64.apk`：64 位 x86（模拟器等）

旧的正式版如果只有一个 `app-release.apk`，官网和应用内更新会回退下载那个。

- 系统要求：Android 7.0（API 24）及以上。
- 若提示「未知来源」或「禁止安装未知应用」，到系统设置里允许 LiteTavern / 轻酒馆安装即可。小米 / HyperOS、OPPO / ColorOS、vivo、华为有时会把这个开关放在「应用 → 特殊权限」或安全中心里，一次授权即可。
- 请下载与手机架构匹配的安装包（官网会自动判断，也可手动选）。装错架构会提示解析失败或无法安装。
- 升级安装不会覆盖本地角色与聊天记录（同签名）。从 v0.47.0 的合并包升级到按架构分包的正式版时，请选对架构；应用内更新会优先下匹配的包。
- 装过一次之后，新版本可以直接在应用里「检查更新」下载安装，不用再来这里手动下。

## 快速开始

1. 安装后首次启动，填写 **API Base URL**（如 `https://api.openai.com/v1` 或任意兼容网关）、**API Key**、**模型名**，点「测试连接」。
2. 导入一张角色卡：主页右下「导入」→ 从文件选择，或直接进「角色卡市场」下载。
3. 进入角色开始聊天；长按消息可编辑/重新生成/切变体。

> 本 App 不提供、不代理任何模型服务，所有请求由你的设备直连你配置的接口。

数据默认留在本机。发送消息、使用角色卡市场、翻译、联网搜索或检查更新时，内容才会按你的配置发到对应服务。应用本身不做统计上报。详见[隐私说明](https://alorith-h.github.io/LiteTavern/privacy.html)。

## 技术栈

- Flutter 3.x / Dart 3，Material 3，零三方 UI 框架
- 状态与存储：`SharedPreferences` + 本地文件（角色卡、头像、聊天记录）
- 网络：`http`，SSE 流式解析，30s 超时与 50MB 下载上限
- 无代码生成、无状态管理库，纯 `StatefulWidget` + 服务层单例

## 开发

```bash
flutter pub get
flutter analyze          # 期望：No issues found!
flutter test             # 期望：713 tests passed
flutter build apk --release
```

产物：`build/app/outputs/flutter-apk/app-release.apk`

国内网络可先设置镜像再构建：

```bash
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
```

### 目录结构

```
lib/
├── main.dart                 入口、主题
├── app_info.dart             版本号常量（与 pubspec 同步，version_test 校验）
├── models/                   角色卡、消息、群聊、世界书、译文
├── screens/                  主页、聊天、设置、编辑、群聊、市场、创建器、引导
├── services/                 存储、API、提示词、世界书、摘要、生成管理、
│                             市场、翻译、导出、token 估算等
└── widgets/                  通用组件、分段胶囊、建议回复条
test/                         单元 + Widget 测试（53 个文件，719 例）
```

## 已知边界

- 后台生成依赖进程存活：进程被系统杀死时进行中的请求会丢失（已落库的内容不受影响）。
- 建议回复是概率性生成，语气与贴合度取决于所用模型。
- 免费翻译额度有限（约 5k 字符/天），超出后会走模型报价流程。
- 角色卡市场数据来自 Chub.ai，卡片与图片版权归原作者所有。
- 加密备份的密码只存在你自己那边，忘记了无法找回。本机的恢复前快照不加密，也不会被分享出去。
- 回收站保留约 30 天。删除角色或整个群聊仍然是直接删除。
- 没有语音朗读，也没有图像生成。deepseek-flash 只能看图、只回文字。

## 致谢

- [SillyTavern](https://github.com/SillyTavern/SillyTavern)：角色卡与世界书格式的事实标准。
- [Chub.ai](https://chub.ai)：公开角色卡数据来源。
- [MyMemory](https://mymemory.translated.net)：免费翻译接口。

## License

[MIT](LICENSE) © Alorith
