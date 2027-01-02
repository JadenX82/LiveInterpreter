# 即听同传 · LiveInterpreter

<p align="center">
  <img src="docs/app-icon.png" width="112" alt="即听同传 图标">
</p>

<p align="center">
  <b>把正在播放的外语，实时译成中文送进耳朵里。</b><br>
  采集其他 App 的系统音频 → 端侧流式转写 → 端侧翻译 → 语音播报，原声自动压低。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/平台-iOS%2027%2B-0E8B8C?style=flat-square" alt="iOS 27+">
  <img src="https://img.shields.io/badge/版本-V0.3.3-4B50E6?style=flat-square" alt="V0.3.3">
  <img src="https://img.shields.io/badge/处理-全程端侧-1F2937?style=flat-square" alt="On-device">
  <img src="https://img.shields.io/badge/构建-Codemagic-05C3DD?style=flat-square" alt="Codemagic">
</p>

> 戴着 AirPods 看外语视频、听播客或网课：不用盯着屏幕读字幕，译文会按句插进耳朵里，原声自动压低，播完恢复。支持**灵动岛与锁屏实时活动**查看翻译状态。

---

## 功能特性

- **系统音频采集**：iOS 27 的 `SCContentSharingPicker` + `SCStream`，直接采集其他 App 正在播放的声音，不录麦克风、不用 Broadcast 扩展。
- **端侧转写与翻译**：`SpeechAnalyzer` 流式转写 + Apple Translation 本地翻译，音频与文字不离开设备，无账号、无 API 费用。
- **多语言互译**：同声传译、沉浸式翻译支持 英语 / 日语 / 韩语 ⇄ 简体中文，点方向栏中间按钮即可切换「外语 → 中文 / 中文 → 外语」；源语言可选「自动识别」，在「外语 → 中文」时自动区分英 / 日 / 韩（需同时安装三个语言包）。语言包在「设置 → 语言包」按需下载、随时删除，可提前准备。
- **对话翻译**：首页「对话翻译」卡片进入，两位使用者各戴一只 AirPods、把手机放在两人中间面对面双向同传——按「我的语言 → 右耳、对方语言 → 左耳」物理分左右声道播报（默认右耳中文、左耳英语，切换语言后自动对调），任何耳机路由都可靠。顶部左右两个语言块分别对应「我的语言 / 对方语言」，点按弹出底部选择面板（中文 / 英语 / 日语 / 韩语），默认 中文 ⇄ 英语；说话时自动区分中 / 外语，按各自语言翻译播报。
- **音色与语速设置**：女声一档（标准女声）、播报语速 X0.8 / X1.0 / X1.25 / X1.5、英文播报口音 美式 / 英式，支持试听。中文译文使用**端侧离线神经网络音色**（sherpa-onnx VITS）：女声「小雅」（22.05 kHz，自然年轻的女声），不再依赖系统普通话语音或女声降调；模型随包内置、压缩后约 21 MB，全程不联网。英语 / 日语 / 韩语内容使用系统对应语言语音播报。播报时压低原声（`.duckOthers`），播完自动恢复。
- **沉浸式翻译（画中画实时字幕浮窗）**：入口在首页「沉浸式翻译」卡片，首页两张卡片——「音视频翻译」（快捷开启 / 去设置）与「屏幕内容翻译」（去设置）。
  - **音视频翻译**：只采集音视频正在播放的声音（不采集画面），端侧转写 + 翻译后用系统**画中画浮窗**悬浮在其他 App 之上，上方原文 3 行、下方译文 4 行，从左上角逐词显现、写满自动换行，满行后整行整体上滚。设置页含浮窗效果预览、语言方向（底部语言弹层，支持自动识别与方向切换）、浮窗设置（显示原文开关、背景色 浅色 / 深色 / 跟随系统、译文字号 小 / 中 / 大）和吸底「立即开启」，右上角「?」查看使用说明。
  - **屏幕内容翻译**：在「选区」页拖动蓝色虚线选区框（8 个手柄调整位置与大小）框选要翻译的屏幕区域，竖屏 / 横屏分别保存选区并一键切换；「设置」页复用浮窗预览与语言方向；开启后在其他 App 界面之上悬浮画中画浮窗，显示**上方原文 / 中间分割线 / 下方译文**双栏：两栏整段静态排版、不逐词浮现也不上滚，译文按原句换行并放大字号，文字多时自动缩字号（降到可读下限后尾部截断）；仅切到其他 App 时识别，停留在本 App 时提示不要遮挡识别区域；与音视频翻译互斥。
