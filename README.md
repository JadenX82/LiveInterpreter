# 即听同传 · LiveInterpreter

<p align="center">
  <img src="docs/app-icon.png" width="112" alt="即听同传 图标">
</p>

<p align="center">
  <b>把正在播放的外语，实时译成中文送进耳朵里。</b><br>
  采集其他 App 的系统音频 → 端侧流式转写 → 端侧翻译 → 中文语音播报，原声自动压低。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/平台-iOS%2027%2B-0E8B8C?style=flat-square" alt="iOS 27+">
  <img src="https://img.shields.io/badge/版本-V0.3.1-4B50E6?style=flat-square" alt="V0.3.1">
  <img src="https://img.shields.io/badge/处理-全程端侧-1F2937?style=flat-square" alt="On-device">
  <img src="https://img.shields.io/badge/构建-Codemagic-05C3DD?style=flat-square" alt="Codemagic">
</p>

> 戴着 AirPods 看外语视频、听播客或网课：不用盯着屏幕读字幕，译文会按句插进耳朵里，原声自动压低，播完恢复。支持**灵动岛与锁屏实时活动**查看翻译状态。

---

## 功能特性

- **系统音频采集**：iOS 27 的 `SCContentSharingPicker` + `SCStream`，直接采集其他 App 正在播放的声音，不录麦克风、不用 Broadcast 扩展。
- **端侧转写与翻译**：`SpeechAnalyzer` 流式转写 + Apple Translation 本地翻译，音频与文字不离开设备，无账号、无 API 费用。
- **多源语言**：英语 / 日语 / 韩语 → 简体中文，源语言可选「自动识别」自动区分英 / 日 / 韩；语言包在「语言」页按需下载、随时删除，可提前准备。
- **对话模式**：底部导航新增「对话」，两位使用者各戴一只 AirPods，面对面双向同传——默认你戴右耳听到中文译文、对方戴左耳听到外语译文；可在顶部下拉菜单切换双方语言与方向；自动检测中 / 英 / 日 / 韩，物理分左右声道（数据层写入单声道，任何耳机路由都可靠）。
- **音色与语速设置**：女声一档、播报语速 X0.8 / X1.0 / X1.25 / X1.5、英文播报口音 美式 / 英式，支持试听。中文译文改为**端侧离线神经网络音色**（sherpa-onnx VITS）：女声「小雅」（22.05 kHz，自然年轻的女声），不再依赖系统普通话语音或女声降调；模型随包内置、压缩后约 21 MB，全程不联网。英文内容仍用系统英文语音按口音播报。播报时压低原声（`.duckOthers`），播完自动恢复。
- **沉浸式翻译（画中画实时字幕）**：只采集音视频正在播放的声音，端侧转写 + 翻译后以系统**画中画浮窗**悬浮在其他 App 之上，同时显示原文与译文。上方原文 3 行、下方译文 4 行，从左上角逐词显现、写满自动换行，满行后整行整体上滚；支持显示原文开关、深色 / 浅色主题与三档字号；「快捷开启」一键拉起浮窗并弹出系统共享面板。
- **灵动岛与锁屏实时活动**：同声传译、对话翻译、沉浸式翻译进行时，灵动岛（紧凑 / 展开 / 最小）与锁屏同步显示「功能 + 状态 + 语言方向 + 计时」；同传支持暂停 / 继续，三个功能均可直接结束。只显示状态，不显示字幕。
- **画中画场景支持**：视频切到画中画后继续采集与翻译；系统在画中画切换时停掉采集流会自动重建，灵动岛状态在后台持续同步。
- **延迟诊断**：每句记录「定稿 → 译文 → 开始播报 → 播完」四个时间点，支持查看与导出 CSV。
- **应用内检测更新**：读取 GitHub Releases 与当前版本比较，有新版本时提示并跳转。

## 界面预览

**App 图标（浅色 / 深色 / 着色）**

![即听同传 App 图标](docs/app-icon-preview.png)

## 查看翻译状态

| 入口 | 显示内容 | 操作 |
| --- | --- | --- |
| 灵动岛 / 锁屏实时活动 | 当前功能、运行 / 已暂停、语言方向、计时 | 暂停 / 继续（同传）、结束（全部功能） |
| App 页面 | 实时字幕与历史记录 | 开始 / 暂停 / 继续 / 结束 |

## 安装

