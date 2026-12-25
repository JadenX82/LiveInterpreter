import SwiftUI

/// 「关于」详情页：应用信息、隐私说明、设备兼容性与链接。
struct AboutView: View {
    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image("BrandIcon")
                        .resizable()
                        .frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: Palette.indigo.opacity(0.22), radius: 12, x: 0, y: 6)

                    Text("耳译AI")
                        .font(.title2.weight(.bold))
                    Text("LiveInterpreter")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(AppInfo.versionDisplay)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .listRowBackground(Color.clear)
            }

            Section("简介") {
                Text("戴耳机，点「开始同传」，在系统面板里选「整个屏幕」，切到你想听的 App，译文会用中文念进耳朵里，原声自动压低。")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Text("支持英语、日语、韩语 → 简体中文，也可开启「自动识别」检测中、英、日、韩文；采集、转写、翻译与朗读全部在本机完成。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("除灵动岛与锁屏实时活动外，还可以把「实时翻译字幕」小组件添加到桌面，随时查看最新原文与译文。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("设备与系统") {
                Label("支持 iPhone，系统要求 \(AppInfo.minimumSystem) 及以上", systemImage: "iphone")
                    .font(.subheadline)
                Label("灵动岛需要 iPhone 14 Pro 及以上；其他机型使用锁屏实时活动", systemImage: "capsule")
                    .font(.subheadline)
                Label("桌面小组件支持小、中、大三种尺寸，浅色与深色模式自动适配", systemImage: "square.grid.2x2")
                    .font(.subheadline)
                Label("采集其他 App 音频需要允许「屏幕与音频录制」（系统弹窗）", systemImage: "rectangle.inset.filled.and.person.filled")
                    .font(.subheadline)
                Label("视频可切到画中画播放：后台继续采集与翻译，桌面小组件同步刷新", systemImage: "pip")
                    .font(.subheadline)
            }

            Section("隐私") {
                Label("音频只在设备本机处理，不保存、不上传", systemImage: "lock.shield")
                    .font(.subheadline)
                Label("中文译文音色为内置离线神经网络女声，播报不联网", systemImage: "waveform")
                    .font(.subheadline)
                Label("没有账号系统，不收集使用数据", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.subheadline)
                Text("仅「检测更新」会访问 GitHub 获取最新版本号，其余功能无需联网。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("链接") {
                Link(destination: AppInfo.repoURL) {
                    linkRow("GitHub 仓库", icon: "chevron.left.forwardslash.chevron.right")
                }
                Link(destination: AppInfo.releasesURL) {
                    linkRow("版本发布与更新日志", icon: "clock.arrow.circlepath")
                }
                Link(destination: AppInfo.issuesURL) {
                    linkRow("问题反馈", icon: "exclamationmark.bubble")
                }
            }

            Section("致谢") {
                Text("基于 Apple 的 ScreenCaptureKit、Speech、Translation、AVSpeechSynthesizer、ActivityKit 与 WidgetKit 构建；中文神经网络音色使用 sherpa-onnx 与社区 VITS 模型在本机离线合成；界面与图标为原创设计。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func linkRow(_ title: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Label(title, systemImage: icon)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
            Image(systemName: "arrow.up.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
    }
}