- **拍照翻译**：首页「拍照翻译」卡片进入即开启后置摄像头，自动微距（双宽虚拟相机按场景自动切换超广角 / 广角）。点快门后冻结画面并在取景框内直接识别翻译：扫描光带 + 四角标线 + 均匀点阵微粒动画，识别完成后按每行文字在原图的位置叠加浅色半透明译文贴片并逐条浮现；顶部语言栏选源 / 译文语言并支持源语言自动识别；底部「复制译文 / 全文 / 重新拍照」，结果态正下方 X 取消返回取景继续拍。全程本机 Vision OCR + 系统本地翻译，不联网；页面仅支持竖屏（进入锁定、退出恢复）。
- **灵动岛与锁屏实时活动**：同声传译、对话翻译、沉浸式翻译进行时，灵动岛（紧凑 / 展开 / 最小）与锁屏同步显示「功能 + 状态 + 语言方向 + 计时」；同传支持暂停 / 继续，三个功能均可直接结束；聆听中灵动岛声波会随播报声音起伏。只显示状态，不显示字幕。
- **画中画场景支持**：视频切到画中画后继续采集与翻译；系统在画中画切换时停掉采集流会自动重建，灵动岛状态在后台持续同步。
- **诊断日志**：同传页内置「同传诊断日志」（记录开始、采集、切片、翻译、播报等事件，可复制 / 清空）；沉浸式翻译页内置「画中画诊断」；首页底部有「卡片交互诊断日志」。均只保存在本机内存 / 本机存储。
- **应用内检测更新**：设置页内「检测更新」读取 GitHub Releases 与当前版本比较，有新版本时弹出更新卡片并可跳转。

## 界面预览

**App 图标（浅色 / 深色 / 着色）**

![即听同传 App 图标](docs/app-icon-preview.png)

## 页面与功能入口

| 入口 | 页面内容 | 操作 |
| --- | --- | --- |
| 首页 | 顶部品牌 + 右上角齿轮「设置」；2×2 功能卡片（同声传译 / 对话翻译 / 沉浸式翻译 / 拍照翻译），长按卡片抖动后可拖动换位并记住顺序；卡片区右侧显示「同传中 / 浮窗中」状态点；底部功能介绍与诊断日志入口 | 点卡片进入对应功能页 |
| 同声传译 | 语言方向栏、状态卡片、操作卡片、播报音色卡片（更换入口）、实时字幕与历史记录、同传诊断日志 | 开始同传 / 暂停 / 继续 / 结束 |
| 对话翻译 | 顶部左右语言块（我的语言 / 对方语言）、左右气泡实时字幕、底部圆形麦克风按钮 | 开始对话 / 结束对话 |
| 沉浸式翻译 | 首页功能卡片 → 音视频翻译设置页（浮窗预览、语言方向、显示原文 / 背景色 / 字号）或屏幕内容翻译页（选区 / 设置，共用浮窗外观设置）→ 画中画浮窗字幕 | 快捷开启 / 去设置 / 立即开启 / 停止 / 拖动选区与切换竖屏横屏 |
| 拍照翻译 | 进入即开启后置摄像头取景；顶部语言栏、取景框内扫描动画与译文贴片；结果态底部「复制译文 / 全文 / 重新拍照」与正下方 X 取消按钮 | 拍照 / 切换语言与方向 / 复制译文 / 查看全文 / 重新拍照 / X 返回取景 |
| 设置 | 品牌与版本、外观（浅色 / 深色 / 跟随系统）、语言包、检测更新、关于与帮助（简介、设备与版本、权限与功能、隐私、链接、致谢） | 进入语言包 / 关于；检测更新 |

## 查看翻译状态