从 [Releases](https://github.com/JadenX82/LiveInterpreter/releases) 下载最新安装包 `LiveInterpreter-unsigned.ipa`。

> **未签名包说明**：安装包没有签名，不能直接安装，需要用你自己的 Apple ID 重签。
> - 免费 Apple ID：用 Windows 上的 Sideloadly 重签安装，证书 7 天过期需重签；实时活动（灵动岛 / 锁屏）由 `ActivityKit` 提供，不需要 App Group 等额外能力。
> - 付费开发者账号（$99/年）：用 AltStore / Xcode 自签，或用 TestFlight 分发。

**首次使用**：到「语言」页为需要的源语言下载语言包 → 回「首页」点「开始同传」→ 允许语音识别 → 在系统共享面板选「整个屏幕」→ 切到要听的 App。看视频时可将视频切到画中画，即听同传在后台继续同传；灵动岛与锁屏会显示当前翻译状态。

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
   └─► ActivityKit 实时活动 → 灵动岛 / 锁屏显示状态（功能、翻译中 / 已暂停、语言方向、计时）
```

## 项目结构

```text
LiveInterpreter/
├── LiveInterpreter/                 # 主 App
│   ├── App/                         # 入口、底部导航、首页 / 对话 / 语言 / 我的 / 关于、编排层
│   ├── Capture/                     # ScreenCaptureKit 系统音频采集
│   ├── Conversation/                # 对话模式：麦克风采集、多语言转写、双向翻译、分声道播报
│   ├── Speech/                      # 流式转写、本地翻译、播报与音色
│   ├── Diagnostics/                 # 延迟诊断与 CSV 导出
│   └── Assets.xcassets/             # App 图标（浅色 / 深色 / 着色）与品牌图
├── LiveInterpreter/LiveActivity/    # 实时活动控制器（灵动岛 / 锁屏状态）
├── LiveInterpreterLiveActivity/     # 实时活动扩展：灵动岛 + 锁屏卡片（WidgetKit / ActivityKit）
├── Shared/                          # App 与扩展共享：语言、实时活动属性与按钮 Intent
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
| 编排 | `App/Interpreter.swift` | 采集 → 转写 → 翻译 → 实时活动状态 → 播报；暂停 / 继续 / 结束与错误收敛 |
| 对话模式 | `Conversation/`（`MicrophoneCapture`、`ConversationTranscriber`、`ConversationTranslator`、`ConversationSpeaker`、`ConversationController`、`ConversationLanguage`） | 麦克风采集（AVAudioEngine）→ 并行多语言转写 + 语言检测 → 双向翻译 → 物理分声道播报（默认中文右耳、外语左耳，反向方向自动对调）；中文用神经网络音色、外语用系统语音写 PCM 后包 WAV |
| 采集 | `Capture/SystemAudioCapture.swift` | ScreenCaptureKit 音频采集；记住最近一次过滤器，系统停流（画中画 / 源 App 上下文变化）时自动重建最多 3 次；用户主动停止按正常结束处理 |
| 实时活动 | `LiveInterpreter/LiveActivity/LiveActivityController.swift`、`Shared/TranslationActivityAttributes.swift`、`Shared/LiveActivityControl.swift`、`Shared/LiveActivityIntents.swift` | 开始 / 暂停 / 结束实时活动；状态含功能类型、是否暂停、语言方向、开始时间；灵动岛与锁屏按钮通过 `LiveActivityIntent` 发送暂停 / 继续 / 结束指令 |
| 实时活动界面 | `LiveInterpreterLiveActivity/TranslationLiveActivity.swift` | `ActivityConfiguration`：灵动岛展开 / 紧凑 / 最小 + 锁屏卡片；只显示状态与计时，不显示字幕；同传带暂停 / 继续，全部功能带结束 |
| 导航 | `App/RootView.swift` | 系统默认 Liquid Glass `TabView`：首页 / 对话 / 语言 / 我的；`Interpreter` 放在根视图，切 Tab 不中断同传；四页统一小标题导航栏样式 |
| 页面 | `App/HomeView.swift`、`App/ConversationView.swift`、`App/LanguageView.swift`、`App/ProfileView.swift`、`App/AboutView.swift` | 首页（状态、控制、音色、字幕）；对话（双向同传，顶部语言标签、左右气泡、中央麦克风按钮）；语言页（语言包状态、下载与删除）；我的（设备与版本、检测更新、关于、诊断）；关于 |
| 更新检测 | `App/UpdateChecker.swift`、`App/AppInfo.swift` | 读取 `releases/latest`，语义比较版本；展示用 `AppReleaseVersion`（当前 `0.3.0`） |
| 诊断 | `Diagnostics/DiagnosticsStore.swift`、`DiagnosticsView.swift` | 最近 20 句的四段时间戳、丢句计数、CSV 导出 |

## 从源码构建

```bash
brew install xcodegen
cd LiveInterpreter
xcodegen generate
open LiveInterpreter.xcodeproj
```

1. 在 Xcode 里为 `LiveInterpreter` 与 `LiveInterpreterLiveActivity` 选择同一个 Team。
2. 如需改 Bundle ID：修改 `project.yml` 里的 `com.example.liveinterpreter` / `com.example.liveinterpreter.liveactivity`。
3. 选择 iPhone 真机（iOS 27）运行。灵动岛需要 iPhone 14 Pro 及以上，其他机型在锁屏实时活动显示状态。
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
- 实时活动（灵动岛 / 锁屏）需要系统允许「实时活动」；App 被强制退出后活动可能残留，下次开始新会话时会自动清理旧活动。
- 视频切到画中画时，主 App 依靠 `audio` 与 `screen-capture` 后台模式继续同传；若系统停掉采集流，会自动用最近一次过滤器重建（最多 3 次）。
- 应用内「检测更新」只提示并跳转 GitHub Releases，不自动下载安装。

## 版本记录

当前版本 **V0.3.1**，完整记录见 [CHANGELOG.md](CHANGELOG.md)：

- **V0.3.1** — 新增「沉浸式翻译」画中画实时字幕浮窗（逐词显现、整行上滚、外观设置、诊断）；同传低延迟优化、字幕逐字显现、四档语速重新校准、重复词折叠、中文多音字校正；修复共享音频采集冲突（-3802）、语言包误报、粤语模型解析与简繁混杂、画中画启动残影与关闭动画；首页卡片改 2×2 并支持长按换位；同传失败弹窗震动提示；新增灵动岛 / 锁屏实时活动状态
- **V0.3.0** — 删除源语言「自动识别」与灵动岛字幕（桌面小组件保留）；修复切后台偶发不播报（静音保活）；碎句合并窗口 350→650 ms、中英感知阈值、置信度过滤；小组件刷新提速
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
