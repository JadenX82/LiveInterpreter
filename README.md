# 耳译 LiveInterpreter — iOS 27 骨架

iOS 27 only。系统音频（其他 App）→ 本地英文转写 → 本地中英翻译 → 译文进 AirPods 并压低原声 → 灵动岛做控制台。

> 说明：这个工程是在 Linux 环境下按 Apple iOS 27 文档（SCK / Speech / Translation / ActivityKit 的符号已逐个核对）写的骨架，**没有在 Xcode 里编译、也没有真机跑过**。首次打开如果遇到签名或参数默认值的差异，按 Xcode 的 fix-it 修即可，需要改的地方集中列在文末。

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

第一次使用流程：首页点 **下载 / 准备英→中语言包** → 允许语音识别 → **开始翻译** → 系统共享面板里选 **整个屏幕** → 切到 YouTube / QQ 音乐 / 播客试听。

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

注意：CI 只能验证「能编译、能启动」。系统音频采集、AirPods 混音、灵动岛必须真机验证；要装到自己的 iPhone 上，需要 Apple Developer Program + TestFlight，或借一台 Mac 用数据线安装（免费 Apple ID 签的包 7 天过期）。

## 链路与对应文件

| 步骤 | 文件 | 要点 |
| --- | --- | --- |
| 捕获系统音频 | `Capture/SystemAudioCapture.swift` | `SCContentSharingPicker` 取 `SCContentFilter` → `SCStream`，`capturesAudio = true`、`excludesCurrentProcessAudio = true`、48 kHz 单声道 |
| CMSampleBuffer → PCM | 同上 | `CMSampleBufferCopyPCMDataIntoAudioBufferList` 转 `AVAudioPCMBuffer` |
| 流式转写 | `Speech/TranscriptionEngine.swift` | `SpeechAnalyzer` + `SpeechTranscriber(en-US)`，开 `.volatileResults`；段句交给它自带的 endpointing，没另做 VAD |
| 本地翻译 | `Speech/TranslationEngine.swift` | `TranslationSession(installedSource:target:preferredStrategy: .lowLatency)`，逐句翻译 |
| 播报 + 压低原声 | `Speech/SpeechPlayer.swift` | `AVAudioSession(.playback, .spokenAudio, [.mixWithOthers, .duckOthers])`；只在真正发声时 duck，队列上限 2 句 |
| 实时活动 | `LiveActivity/LiveActivityController.swift` | 按句 `activity.update`；启动前先清掉上次残留的 activity |
| 灵动岛 / 锁屏 UI | `LiveInterpreterWidget/TranslationLiveActivity.swift` | 紧凑=图标+末尾 5 字；展开=英中两行+暂停/结束；锁屏=3 行 |
| 悬浮按钮 | `Shared/InterpreterIntents.swift` | 三个 `LiveActivityIntent`，`NotificationCenter` 通知主 App；不打开 App |
| 编排 | `App/Interpreter.swift` | 采集→转写→翻译→播报、暂停/继续/结束、错误收敛 |
| 首页 | `App/HomeView.swift` | 状态、权限、语言包下载（`.translationTask` + `prepareTranslation()`）、字幕列表 |

配置项（`project.yml` 生成进 Info.plist）：`UIBackgroundModes = [audio, screen-capture]`、`NSSupportsLiveActivities = YES`、`NSScreenCaptureUsageDescription`、`NSSpeechRecognitionUsageDescription`。

## 这个骨架刻意没做的

- **PiP 悬浮字幕**：目前只有 App 内列表 + 灵动岛 + 锁屏。悬浮阅读要另做 PiP 视频层自绘文字，是独立工作量。
- **语速自适应**：`SpeechPlayer` 固定 1.12x；还没有按原句时长估算语速、也没有“只译最近一句”的跳句策略（队列上限 2 已够防积压）。
- **锁屏隐藏译文开关**：现在译文会直接上锁屏，旁边的人能看到。上线前应加设置项。
- **采集流被 duck 后的 AGC**：如果实测发现 duck 把送给 ASR 的 PCM 也一起压低了，需要在 `SystemAudioCapture` 输出前加自动增益。
- **横屏紧凑宽度**：没读 `isDynamicIslandLimitedInWidth`，横屏时 compact 文案可能被挤。
- 云端译校、术语表、SRT 导出、场记。

## 首次编译可能要修的点（按可能性排序）

1. `LiveActivityIntent` 的 `perform()` 若报隔离错误：给 `perform` 加 `@MainActor`。
2. `SCContentSharingPickerObserver` / `SCStreamDelegate` 的参数类型（`Error` vs `any Error`、`SCStream?`）与 SDK 有出入时，按 fix-it 改，一共 3 个方法。
3. `SpeechAnalyzer(modules:)`、`AnalyzerInputConverter(analyzerFormat:)` 如果要求显式传 `options:` / `configurationHandler:`，补上默认值。
4. 若 `screen-capture` 这个 `UIBackgroundModes` 值被 App Store Connect 拒绝：确认用 Xcode 27 正式版归档（该值 2026-08 前会被拒，Apple 已修复）。
5. 如果 `TranslationSession(installedSource:)` 在语言包缺失时直接抛错：先走首页“准备语言包”，注意 `prepareTranslation()` 只能在 `.translationTask` 里拿到的 session 上调用。
6. 若首页点开始没弹共享面板：确认 `SCContentSharingPicker.shared.add(observer)` 的对象没有被释放（这里由 `pickerObserver` 强引用）。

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