| 入口 | 显示内容 | 操作 |
| --- | --- | --- |
| 灵动岛 / 锁屏实时活动 | 当前功能、运行 / 已暂停、语言方向、计时 | 暂停 / 继续（同传）、结束（全部功能） |
| 同声传译页 | 运行状态、实时字幕与历史记录 | 开始 / 暂停 / 继续 / 结束 |
| 对话翻译页 | 运行状态、左右气泡实时字幕 | 开始对话 / 结束对话 |
| 沉浸式翻译页 | 卡片内 / 设置页底部的运行状态条 | 快捷开启 / 立即开启 / 停止 |
| 首页 | 卡片区右侧「同传中 / 浮窗中」状态点 | — |

## 安装

从 [Releases](https://github.com/JadenX82/LiveInterpreter/releases) 下载最新安装包 `LiveInterpreter-unsigned.ipa`。

> **未签名包说明**：安装包没有签名，不能直接安装，需要用你自己的 Apple ID 重签。
> - 免费 Apple ID：用 Windows 上的 Sideloadly 重签安装，证书 7 天过期需重签；实时活动（灵动岛 / 锁屏）由 `ActivityKit` 提供，不需要 App Group 等额外能力。
> - 付费开发者账号（$99/年）：用 AltStore / Xcode 自签，或用 TestFlight 分发。

**首次使用**：打开 App → 点右上角齿轮进入「设置」→「语言包」，为需要的语言下载语言包 → 返回首页点「同声传译」→ 在页内点「开始同传」→ 允许语音识别 → 在系统共享面板选「整个屏幕」→ 切到要听的 App。看视频时可将视频切到画中画，即听同传在后台继续同传；灵动岛与锁屏会显示当前翻译状态。

用「沉浸式翻译」时：首页点「沉浸式翻译」→ 在「音视频翻译」卡片点「快捷开启」（或「去设置」调整语言与浮窗样式后点「立即开启」）→ 在系统共享面板选择正在播放声音的 App → 浮窗字幕会悬浮在其他 App 之上。

用「屏幕内容翻译」时：首页点「沉浸式翻译」→「屏幕内容翻译」→ 在「选区」页拖动选区框框选要翻译的区域（可切换竖屏 / 横屏）并选好语言 → 点「立即开启」→ 在系统共享面板选「整个屏幕」→ 切到要翻译的页面，浮窗会显示所选区域的原文与译文。

用「拍照翻译」时：首页点「拍照翻译」→ 对准文字拍照 → 取景框内扫描后自动叠加译文，可复制译文或查看全文。

## 工作原理

```text
其他 App 的声音
   │  ScreenCaptureKit（SCContentSharingPicker → SCStream，48 kHz 单声道）
   ▼
SpeechAnalyzer / SpeechTranscriber（端侧流式转写，系统断句）
   │  定稿句子进入翻译队列
   ▼
Translation framework（端侧翻译 → 简体中文 / 外语）
   ├─► AVAudioSession(.playback, .spokenAudio, [.mixWithOthers, .duckOthers])
   │      ├─ 中文译文：sherpa-onnx 端侧神经网络 TTS（女声模型，离线合成）→ AVAudioPlayer 按句播报
   │      └─ 英语 / 日语 / 韩语内容：系统对应语言语音（AVSpeechSynthesizer）按句播报
   │      发声时压低原声，播完自动恢复
   └─► ActivityKit 实时活动 → 灵动岛 / 锁屏显示状态（功能、翻译中 / 已暂停、语言方向、计时）
```

## 项目结构

```text
LiveInterpreter/
├── LiveInterpreter/                 # 主 App
│   ├── App/                         # 入口、首页与各功能页（同传 / 对话 / 沉浸式）、设置、编排层、主题与组件
│   ├── Capture/                     # ScreenCaptureKit 系统音频采集
│   ├── Conversation/                # 对话翻译：麦克风采集、多语言转写、双向翻译、分声道播报
│   ├── Speech/                      # 流式转写（含自动识别）、本地翻译与语言包、神经网络音色、播报、画中画字幕
│   ├── Diagnostics/                 # 诊断事件、延迟记录与卡片交互日志
│   └── Assets.xcassets/             # App 图标（浅色 / 深色 / 着色）与品牌图
├── LiveInterpreter/LiveActivity/    # 实时活动控制器（灵动岛 / 锁屏状态）
├── LiveInterpreterLiveActivity/     # 实时活动扩展：灵动岛 + 锁屏卡片（WidgetKit / ActivityKit）
├── Shared/                          # App 与扩展共享：语言、实时活动属性与按钮 Intent
├── Models/NeuralVoices/             # 离线音色模型（云端构建时下载，以文件夹资源打进 App）
├── Vendor/                          # sherpa-onnx iOS 框架（云端构建时下载，不入库）
├── docs/                            # 图标与预览图
├── project.yml                      # XcodeGen 工程定义
├── codemagic.yaml                   # 云端编译（未签名 ipa）
├── CHANGELOG.md                     # 更新日志
└── README.md
```

## 模块一览

| 模块 | 文件 | 说明 |
| --- | --- | --- |
| 采集 | `Capture/SystemAudioCapture.swift` | `SCContentFilter` → `SCStream`，`excludesCurrentProcessAudio = true` 避免回环；`copyPCMData(fromRange:into:)` 转 `AVAudioPCMBuffer`；记住最近一次过滤器，系统停流（画中画 / 源 App 上下文变化）时自动重建最多 3 次；用户主动停止按正常结束处理 |
| 转写 | `Speech/TranscriptionEngine.swift`、`Speech/AutoSourceTranscriber.swift` | `SpeechAnalyzer` + `SpeechTranscriber`，按源语言解析区域；`.volatileResults` 用于实时字幕。自动识别时英 / 日 / 韩三条通道并行，按字符特征校验与分级置信度仲裁：单条短噪声（如单个假名）忽略，当前语言稳定时新语言需连续多次一致或停说接管才切换，并按主导文字系统判定当前语言 |
| 翻译 | `Speech/TranslationEngine.swift`、`Speech/TranslationLanguageCatalog.swift` | `TranslationSession(installedSource:target:preferredStrategy: .lowLatency)`；按「源语言 → 译文语言」建立翻译会话；语言包准备失败时复查安装状态并用 `prepareTranslation` 兜底，避免误报「语言包尚未安装」 |
| 播报 | `Speech/SpeechPlayer.swift`、`Speech/VoiceOptions.swift` | 队列上限 2 句；中文优先走神经网络音色，外语 / 失败回退系统语音；女声一档、语速 X0.8 / X1.0 / X1.25 / X1.5、英文口音 美式 / 英式；过滤趣味语音与 Siri 语音，语音映射做进程内缓存与后台预热；中文按标点切块播报，跳过已播内容避免整句重播；按 WAV 波形计算实时电平驱动灵动岛声波 |
| 保活与多音字 | `Speech/AudioKeepAlive.swift`、`Speech/PolyphoneCorrector.swift` | 同传期间循环播放全零静音，保证切后台后音频会话不被系统回收；播报前按语境校正常见多音字读音 |
| 神经网络音色 | `Speech/NeuralVoice.swift`、`Support/LiveInterpreter-Bridging-Header.h` | 桥接 sherpa-onnx C API（v2.0.4，动态框架内嵌 onnxruntime）；后台串行队列加载 `NeuralVoices/female`（小雅 int8，22.05 kHz，约 21 MB）并合成 WAV（单声道或指定声道）；启动 / 切换音色时后台预热；失败回退系统语音 |
| 语言包 | `Speech/LanguagePackStore.swift`、`App/LanguageView.swift` | 各语言包状态检查、下载（系统本机翻译模型）、删除标记与恢复；「设置 → 语言包」页，同传进行中下载 / 删除按钮锁定 |
| 同传编排 | `App/Interpreter.swift`、`App/InterpreterView.swift` | 采集 → 转写 → 翻译 → 实时活动状态 → 播报；暂停 / 继续 / 结束与错误收敛；页面含方向栏（底部语言弹层 + 一键调换方向，运行时锁定）、状态卡片、操作卡片、音色卡片、实时字幕与同传诊断日志 |
| 对话翻译 | `Conversation/`（`MicrophoneCapture`、`ConversationTranscriber`、`ConversationTranslator`、`ConversationSpeaker`、`ConversationController`、`ConversationLanguage`）、`App/ConversationView.swift` | 麦克风采集（AVAudioEngine）→「中文 + 对方语言」双通道并行转写 + 字符特征 / 置信度过滤 → 双向翻译 → 物理分声道播报（我的语言进右耳、对方语言进左耳；中文用神经网络音色，外语用系统语音写 PCM 后包 WAV）；页面顶部语言块点按弹出底部选择面板 |
| 沉浸式翻译 | `App/ImmersiveView.swift`、`App/ImmersiveInterpreter.swift`、`App/ScreenSelectionEditor.swift`、`Screen/`（`ScreenContentInterpreter`、`ScreenTextRecognizer`、`ScreenSelectionStore`）、`Speech/SubtitlePipController.swift`、`Speech/SubtitlePipRenderer.swift` | 首页（音视频翻译 / 屏幕内容翻译）、设置页（浮窗预览、语言方向、显示原文、背景色、字号、立即开启）与使用说明；音视频翻译只采声音不采画面，浮窗逐词显现、满行整行上滚；屏幕内容翻译在选区页拖动 / 缩放选区，后台对共享画面选区做本机 Vision OCR + 本地翻译，浮窗为原文 / 分割线 / 译文双栏静态排版（译文按原句换行、自动缩字号不上滚）；两者互斥；语言包兜底与同传一致；画中画诊断日志 |
| 拍照翻译 | `Photo/CameraController.swift`、`Photo/PhotoTranslator.swift`、`Screen/ScreenTextRecognizer.swift`、`App/PhotoTranslateView.swift`、`App/OrientationLock.swift` | 后置双宽虚拟相机自动微距；拍照冻结画面后在取景框内扫描识别（扫描光带 + 均匀点阵微粒 + 步骤胶囊），按原文位置叠加浅色毛玻璃译文贴片；本机 Vision OCR + 系统本地翻译，支持源语言自动识别；复制译文 / 全文 / 重新拍照 / 结果态 X 取消；页面锁定竖屏 |
| 实时活动 | `LiveInterpreter/LiveActivity/LiveActivityController.swift`、`Shared/TranslationActivityAttributes.swift`、`Shared/LiveActivityControl.swift`、`Shared/LiveActivityIntents.swift` | 开始 / 暂停 / 结束实时活动；状态含功能类型、是否暂停、语言方向、开始时间；灵动岛与锁屏按钮通过 `LiveActivityIntent` 发送暂停 / 继续 / 结束指令；声波由播报电平驱动，静默时轻微呼吸 |
| 实时活动界面 | `LiveInterpreterLiveActivity/TranslationLiveActivity.swift` | `ActivityConfiguration`：灵动岛展开 / 紧凑 / 最小 + 锁屏卡片；只显示状态、声波与计时，不显示字幕；同传带暂停 / 继续，全部功能带结束 |
| 首页与导航 | `App/RootView.swift`、`App/Components.swift`、`App/PushNavigation.swift`、`App/Theme.swift` | 无底部导航：顶部品牌 + 右上角齿轮「设置」；2×2 功能卡片（同声传译 / 对话翻译 / 沉浸式翻译 / 拍照翻译），长按抖动后可拖动换位并持久化顺序（不支持删除）；同传、对话、沉浸式三个实例提升在根视图，切页不中断；二级页用自建横向推入转场与左缘右滑返回；顶部栏固定，停靠顶部时透明、向上滚动时渐显与页面一致的底色；语言选择统一为底部弹层列表（彩色圆形字标 + 本地语名 + 选中勾） |
| 设置与关于 | `App/ProfileView.swift`、`App/LanguageView.swift`、`App/AboutView.swift`、`App/VoicePickerView.swift` | 设置（品牌与版本、外观 浅色 / 深色 / 跟随系统、语言包入口、检测更新、关于与帮助）；语言包页（各语言状态、下载与删除）；关于（简介、设备与版本、权限与功能、隐私、链接、致谢）；音色与语速（试听、四档语速、英文播报口音） |
| 更新检测 | `App/UpdateChecker.swift`、`App/AppInfo.swift` | 读取 `releases/latest`，语义比较版本；展示用版本号取自工程配置（当前 `0.3.3`） |
| 诊断 | `Diagnostics/DiagnosticsStore.swift`、`Diagnostics/InteractionLog.swift` | 同传事件日志（内存最近 300 条，可复制 / 清空）与每句四段时间戳（最近 20 句）；首页卡片交互日志（落盘最近 300 条，可复制 / 清空）；沉浸式画中画诊断在页面内展示 |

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
- 支持 英语 / 日语 / 韩语 与简体中文互译；四档播报语速尚未按原句时长自适应。
- 中文神经网络音色模型随包内置、已压缩，安装包约 27 MB（安装后约 30 MB）；模型来自 sherpa-onnx 社区发布，小雅数据集标注仅限个人非商业使用，请仅作个人自用。
- 中文译文在模型缺失 / 加载失败时回退系统普通话语音；英语 / 日语 / 韩语播报使用系统对应语言语音，英文口音仅在播报英文内容时生效。
- 源语言「自动识别」只在「外语 → 中文」方向生效，且需同时安装英语、日语、韩语三个语言包；为减少误判，极短语句（如单个假名、单字）会被忽略，切换语言需新语言连续稳定或停说超过约 1.5 秒。
- 对话模式的自动识别范围是「中文 + 所选对方语言」两条通道，中 / 日共享汉字时可能偶发混淆；麦克风采集接口（`installTap`）在 iOS 27 已标记弃用，后续版本可能需迁移。
- 首次加载模型约 0.5～1 秒（启动与切换音色时后台预热）；单句合成在手机上仍快于实时，按句播报。
- 「屏幕内容翻译」需要先在选区页框选要翻译的区域，仅在外语 → 中文 / 中文 → 外语选定源语言时可用（不支持源语言自动识别）；只有切到其他 App 后才识别，浮窗字幕整段静态显示不滚动，文字过多缩到最小字号后尾部截断。
- 「拍照翻译」仅支持竖屏（进入页面锁定竖屏），需要相机权限；译文贴片为整行覆盖，不保留原图排版，识别效果取决于拍摄清晰度与文字方向。
- 实时活动（灵动岛 / 锁屏）需要系统允许「实时活动」；App 被强制退出后活动可能残留，下次开始新会话时会自动清理旧活动。
- 视频切到画中画时，主 App 依靠 `audio` 与 `screen-capture` 后台模式继续同传；若系统停掉采集流，会自动用最近一次过滤器重建（最多 3 次）。
- 应用内「检测更新」只提示并跳转 GitHub Releases，不自动下载安装。

## 版本记录

当前版本 **V0.3.3**，完整记录见 [CHANGELOG.md](CHANGELOG.md)：

- **V0.3.3** — 屏幕内容翻译上线（选区页框选区域、本机 OCR + 本地翻译、画中画浮窗「上方原文 / 中间分割线 / 下方译文」双栏静态排版，译文按原句换行并放大字号）；拍照翻译上线（首页占位卡升级，后置双宽虚拟相机自动微距，取景框内扫描识别并原位叠加浅色毛玻璃译文贴片，结果态正下方 X 取消按钮，仅竖屏）；沉浸式翻译首页固定与统一推入转场、全 App 小字号统一、首页卡片布局调整
- **V0.3.2** — 重做源语言「自动识别」（主导文字系统 + 置信度仲裁，仅外语 → 中文）并移除全部粤语功能；同传增量片段边识别边播、口播按标点切块、修复重复播报、首段快起播与分块流式合成、默认档语速 +5%、新增诊断日志；沉浸式翻译页按模板重设计，语言选择改为自绘底部弹层（同传 / 沉浸式 / 对话统一）；首页右上角「我的」改为「设置」并集成语言包，顶栏固定并随滚动渐显同色背景，左上角统一为 X；设备与版本移入「关于即听同传」；设置 / 语言包 / 关于页改自建卡片消除抽帧闪烁；修复外观切换（设置页同步变色、跟随系统、柔和过渡）、对话语言块高度、沉浸式语言包误报；内容未占满一屏时禁止滑动
- **V0.3.1** — 新增「沉浸式翻译」画中画实时字幕浮窗（逐词显现、整行上滚）；同传低延迟优化、字幕逐字显现与四档语速校准；修复共享音频采集冲突（-3802）、画中画启动残影与关闭动画；首页改 2×2 功能卡片并支持长按换位；新增灵动岛 / 锁屏实时活动状态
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
