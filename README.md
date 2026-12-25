# 耳译AI · LiveInterpreter

<p align="center">
  <img src="docs/app-icon.png" width="112" alt="耳译AI 图标">
</p>

<p align="center">
  <b>把正在播放的外语，实时译成中文送进耳朵里。</b><br>
  采集其他 App 的系统音频 → 端侧流式转写 → 端侧翻译 → 中文语音播报，原声自动压低。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/平台-iOS%2027%2B-0E8B8C?style=flat-square" alt="iOS 27+">
  <img src="https://img.shields.io/badge/版本-V0.2.3-4B50E6?style=flat-square" alt="V0.2.3">
  <img src="https://img.shields.io/badge/处理-全程端侧-1F2937?style=flat-square" alt="On-device">
  <img src="https://img.shields.io/badge/构建-Codemagic-05C3DD?style=flat-square" alt="Codemagic">
</p>

> 戴着 AirPods 看外语视频、听播客或网课：不用盯着屏幕读字幕，译文会按句插进耳朵里，原声自动压低，播完恢复。支持**桌面小组件**、**灵动岛**与**锁屏实时活动**三种查看方式。

---

## 功能特性

- **系统音频采集**：iOS 27 的 `SCContentSharingPicker` + `SCStream`，直接采集其他 App 正在播放的声音，不录麦克风、不用 Broadcast 扩展。
- **端侧转写与翻译**：`SpeechAnalyzer` 流式转写 + Apple Translation 本地翻译，音频与文字不离开设备，无账号、无 API 费用。
- **多源语言**：英语 / 日语 / 韩语 → 简体中文；语言包在「语言」页按需下载，可提前准备。
- **源语言自动识别**：语言页源语言区顶部新增「自动识别」开关，自动检测中 / 英 / 日 / 韩四种语言；外语自动译成中文，中文直接显示原文（不复读播报）。关闭开关仍可手动选择单一源语言。
- **对话模式**：底部导航新增「对话」，两位使用者各戴一只 AirPods，面对面双向同传——你戴右耳只听到中文译文、对方戴左耳只听到外语译文；自动检测中 / 英 / 日 / 韩，物理分左右声道（数据层写入单声道，任何耳机路由都可靠）。
- **音色与语速设置**：女声一档、播报语速 X0.8 / X1.0 / X1.25 / X1.5、英文播报口音 美式 / 英式，支持试听。中文译文改为**端侧离线神经网络音色**（sherpa-onnx VITS）：女声「小雅」（22.05 kHz，自然年轻的女声），不再依赖系统普通话语音或女声降调；模型随包内置、压缩后约 21 MB，全程不联网。英文内容仍用系统英文语音按口音播报。播报时压低原声（`.duckOthers`），播完自动恢复。
- **桌面实时字幕小组件**：小 / 中 / 大三种尺寸，显示最新原文与译文；右上角圆点标示状态（**未开始灰 / 同传中绿 / 已暂停红**）；**浅色、深色模式自动适配**，背景使用品牌渐变。
- **画中画场景支持**：视频切到画中画后继续采集与翻译；系统在画中画切换时停掉采集流会自动重建，桌面小组件在后台持续刷新。
- **灵动岛 & 锁屏**：紧凑区显示译文片段，展开态显示原文 / 译文并提供暂停、继续、结束按钮。
- **延迟诊断**：每句记录「定稿 → 译文 → 开始播报 → 播完」四个时间点，支持查看与导出 CSV。
- **应用内检测更新**：读取 GitHub Releases 与当前版本比较，有新版本时提示并跳转。

## 界面预览

**桌面小组件（浅色 / 深色）**

![桌面小组件：浅色与深色模式](docs/widget-preview.png)

**App 图标（浅色 / 深色 / 着色）**

![耳译AI App 图标](docs/app-icon-preview.png)

## 三种查看方式

| 入口 | 显示内容 | 操作 |
| --- | --- | --- |
| 桌面小组件 | 最新 1 句（小）/ 最近 2 句（中）/ 最近 4 句（大） | 长按桌面添加，只读展示 |
| 灵动岛 / 锁屏 | 当前原文与译文 | 暂停 / 继续 / 结束 |
| App 首页 | 实时字幕列表（最新 8 句） | 开始 / 暂停 / 继续 / 结束 |

## 安装

