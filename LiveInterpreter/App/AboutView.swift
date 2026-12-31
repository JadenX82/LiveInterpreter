import SwiftUI

/// 「关于」详情页：应用信息、简介、设备与版本、权限说明、隐私与链接。
struct AboutView: View {
    let onBack: () -> Void

    @State private var headerProgress: CGFloat = 0

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image("BrandIcon")
                        .resizable()
                        .frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: Palette.indigo.opacity(0.22), radius: 12, x: 0, y: 6)

                    Text("即听同传")
                        .font(.title2.weight(.bold))
                    Text("LiveInterpreter")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .listRowBackground(Color.clear)
            }

            Section("简介") {
                Text("戴耳机，点「开始同传」，在系统面板里选「整个屏幕」，切到你想听的 App，译文会用中文念进耳朵里，原声自动压低。")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Text("支持英语、日语、韩语 → 简体中文（源语言支持自动识别）；采集、转写、翻译与朗读全部在本机完成。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("同声传译、对话翻译与沉浸式翻译进行时，灵动岛与锁屏会显示实时状态，并可直接暂停 / 继续 / 结束。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                infoRow("当前设备", value: AppInfo.currentDeviceDescription, icon: "iphone")
                infoRow("系统要求", value: "\(AppInfo.minimumSystem) 及以上", icon: "gearshape.2")
                infoRow("支持的设备", value: AppInfo.supportedDevicesShort, icon: "checkmark.seal")
                infoRow("灵动岛", value: "实时状态 · 锁屏同步", icon: "capsule")
                infoRow("当前版本", value: AppInfo.versionDisplay, icon: "tag")
            } header: {
                Text("设备与版本")
            } footer: {
                Text("灵动岛需 iPhone 14 Pro 及以上；其他机型在锁屏实时活动显示状态。")
            }

            Section("权限与功能") {
                Label("采集其他 App 音频需要允许「屏幕与音频录制」（系统弹窗）", systemImage: "rectangle.inset.filled.and.person.filled")
                    .font(.subheadline)
                Label("视频可切到画中画播放：后台继续采集与翻译，灵动岛同步显示状态", systemImage: "pip")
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
                Text("基于 Apple 的 ScreenCaptureKit、Speech、Translation、AVSpeechSynthesizer 与 ActivityKit 构建；中文神经网络音色使用 sherpa-onnx 与社区 VITS 模型在本机离线合成；界面与图标为原创设计。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            headerScrollProgress(for: geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, progress in
            headerProgress = progress
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PageHeader(title: "关于", onBack: onBack, backdrop: .grouped, scrollProgress: headerProgress)
        }
    }

    private func infoRow(_ title: String, value: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.teal)
                .frame(width: 28, height: 28)
                .background(
                    Palette.teal.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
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
