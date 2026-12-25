# 耳译AI LiveInterpreter — iOS 27 骨架

iOS 27 only。系统音频（其他 App）→ 本地英语 / 日语 / 韩语转写 → 本地翻译为简体中文 → 译文进 AirPods 并压低原声 → 灵动岛做控制台。

> 说明：这个工程按 Apple iOS 27 文档（SCK / Speech / Translation / ActivityKit）编写，由 Codemagic（Xcode 27.3 / iOS 27.3 SDK）以 Release 配置构建，V0.0.1 至 V0.0.3 未签名包已发布在 GitHub Releases；V0.0.1 已在 iPhone 真机运行验证。
>
> 更新日志见 [CHANGELOG.md](CHANGELOG.md)，安装包与安装方式见 [Releases](https://github.com/JadenX82/LiveInterpreter/releases)。

## 跑起来

```bash
brew install xcodegen
cd LiveInterpreter
xcodegen generate
open LiveInterpreter.xcodeproj
```

1. 在 Xcode 里给两个 target（`LiveInterpreter`、`LiveInterpreterWidget`）选同一个 Team。
2. 把 `project.yml` 里的 bundle id 改成你自己的：`com.example.liveinterpreter` 与 `com.example.liveinterpreter.widget`（后者必须是前者的子域），重新 `xcodegen generate`。
3. 选 iPhone 真机（iOS 27）。灵动岛需要 iPhone 14 Pro 及以上；其他机型自动退化为锁屏卡片。

第一次使用流程：到「语言」Tab 选源语言（英语 / 日语 / 韩语）并点该语言包右侧的 **下载** → 回到「首页」点 **开始同传** → 允许语音识别 → 系统共享面板里选 **整个屏幕** → 切到 YouTube / QQ 音乐 / 播客试听。播报音色可在首页「播报音色」里切换与试听。

## 没有 Mac 怎么编译（GitHub Actions）

`.github/workflows/ios-build.yml` 在 GitHub 托管的 `xcode-27` runner（Xcode 27 + iOS 27 SDK）上做两件事：

- `compile`：XcodeGen 生成工程 → 真机 SDK 编译（`CODE_SIGNING_ALLOWED=NO`，不需要证书），编译日志作为 artifact 上传；
- `simulator-smoke`：编译模拟器版 → 装进 iPhone 17 模拟器 → 启动并截图，用来抓启动崩溃。

用法：

```bash
# 在 GitHub 建一个空仓库（public 才能免费使用 xcode-27 runner）
cd LiveInterpreter
git init && git add . && git commit -m "init"
git branch -M main
git remote add origin <你的仓库地址>
git push -u origin main
```

打开仓库的 **Actions → iOS Build**。失败时下载 `build-device-log` 就能看到完整的 `xcodebuild` 报错。

注意：CI 只能验证「能编译通过」。系统音频采集、AirPods 混音、灵动岛必须真机验证。Codemagic 的 `ios-compile` 会产出未签名安装包 `out/LiveInterpreter-unsigned.ipa`（下载 artifacts 即可）。没有 Mac 时，用 Windows 上的 Sideloadly 或 AltStore 以免费 Apple ID 重签后安装（7 天过期）；有 Apple Developer Program（$99/年）则走 TestFlight 更省事。

## 链路与对应文件

| 步骤 | 文件 | 要点 |
| --- | --- | --- |
| 捕获系统音频 | `Capture/SystemAudioCapture.swift` | `SCContentSharingPicker` 取 `SCContentFilter` → `SCStream`，`capturesAudio = true`、`excludesCurrentProcessAudio = true`、48 kHz 单声道 |
| CMSampleBuffer → PCM | 同上 | `sampleBuffer.copyPCMData(fromRange:into:)` 转成 `AVAudioPCMBuffer`，再由 `AnalyzerInputConverter` 转为分析器所需格式 |
| 流式转写 | `Speech/TranscriptionEngine.swift` | `SpeechAnalyzer` + `SpeechTranscriber`（en-US / ja-JP / ko-KR 按源语言选择），开 `.volatileResults`；断句交给它自带的 endpointing，没另做 VAD |
| 本地翻译 | `Speech/TranslationEngine.swift` | `TranslationSession(installedSource:target:preferredStrategy: .lowLatency)`，源语言由 `Shared/SourceLanguage.swift` 决定，译文固定简体中文 |
| 播报 + 压低原声 | `Speech/SpeechPlayer.swift` | `AVAudioSession(.playback, .spokenAudio, [.mixWithOthers, .duckOthers])`；只在真正发声时 duck，队列上限 2 句；音色由 `Speech/VoiceOptions.swift` 的 4 个预设决定 |
| 实时活动 | `LiveActivity/LiveActivityController.swift` | 按句 `activity.update`；启动前先清掉上次残留的 activity |
| 灵动岛 / 锁屏 UI | `LiveInterpreterWidget/TranslationLiveActivity.swift` | 紧凑=图标+末尾 5 字；展开=原文与译文两行+暂停/结束；锁屏=3 行；标题随源语言变化 |
| 悬浮按钮 | `Shared/InterpreterIntents.swift` | 三个 `LiveActivityIntent`，`NotificationCenter` 通知主 App；不打开 App |
| 编排 | `App/Interpreter.swift` | 采集→转写→翻译→播报、暂停/继续/结束、错误收敛 |
| 底部导航 | `App/RootView.swift` | 系统默认 Liquid Glass `TabView`：首页 / 语言 / 我的；`Interpreter` 放在根视图，切换 Tab 时同传与字幕不中断 |
| 首页 | `App/HomeView.swift` | 卡片式首页：状态、开始/暂停/继续/结束、音色入口、实时字幕（最新 8 句）、诊断入口 |
| 语言页 | `App/LanguageView.swift` | 源语言切换（运行中锁定）；每个语言的翻译语言包状态（已安装 / 尚未下载 / 不支持）与独立下载按钮（`.translationTask` + `prepareTranslation()`）；列表由 `SourceLanguage.allCases` 驱动，后续新增语言自动出现 |
| 我的 | `App/ProfileView.swift` | 品牌卡、支持的设备、系统要求、当前设备、当前版本、检测更新、关于、延迟诊断入口 |
| 检测更新 | `App/UpdateChecker.swift` | 读取 GitHub `releases/latest`，与 `AppReleaseVersion` 做语义版本比较；有新版本弹窗提示并跳转发布页 |
| 关于 | `App/AboutView.swift` | 简介、设备与系统要求、隐私说明、GitHub 仓库 / 发布页 / 问题反馈链接、致谢 |
| 应用信息 | `App/AppInfo.swift`、`project.yml` | 应用内展示与更新检测使用 `AppReleaseVersion`（当前 `0.0.3`）；`CFBundleShortVersionString` 按约定保持 `1.0` |
| 延迟诊断 | `Diagnostics/DiagnosticsStore.swift`、`DiagnosticsView.swift` | 每句记 4 个时间点（定稿 / 译文 / 开始播报 / 播完），可看最近 20 句与丢句数，支持导出 CSV；入口在「我的」与首页工具栏 |
| 音色 | `App/VoicePickerView.swift`、`Speech/VoiceOptions.swift` | 4 个预设（标准女声 / 温柔女声 / 清亮女声 / 沉稳男声）；系统语音列表与预设映射进程内缓存 + 后台预热；试听时激活 `.playback` 会话（静音档也出声），同传进行中试听暂不可用 |
| App 图标 | `Assets.xcassets/AppIcon.appiconset` | 1024×1024，白色线描耳朵、声波与译文气泡；浅色（青绿→靛蓝渐变）、深色（午夜蓝黑底 + 柔光）、着色（黑白）三套 |

配置项（`project.yml` 生成进 Info.plist）：`UIBackgroundModes = [audio, screen-capture]`、`NSSupportsLiveActivities = YES`、`NSScreenCaptureUsageDescription`、`NSSpeechRecognitionUsageDescription`、`AppReleaseVersion = 0.0.3`。

## 这个骨架刻意没做的

- **PiP 悬浮字幕**：目前只有 App 内列表 + 灵动岛 + 锁屏。悬浮阅读要另做 PiP 视频层自绘文字，是独立工作量。
- **语速自适应**：`SpeechPlayer` 使用音色预设在 1.06x–1.20x 之间固定倍率；还没有按原句时长估算语速、也没有“只译最近一句”的跳句策略（队列上限 2 已够防积压）。
- **锁屏隐藏译文开关**：现在译文会直接上锁屏，旁边的人能看到。上线前应加设置项。
- **采集流被 duck 后的 AGC**：如果实测发现 duck 把送给 ASR 的 PCM 也一起压低了，需要在 `SystemAudioCapture` 输出前加自动增益。
- **横屏紧凑宽度**：没读 `isDynamicIslandLimitedInWidth`，横屏时 compact 文案可能被挤。
- **应用内下载安装**：未签名包需要自行重签，检测到新版本后只跳转 GitHub Releases 下载页。
- 云端译校、术语表、SRT 导出、场记。

## 首次编译已踩过的坑（已修复）

1. `SpeechAnalyzer` 需要显式传 `options: nil`。
2. `AnalyzerInputConverter` 用工厂方法 `converter(compatibleWith: [transcriber])`，不要用 `init(analyzerFormat:)`。
3. `Interpreter.swift` 用了 `ObservableObject` / `@Published` 需要 `import Combine`，用了 `LanguageAvailability` 需要 `import Translation`。
4. `CMSampleBuffer` 转 PCM 用 `copyPCMData(fromRange:into:)`，`mutableAudioBufferList` 本身就是 `UnsafeMutablePointer<AudioBufferList>`。
5. `PickerObserver` 调用 `SystemAudioCapture` 的 `pickerDidUpdate` / `pickerDidCancel` / `pickerDidFail`，这三个方法必须是 `fileprivate` 而不是 `private`；`PickerObserver.init` 要调用 `super.init()`。
6. 若 `screen-capture` 这个 `UIBackgroundModes` 值被 App Store Connect 拒绝：确认用 Xcode 27 正式版归档（该值 2026-08 前会被拒，Apple 已修复）。

## 真机验证清单

- [ ] **DRM**：Apple Music / Netflix / Safari 的 DRM 视频 → 预期采集为静音；QQ 音乐、网易云普通播放 → 实测能否出字幕。
- [ ] **通话音频**：Zoom / Teams / 微信语音 → 有报告 iOS 27.0 上 `SCStream` 音频返回全零 PCM，先测再定是否支持会议场景。
- [ ] **后台**：切到其他 App 5 分钟、锁屏 5 分钟，采集与灵动岛是否还在（看是否断流）。
- [ ] **灵动岛按钮**：App 在后台时点暂停/继续/结束，是否有反应；App 被杀后按钮无反应属预期。
- [ ] **ducking**：播报时原声是否明显降低、播完是否恢复；录音对比是否影响 ASR 输入。
- [ ] **延迟**：从一句话说完到译文入耳，目标 < 2 s。
- [ ] **8 小时上限**：实时活动到点会被系统从灵动岛移除，需提示或自动重开。

## 已知设计取舍

- 灵动岛只做状态与控制，不做阅读面板；字幕阅读后续交给 PiP。
- 暂停 = 停播报 + 丢弃新句，采集仍在跑（省去重启 SCStream 的麻烦）；若想暂停时彻底停采集，在 `Interpreter.pause()` 里调 `capture.stop()` 即可，但需要处理重新弹面板的交互。
- 停止翻译时同时 `activity.end` 并停 SCStream，避免“岛上还挂着、实际已经不在译”。
