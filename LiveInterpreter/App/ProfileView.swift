import SwiftUI

/// 「我的」Tab：设备与版本信息、检测更新、关于与诊断入口。
struct ProfileView: View {
    @ObservedObject var interpreter: Interpreter
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceKey.storageKey) private var appearanceRaw = AppTheme.light.rawValue

    @State private var isChecking = false
    @State private var availableUpdate: ReleaseInfo?
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var isAlertPresented = false
    @State private var route: ProfileRoute?
    @State private var showInteractionLog = false

    var body: some View {
        PushNavigation(route: $route) {
            listContent
        } detail: { _ in
            AboutView {
                route = nil
            }
        }
    }

    private var listContent: some View {
        List {
            brandSection
            appearanceSection
            deviceSection
            updateSection
            aboutSection
            diagnosticsSection
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .top, spacing: 0) {
            SheetHeader(title: "我的", trailingTitle: "完成") {
                dismiss()
            }
            .background(.bar)
        }
        .sheet(item: $availableUpdate) { release in
            UpdateSheet(release: release)
        }
        .alert(alertTitle, isPresented: $isAlertPresented) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .sheet(isPresented: $showInteractionLog) {
            InteractionLogSheet()
        }
    }

    // MARK: - 顶部品牌

    private var brandSection: some View {
        Section {
            VStack(spacing: 10) {
                Image("BrandIcon")
                    .resizable()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .shadow(color: Palette.indigo.opacity(0.22), radius: 10, x: 0, y: 5)

                Text("即听同传")
                    .font(.title2.weight(.bold))
                Text(AppInfo.tagline)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text(AppInfo.versionDisplay)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - 外观

    private var appearanceSection: some View {
        Section {
            Picker("外观模式", selection: $appearanceRaw) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.title).tag(theme.rawValue)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("外观")
        } footer: {
            Text("浅色 / 深色可随时切换，跟随系统则与系统外观保持一致。")
        }
    }

    // MARK: - 设备与版本

    private var deviceSection: some View {
        Section("设备与版本") {
            infoRow("支持的设备", value: AppInfo.supportedDevicesShort)
            infoRow("系统要求", value: "\(AppInfo.minimumSystem) 及以上")
            infoRow("灵动岛", value: "实时状态 · 锁屏同步")
            infoRow("当前设备", value: AppInfo.currentDeviceDescription)
            infoRow("当前版本", value: AppInfo.versionDisplay)
        }
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - 检测更新

    private var updateSection: some View {
        Section {
            Button {
                Task { await checkForUpdates() }
            } label: {
                HStack(spacing: 12) {
                    Label("检测更新", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if isChecking {
                        ProgressView()
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isChecking)
        } footer: {
            Text("新版本发布在 GitHub Releases；检测到更新后可前往发布页查看说明并下载。")
        }
    }

    @MainActor
    private func checkForUpdates() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        do {
            let latest = try await UpdateChecker.latestRelease()
            if UpdateChecker.isVersion(latest.tagName, newerThan: AppInfo.releaseVersion) {
                availableUpdate = latest
            } else {
                showAlert(
                    title: "已是最新版本",
                    message: "当前版本 \(AppInfo.versionDisplay) 已是最新。"
                )
            }
        } catch let error as UpdateCheckerError {
            showAlert(title: "检测更新失败", message: error.errorDescription ?? "请稍后再试。")
        } catch {
            showAlert(title: "检测更新失败", message: error.localizedDescription)
        }
    }

    private func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        isAlertPresented = true
    }

    // MARK: - 关于与帮助

    private var aboutSection: some View {
        Section("关于与帮助") {
            Button {
                route = .about
            } label: {
                HStack {
                    Label("关于即听同传", systemImage: "info.circle")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 诊断

    private var diagnosticsSection: some View {
        Section {
            Button {
                showInteractionLog = true
            } label: {
                HStack {
                    Label("卡片交互诊断日志", systemImage: "ladybug")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } header: {
            Text("诊断")
        } footer: {
            Text("记录首页卡片的点按、长按与拖动换位事件，便于排查卡片无法打开等问题。")
        }
    }
}

// MARK: - 新版本弹窗

private enum ProfileRoute: Hashable {
    case about
}

private struct UpdateSheet: View {
    let release: ReleaseInfo

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(Palette.teal)
                    .padding(.top, 26)

                Text("发现新版本")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                Text("V\(release.displayVersion)")
                    .font(.system(size: 40, weight: .bold, design: .rounded))

                if let name = release.name, !name.isEmpty {
                    Text(name)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }

                Text("当前版本 V\(AppInfo.releaseVersion)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)

                if let url = release.pageURL {
                    Link(destination: url) {
                        Label("查看更新说明并下载", systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.teal)
                    .padding(.horizontal, 24)
                }

                Button("稍后") {
                    dismiss()
                }
                .padding(.bottom, 16)
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }
}