从 [Releases](https://github.com/JadenX82/LiveInterpreter/releases) 下载最新安装包 `LiveInterpreter-unsigned.ipa`。

> **未签名包说明**：安装包没有签名，不能直接安装，需要用你自己的 Apple ID 重签。
> - 免费 Apple ID：用 Windows 上的 Sideloadly 重签安装，证书 7 天过期需重签；免费账号不支持 App Group，桌面小组件改为从主 App 的本机回环桥（`127.0.0.1`）读取状态与字幕，**同传进行中的状态、暂停 / 继续、最新字幕与结束后的最后 4 句都能正常显示**，不需要 App Group。
> - 付费开发者账号（$99/年）：用 AltStore / Xcode 自签，或用 TestFlight 分发；App Group（`group.com.example.liveinterpreter`）作为回环桥不可达时的额外兜底，可保留不删。

**首次使用**：到「语言」页为需要的源语言下载语言包 → 回「首页」点「开始同传」→ 允许语音识别 → 在系统共享面板选「整个屏幕」→ 切到要听的 App。看视频时可将视频切到画中画，耳译AI 在后台继续同传。之后长按桌面 → 添加小组件 → 搜索「耳译AI」，即可实时查看译文。

## 工作原理

```text
其他 App 的声音
   │  ScreenCaptureKit（SCContentSharingPicker → SCStream，48 kHz 单声道）
   ▼
SpeechAnalyzer / SpeechTranscriber（端侧流式转写，系统断句）
   │  定稿句子进入翻译队列
   ▼
Translation framework（端侧翻译 → 简体中文）
   ├─► AVAudioSession(.playback, .spokenAudio, [.mixWithOthers, .duckOthers])
   │      ├─ 中文译文：sherpa-onnx 端侧神经网络 TTS（女声模型，离线合成）→ AVAudioPlayer 按句播报
   │      └─ 英文内容 / 回退：AVSpeechSynthesizer 按句播报
   │      发声时压低原声，播完自动恢复
   ├─► ActivityKit（灵动岛 / 锁屏实时活动，含最近 4 句字幕与心跳）
   ├─► 本机回环桥 127.0.0.1:53147 → WidgetKit 桌面小组件读取状态 / 字幕（浅色 / 深色）
   └─► App Group 字幕快照 + 小组件本地缓存 → 回环桥不可达时兜底
```

## 项目结构

```text
LiveInterpreter/
├── LiveInterpreter/                 # 主 App
│   ├── App/                         # 入口、底部导航、首页 / 对话 / 语言 / 我的 / 关于、编排层
│   ├── Capture/                     # ScreenCaptureKit 系统音频采集
│   ├── Conversation/                # 对话模式：麦克风采集、多语言转写、双向翻译、分声道播报
│   ├── Speech/                      # 流式转写、本地翻译、播报与音色
│   ├── LiveActivity/                # 灵动岛 / 锁屏实时活动控制
│   ├── Diagnostics/                 # 延迟诊断与 CSV 导出
│   └── Assets.xcassets/             # App 图标（浅色 / 深色 / 着色）与品牌图
├── LiveInterpreterWidget/           # Widget 扩展：实时活动 + 桌面字幕小组件
├── Shared/                          # App 与扩展共享：语言、实时活动属性、控制通道、字幕快照
├── Models/NeuralVoices/             # 离线音色模型（云端构建时下载，以文件夹资源打进 App）
├── Vendor/                          # sherpa-onnx iOS 框架（云端构建时下载，不入库）
├── docs/                            # 预览图
├── project.yml                      # XcodeGen 工程定义
├── codemagic.yaml                   # 云端编译（未签名 ipa）
├── CHANGELOG.md                     # 更新日志
└── README.md
```

## 模块一览

| 模块 | 文件 | 说明 |
| --- | --- | --- |
| 采集 | `Capture/SystemAudioCapture.swift` | `SCContentFilter` → `SCStream`，`excludesCurrentProcessAudio = true` 避免回环；`copyPCMData(fromRange:into:)` 转 `AVAudioPCMBuffer` |
| 转写 | `Speech/TranscriptionEngine.swift` | `SpeechAnalyzer` + `SpeechTranscriber`，按源语言解析区域；`.volatileResults` 用于实时字幕 |
| 翻译 | `Speech/TranslationEngine.swift` | `TranslationSession(installedSource:target:preferredStrategy: .lowLatency)` |
| 播报 | `Speech/SpeechPlayer.swift`、`Speech/VoiceOptions.swift` | 队列上限 2 句；中文优先走神经网络音色，英文 / 失败回退系统语音；女声一档、语速 X0.8 / X1.0 / X1.25 / X1.5、英文口音 美式 / 英式；过滤趣味语音与 Siri 语音；语音映射做进程内缓存与后台预热 |
| 神经网络音色 | `Speech/NeuralVoice.swift`、`Support/LiveInterpreter-Bridging-Header.h` | 桥接 sherpa-onnx C API（v2.0.4，动态框架内嵌 onnxruntime）；后台串行队列加载 `NeuralVoices/female`（小雅 int8，22.05 kHz，约 21 MB）并合成 WAV（单声道或指定声道）；启动 / 切换音色时后台预热；失败回退系统语音 |
| 编排 | `App/Interpreter.swift` | 采集 → 转写 → 翻译 → 实时活动 / 小组件快照 → 播报；暂停 / 继续 / 结束与错误收敛；源语言自动识别时并行多语言转写 + 字符特征仲裁、中文只显字幕不播报 |
| 对话模式 | `Conversation/`（`MicrophoneCapture`、`ConversationTranscriber`、`ConversationTranslator`、`ConversationSpeaker`、`ConversationController`、`ConversationLanguage`） | 麦克风采集（AVAudioEngine）→ 并行多语言转写 + 语言检测 → 双向翻译 → 物理分声道播报（中文右耳、外语左耳）；中文用神经网络音色、外语用系统语音写 PCM 后包 WAV |
| 采集 | `Capture/SystemAudioCapture.swift` | ScreenCaptureKit 音频采集；记住最近一次过滤器，系统停流（画中画 / 源 App 上下文变化）时自动重建最多 3 次；用户主动停止按正常结束处理 |
| 桌面小组件 | `LiveInterpreterWidget/SubtitleWidget.swift` | 小 / 中 / 大三种尺寸；优先从主 App 本机回环桥读取状态、最近 4 句字幕与更新时间，失败时回落 App Group 快照与小组件本地缓存；状态圆点灰 / 绿 / 红；浅色、深色自适应 |
| 字幕快照 | `Shared/SubtitleSnapshot.swift`、`Shared/SubtitleBridge.swift`、`App/WidgetSnapshotPublisher.swift`、`App/WidgetSnapshotServer.swift` | 主 App 通过 `NWListener` 在 `127.0.0.1:53147` 提供 `GET /snapshot`（失败自动重试、回到前台重启监听），小组件读取（超时自动重试一次）并缓存到自身沙箱；同时保留 App Group 快照兜底；写快照后按 0.3 秒同步节流调用 `WidgetCenter.reloadTimelines`；小组件端 1 秒自轮询防止后台刷新卡住 |
| 实时活动 | `LiveInterpreterWidget/TranslationLiveActivity.swift`、`LiveActivity/LiveActivityController.swift` | 灵动岛展开态、紧凑态、最小态与锁屏卡片；状态含当前句、最近 4 句与时间戳；按钮通过 `LiveActivityIntent` + `NotificationCenter` 通知主 App |
| 导航 | `App/RootView.swift` | 系统默认 Liquid Glass `TabView`：首页 / 对话 / 语言 / 我的；`Interpreter` 放在根视图，切 Tab 不中断同传；四页统一小标题导航栏样式 |
| 页面 | `App/HomeView.swift`、`App/ConversationView.swift`、`App/LanguageView.swift`、`App/ProfileView.swift`、`App/AboutView.swift` | 首页（状态、控制、音色、字幕）；对话（双向同传，顶部语言标签、左右气泡、中央麦克风按钮）；语言页（自动识别开关 + 源语言 + 语言包状态与下载）；我的（设备与版本、检测更新、关于、诊断）；关于 |
| 更新检测 | `App/UpdateChecker.swift`、`App/AppInfo.swift` | 读取 `releases/latest`，语义比较版本；展示用 `AppReleaseVersion`（当前 `0.2.3`） |
| 诊断 | `Diagnostics/DiagnosticsStore.swift`、`DiagnosticsView.swift` | 最近 20 句的四段时间戳、丢句计数、CSV 导出 |

## 从源码构建

```bash
brew install xcodegen
cd LiveInterpreter
xcodegen generate
open LiveInterpreter.xcodeproj
```

1. 在 Xcode 里为 `LiveInterpreter` 与 `LiveInterpreterWidget` 选择同一个 Team。
2. 如需改 Bundle ID：修改 `project.yml` 里的 `com.example.liveinterpreter` / `com.example.liveinterpreter.widget`，并同步两个 entitlements 文件中的 App Group。
3. 选择 iPhone 真机（iOS 27）运行。灵动岛需要 iPhone 14 Pro 及以上，其他机型使用锁屏实时活动；桌面小组件所有支持机型可用。
4. 本地编译前需先准备离线音色依赖：`Vendor/SherpaOnnxC.xcframework` 与 `Models/NeuralVoices/female`（`codemagic.yaml` 里的「Fetch offline voice framework and TTS models」步骤会自动下载并摆放；本机可参照该步骤手动执行后再 `xcodegen generate`）。

**没有 Mac**：仓库使用 Codemagic（`codemagic.yaml`）在 Xcode 27.3 / iOS 27.3 SDK 上以 Release 配置编译，产出未签名 `out/LiveInterpreter-unsigned.ipa`。也可以在 GitHub 上配置 macOS runner 执行同样的 `xcodegen generate` + `xcodebuild … CODE_SIGNING_ALLOWED=NO`。

## 已知限制

- 仅支持 **iOS 27.0 及以上**、iPhone。
- 受 DRM 保护的内容（Apple Music、Netflix 等）无法采集；Zoom、Teams 等通话类 App 可能返回静音数据。
- 译文固定为简体中文；播报语速提供 X0.8 / X1.0 / X1.25 / X1.5 四档，尚未按原句时长自适应。
- 中文神经网络音色模型随包内置、已压缩，安装包约 27 MB（安装后约 30 MB）；模型来自 sherpa-onnx 社区发布，小雅数据集标注仅限个人非商业使用，请仅作个人自用。
- 中文译文在模型缺失 / 加载失败时回退系统语音；英文内容始终使用系统英文语音，英文口音仅在播报内容以英文为主时生效。
- 对话模式依赖麦克风采集，中 / 日共享汉字时自动检测可能偶发混淆；麦克风采集接口（`installTap`）在 iOS 27 已标记弃用，后续版本可能需迁移。
- 首次加载模型约 0.5～1 秒（启动与切换音色时后台预热）；单句合成在手机上仍快于实时，按句播报。
- 桌面小组件刷新由 WidgetKit 调度，系统可能合并或延后刷新；App 被强制退出后，本机回环桥停止，心跳也停止，小组件会在约 3 分钟后把会话显示为「已结束」，期间显示最近一次缓存到的字幕。
- 视频切到画中画时，主 App 依靠 `audio` 与 `screen-capture` 后台模式继续同传；若系统停掉采集流，会自动用最近一次过滤器重建（最多 3 次）。
- 同传进行中的小组件状态与字幕来自主 App 的本机回环桥（不依赖 App Group，也不依赖 ActivityKit）；App Group 与小组件本地缓存仅作回环桥不可达时的兜底。
- 实时活动约 8 小时上限；锁屏直接显示译文，尚无隐藏开关。
- 应用内「检测更新」只提示并跳转 GitHub Releases，不自动下载安装。

## 版本记录

当前版本 **V0.2.3**，完整记录见 [CHANGELOG.md](CHANGELOG.md)：

- **V0.2.3** — 修复自动识别无法播报（每语言独立分析通道 + 置信度过滤）；四页导航栏统一小标题；语速删 X1.2、增 X1.5；修复对话语言下拉错位、音色页返回按钮错位；小组件字幕提速（自轮询 1 秒）
- **V0.2.0** — 新增「对话」模式（双向同传、左右分声道）；源语言「自动识别」（中英日韩，手动选择保留）；仅保留女声模型并压缩（包体约 27 MB）；修复对话分耳、小组件字幕卡住、画中画播报无声等；语速新增 X1.25；统一四页导航栏样式
- **V0.1.6** — 中文播报改用端侧神经网络音色（sherpa-onnx VITS）：女声「小雅」更自然，男声为原生男声、不再由女声降调；音色页试听与播报同步，模型缺失回退系统语音；安装包约 134 MB
- **V0.1.5** — 画中画场景适配：采集流系统停流自动重建、回环桥失败重连与前台重启、小组件读取重试与 ATS 例外
- **V0.1.4** — 桌面小组件改从主 App 本机回环桥读取状态与实时字幕，修复一直显示「未开始」；补齐扩展 `NSSupportsLiveActivities` 与回环网络配置
- **V0.1.3** — 男声合成音高由 0.78 下调至 0.58，减少女声感
- **V0.1.2** — 音色页改版为「音色与语速」：女声 / 男声、三档播报语速、英文播报口音（美式 / 英式）
- **V0.1.1** — 音色精简为标准女声 / 标准男声、小组件状态与字幕改由实时活动同步、状态圆点灰 / 绿 / 红、60 秒心跳
- **V0.1.0** — 桌面实时字幕小组件（浅色 / 深色）、播报状态与采集竞态修复、工程与文档整理
- **V0.0.3** — 液态玻璃底部导航、语言页、我的、音色修复
- **V0.0.2** — 界面改版、日语 / 韩语、4 档音色、三套图标
- **V0.0.1** — 首个可测试构建

## 反馈

- 问题与建议：[GitHub Issues](https://github.com/JadenX82/LiveInterpreter/issues)
- 更新日志：[CHANGELOG.md](CHANGELOG.md)
- 发布页：[Releases](https://github.com/JadenX82/LiveInterpreter/releases)
